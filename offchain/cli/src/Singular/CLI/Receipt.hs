{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.CLI.Receipt
Description : The journal a write appends and the receipt a command prints
License     : Apache-2.0

A write submits several transactions, and a process can die between any
two of them. Each submission is journalled in four phases, each line
appended before the next step starts:

1. @prepared@: the signed body is saved beside the journal with its
   transaction id, inputs and the chain point — network, era, slot and
   block hash — of the one view its body was built from. This proves
   only that the transaction was built.
2. @submitted@, @rejected@ or @submit-unknown@: the node's answer to the
   send, or that none arrived (a timeout, a dropped connection, a
   process killed between the send and the answer).
3. @confirmed@ or @unconfirmed@: whether it was seen on chain before the
   deadline.
4. @observed@: a fresh readback of what it made.

Every line is stamped with the time of its append (@journalTime@, ISO-8601
UTC, to the millisecond); lines written before the stamp existed carry
none and read as before.

A later command may append two more, each naming the chain point it read
and the outputs it found live: @rolled-back@, when an included
transaction is no longer on the chain (its observation stays, superseded
by the appended line), and @excluded@, when an unresolved one can never
be included (off the chain, the tip past its validity upper bound).

A transaction whose last phase is not @observed@, @rejected@ or
@excluded@ is unresolved. The next command reconciles it from chain
evidence about that exact transaction ("Singular.CLI.Reconcile"); a
write stops on what remains, naming its 'SubmissionCase', and nothing is
resubmitted or rebooted implicitly.

A receipt is what one command prints: its public identity, what it
submitted, what it read back from the ledger and how, and its outcome.
Ledger observations, the locally proven leaf and the model's
expectation are separate fields; a field nothing observed is absent,
never filled from an expectation. No secret is ever written.
-}
module Singular.CLI.Receipt
    ( -- * Journal
      JournalEntry (..)
    , FoldTransition (..)
    , chainTransitions
    , foldTransitions
    , foldScalarsAgree
    , journalPath
    , appendJournal
    , journalWaitingForSignatures
    , BundleState (..)
    , bundleMembers
    , bundleDiedReason
    , bundleStates
    , expiredReason
    , refusedMembers
    , pendingBundles
    , nonMemberLines
    , readJournal
    , unresolved
    , bodiesDir
    , durableWrite
    , syncDirectory

      -- * The case each submission met
    , SubmissionCase (..)
    , caseName
    , submissionCase

      -- * Outcomes
    , OutcomeClass (..)
    , outcomeName
    , exitCodeOf
    ) where

import Control.Exception (ErrorCall (..), bracket, throwIO)
import Control.Monad (forM_)
import Data.Aeson (FromJSON (..), ToJSON (..))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BL
import Data.Foldable (toList)
import Data.List (nub)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NonEmpty
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word32)
import GHC.Generics (Generic)
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.Exit (ExitCode (..))
import System.FilePath (takeDirectory, (</>))
import System.Posix.IO
    ( OpenFileFlags (..)
    , OpenMode (..)
    , closeFd
    , defaultFileFlags
    , openFd
    )
import System.Posix.IO.ByteString (fdWrite)
import System.Posix.Unistd (fileSynchronise)

import Cardano.Crypto.Hash.Blake2b (Blake2b_256)
import Cardano.Crypto.Hash.Class (hashToBytes, hashWith)

import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    )
import Cardano.Wallet.Tools.Ledger.Envelope (TextEnvelope (..))
import Singular.Registry.Trace (isoNow)

-- | One journal line: one phase of one submission.
data JournalEntry = JournalEntry
    { journalCommand :: Text
    , journalStep :: Text
    , journalTxId :: Text
    , journalEvent :: Text
    {- ^ @prepared@, @submitted@, @rejected@, @submit-unknown@,
    @confirmed@, @unconfirmed@, @observed@, @rolled-back@,
    @excluded@ or @waiting-for-signatures@
    -}
    , journalDetail :: Maybe Text
    , journalInputs :: Maybe [Text]
    {- ^ At @prepared@: the exact inputs the body spends. At
    @rolled-back@ and @excluded@: those of them found live
    -}
    , journalBody :: Maybe FilePath
    {- ^ At @prepared@ and @waiting-for-signatures@: where the
    transaction's CBOR is saved
    -}
    , journalBodyHash :: Maybe Text
    {- ^ At @prepared@ and @waiting-for-signatures@: BLAKE2b-256 of those
    saved bytes
    -}
    , journalNetwork :: Maybe Word32
    {- ^ At @prepared@ and @waiting-for-signatures@: the network magic of
    the view the body was built from
    -}
    , journalEra :: Maybe Text
    -- ^ At @prepared@ and @waiting-for-signatures@: the era of that view
    , journalChainPoint :: Maybe Text
    {- ^ At @prepared@: that view's chain point, @slot.headerhash@. At
    @rolled-back@ and @excluded@: the chain point the evidence was read at
    -}
    , journalSession :: Maybe Aeson.Value
    -- ^ Actual session identity, binding, consumed facts and raw source observations.
    , journalObservedTip :: Maybe Text
    -- ^ A latest observation; it does not bind the session to this point.
    , journalKey :: Maybe Text
    -- ^ At @prepared@: the registry key the step concerns, hex
    , journalExpect :: Maybe Text
    {- ^ At @prepared@: the after-state the step's readback must find —
    @reference:HASH@, @state@, @request@, @active:ENVELOPEHASH@,
    @payload:ENVELOPEHASH@ or @terminal@
    -}
    , journalEdge :: Maybe Integer
    -- ^ At @prepared@, for a fold: the edge its public fold applies
    , journalRootBefore :: Maybe Text
    {- ^ At @prepared@, for a fold: the root it folds from. At a fold's
    @rolled-back@: the restored public root
    -}
    , journalRootAfter :: Maybe Text
    -- ^ At @prepared@, for a fold: the public root expected after it
    , journalTransitions :: Maybe [FoldTransition]
    -- ^ At a fold's @prepared@: the requests it folds, in batch order
    , journalTime :: Maybe Text
    {- ^ When the line was appended, ISO-8601 UTC with millisecond precision.
    Stamped by 'appendJournal'; absent from lines written before it was
    -}
    }
    deriving stock (Eq, Show, Generic)

instance ToJSON JournalEntry where
    toJSON = Aeson.genericToJSON Aeson.defaultOptions
instance FromJSON JournalEntry where
    parseJSON = Aeson.genericParseJSON Aeson.defaultOptions

-- | One request a fold folds: its move and the roots around it.
data FoldTransition = FoldTransition
    { transitionRequest :: Text
    , transitionKey :: Text
    , transitionEdge :: Integer
    , transitionExpect :: Text
    , transitionRootBefore :: Text
    , transitionRootAfter :: Text
    }
    deriving stock (Eq, Show, Generic)

instance ToJSON FoldTransition where
    toJSON = Aeson.genericToJSON Aeson.defaultOptions
instance FromJSON FoldTransition where
    parseJSON = Aeson.genericParseJSON Aeson.defaultOptions

{- | A fold's transitions from its root before and, per request in batch
order, its output reference, key, edge, expected leaf after and root
after, over a non-empty list. Each root before is the previous root
after, the first the fold's root before.
-}
chainTransitions
    :: Text
    -> NonEmpty (Text, Text, Integer, Text, Text)
    -> NonEmpty FoldTransition
chainTransitions = go
  where
    go before ((req, key, edge, expect, after) :| []) =
        FoldTransition req key edge expect before after :| []
    go before ((req, key, edge, expect, after) :| (next : rest)) =
        let headT = FoldTransition req key edge expect before after
            tailT = go after (next :| rest)
        in  headT NonEmpty.<| tailT

{- | The transitions a fold's journal line binds to its transaction: the
entry's list when it has one; otherwise, when @journalKey@,
@journalExpect@, @journalEdge@, @journalRootBefore@ and @journalRootAfter@
are all present, the one transition they describe; otherwise empty. A line
written before the list names no request, so the fallback transition
carries the empty text as its request.
-}
foldTransitions :: JournalEntry -> [FoldTransition]
foldTransitions e = case journalTransitions e of
    Just ts -> ts
    Nothing -> case ( journalKey e
                    , journalExpect e
                    , journalEdge e
                    , journalRootBefore e
                    , journalRootAfter e
                    ) of
        (Just key, Just expect, Just edge, Just before, Just after) ->
            [FoldTransition "" key edge expect before after]
        _ -> []

{- | Whether a fold's scalar journal fields agree with its transition list:
true for a line without a list, and for a line with one exactly when its
scalars are the ones the writer derives from the list — the key,
expectation and edge of the first transition, the root before of the first
and the root after of the last. The derivation owner is the function of
the writer's change that computes them
('Singular.CLI.Session.foldExpectationScalars'); this predicate is its
comparison dual, and a row of the journal spec pins the two together.
-}
foldScalarsAgree :: JournalEntry -> Bool
foldScalarsAgree e = case journalTransitions e of
    Nothing -> True
    Just (first : rest) ->
        let lastT = case rest of
                [] -> first
                _ -> last rest
        in  ( journalKey e
            , journalExpect e
            , journalEdge e
            , journalRootBefore e
            , journalRootAfter e
            )
                == ( Just (transitionKey first)
                   , Just (transitionExpect first)
                   , Just (transitionEdge first)
                   , Just (transitionRootBefore first)
                   , Just (transitionRootAfter lastT)
                   )
    Just [] -> False

journalPath :: FilePath -> FilePath
journalPath dir = dir </> "journal.jsonl"

{- | Append one line, stamped with the time of the append whatever time the
entry carried (a line copied from an earlier one must not keep that one's),
and make it durable — the file and its directory synchronised to disk —
before the caller takes the next step.
-}
appendJournal :: FilePath -> JournalEntry -> IO ()
appendJournal dir entry = do
    now <- isoNow
    durableAppend
        (journalPath dir)
        (BL.toStrict (Aeson.encode entry{journalTime = Just now} <> "\n"))

-- | Append bytes to a file, creating it, and synchronise file and directory.
durableAppend :: FilePath -> BS.ByteString -> IO ()
durableAppend path bytes = do
    bracket
        ( openFd
            path
            WriteOnly
            defaultFileFlags{append = True, creat = Just 0o644}
        )
        closeFd
        (\fd -> writeAll fd bytes >> fileSynchronise fd)
    syncDirectory (takeDirectory path)
  where
    writeAll fd b
        | BS.null b = pure ()
        | otherwise = do
            n <- fdWrite fd b
            writeAll fd (BS.drop (fromIntegral n) b)

-- | Write a new file whole, synchronised with its directory.
durableWrite :: FilePath -> BS.ByteString -> IO ()
durableWrite path bytes = do
    bracket
        ( openFd
            path
            WriteOnly
            defaultFileFlags{trunc = True, creat = Just 0o644}
        )
        closeFd
        (\fd -> writeAll fd bytes >> fileSynchronise fd)
    syncDirectory (takeDirectory path)
  where
    writeAll fd b
        | BS.null b = pure ()
        | otherwise = do
            n <- fdWrite fd b
            writeAll fd (BS.drop (fromIntegral n) b)

syncDirectory :: FilePath -> IO ()
syncDirectory dir =
    bracket (openFd dir ReadOnly defaultFileFlags) closeFd fileSynchronise

{- | The producer half of the journal phase for a staged run: save the
bundle's own bytes beside the journal under its hash, save every body as a
prepared body is saved (hex text, hashed over its raw bytes), then append
one waiting-for-signatures line per transaction — the step, the identity,
the bundle's hash in the detail, the saved body's path and hash, the
network and the era. Nothing is signed or sent; the consumer that settles
these lines is the journal phase of the bundle ticket.
-}
journalWaitingForSignatures
    :: FilePath
    -- ^ the journal's directory
    -> Word32
    -- ^ the network the run built for
    -> BS.ByteString
    -- ^ the bundle's own bytes
    -> Bundle
    -> [(Text, Text)]
    -- ^ each transaction's step and identity, in build order
    -> IO ()
journalWaitingForSignatures dir magic bytes bundle steps = do
    createDirectoryIfMissing True (bodiesDir dir)
    let bundleHash = hashOfBundle bytes
        saved = bodiesDir dir </> ("bundle-" <> T.unpack bundleHash <> ".bundle")
    durableWrite saved bytes
    forM_ (zip steps (toList (bundleTransactions bundle))) $ \((step, identity), entry) -> do
        let bodyPath = bodiesDir dir </> T.unpack identity <> ".cbor.hex"
        raw <-
            either
                (\why -> throwIO (ErrorCall ("a bundle envelope is not hex: " <> why)))
                pure
                (B16.decode (TE.encodeUtf8 (envelopeCborHex (bundleTxEnvelope entry))))
        durableWrite bodyPath (B16.encode raw)
        appendJournal
            dir
            (waitingEntry step identity bundleHash bodyPath (hashOfBundle raw))
  where
    hashOfBundle raw =
        T.pack
            (BC.unpack (B16.encode (hashToBytes (hashWith @Blake2b_256 id raw))))
    waitingEntry step identity bundleHash bodyPath bodyHash =
        JournalEntry
            { journalCommand = bundleCommand bundle
            , journalStep = step
            , journalTxId = identity
            , journalEvent = "waiting-for-signatures"
            , journalDetail = Just bundleHash
            , journalInputs = Nothing
            , journalBody = Just bodyPath
            , journalBodyHash = Just bodyHash
            , journalNetwork = Just magic
            , journalEra = Just "Conway"
            , journalChainPoint = Nothing
            , journalSession = Nothing
            , journalObservedTip = Nothing
            , journalKey = Nothing
            , journalExpect = Nothing
            , journalEdge = Nothing
            , journalRootBefore = Nothing
            , journalRootAfter = Nothing
            , journalTransitions = Nothing
            , journalTime = Nothing
            }

-- | Every line, in the order it was appended; a missing journal is empty.
readJournal :: FilePath -> IO [JournalEntry]
readJournal dir = do
    let path = journalPath dir
    there <- doesFileExist path
    if not there
        then pure []
        else do
            raw <- BS.readFile path
            traverse decodeLine (filter (not . BS.null) (BC.lines raw))
  where
    decodeLine l =
        either
            (\err -> throwIO (ErrorCall ("journal line does not decode: " <> err)))
            pure
            (Aeson.eitherDecodeStrict' l)

{- | The latest line of the first transaction whose last phase does not
settle it, if any. A bundle member is never selected: it is judged only by
its bundle's state.
-}
unresolved :: [JournalEntry] -> Maybe JournalEntry
unresolved entries =
    case [ lastOf t
         | t <- txIds
         , journalEvent (lastOf t) `notElem` settled
         ] of
        (e : _) -> Just e
        [] -> Nothing
  where
    settled = ["observed", "rejected", "excluded"]
    own = nonMemberLines entries
    txIds = nub (map journalTxId own)
    lastOf t = last [e | e <- own, journalTxId e == t]

{- | The lines of the transactions no bundle names: what the per-transaction
reconciliation of the key-file path reads. A member's lines, of any phase,
belong to its bundle for its whole life. Pure.
-}
nonMemberLines :: [JournalEntry] -> [JournalEntry]
nonMemberLines entries = [e | e <- entries, journalTxId e `notElem` ids]
  where
    ids = map fst (bundleMembers entries)

-- | The journal's directory of saved signed bodies.
bodiesDir :: FilePath -> FilePath
bodiesDir dir = dir </> "submissions"

{- | The case a submission met, named in the journal by its phases and
in the receipt of the command that met it: the node acknowledged it
(@submitted@), no answer arrived (@submit-unknown@, or nothing after
@prepared@), the node rejected it, it was seen included (@confirmed@,
or observed), the confirmation deadline passed (@unconfirmed@), its
inclusion is no longer on the chain (@rolled-back@), or it can never be
included (@excluded@).
-}
data SubmissionCase
    = CaseAcknowledged
    | CaseUnknown
    | CaseRejected
    | CaseIncluded
    | CaseTimeout
    | CaseRolledBack
    | CaseExcluded
    deriving stock (Eq, Show, Enum, Bounded)

-- | The case as a receipt names it.
caseName :: SubmissionCase -> Text
caseName = \case
    CaseAcknowledged -> "acknowledged"
    CaseUnknown -> "unknown"
    CaseRejected -> "rejected"
    CaseIncluded -> "included"
    CaseTimeout -> "timeout"
    CaseRolledBack -> "rolled-back"
    CaseExcluded -> "excluded"

{- | The case the transaction met, from its journalled phases: the
latest one that names a case. Inclusion recorded later — by a
reconciliation — supersedes an earlier unknown answer or timeout; a
rollback supersedes an inclusion, and a later inclusion the rollback;
an exclusion settles whatever came before it. A transaction the journal
does not name has no case.
-}
submissionCase :: [JournalEntry] -> Text -> Maybe SubmissionCase
submissionCase entries t = case [journalEvent e | e <- entries, journalTxId e == t] of
    [] -> Nothing
    events -> Just (foldl' after CaseUnknown events)
  where
    after current = \case
        "submitted" -> CaseAcknowledged
        "submit-unknown" -> CaseUnknown
        "rejected" -> CaseRejected
        "unconfirmed" -> CaseTimeout
        "confirmed" -> CaseIncluded
        "observed" -> CaseIncluded
        "rolled-back" -> CaseRolledBack
        "excluded" -> CaseExcluded
        _ -> current

-- | The attributable classes a command ends in.
data OutcomeClass
    = Success
    | ClientRefusal
    | LedgerRefusal
    | NodeUnavailable
    | Timeout
    | StaleState
    | Partial
    | ConcurrentWriter
    | ProofMissing
    | ProofInconsistent
    | WaitingForSignatures
    deriving stock (Eq, Show, Enum, Bounded)

-- | The class as a receipt names it.
outcomeName :: OutcomeClass -> Text
outcomeName = \case
    Success -> "success"
    ClientRefusal -> "client-refusal"
    LedgerRefusal -> "ledger-refusal"
    NodeUnavailable -> "node-unavailable"
    Timeout -> "timeout"
    StaleState -> "stale-state"
    Partial -> "partial"
    ConcurrentWriter -> "concurrent-writer"
    ProofMissing -> "proof-missing"
    ProofInconsistent -> "proof-inconsistent"
    WaitingForSignatures -> "waiting-for-signatures"

-- | The exit status of each class; 2 stays the command line's own.
exitCodeOf :: OutcomeClass -> ExitCode
exitCodeOf = \case
    Success -> ExitSuccess
    ClientRefusal -> ExitFailure 10
    LedgerRefusal -> ExitFailure 11
    NodeUnavailable -> ExitFailure 12
    Timeout -> ExitFailure 13
    StaleState -> ExitFailure 14
    Partial -> ExitFailure 15
    ConcurrentWriter -> ExitFailure 16
    ProofMissing -> ExitFailure 17
    ProofInconsistent -> ExitFailure 18
    WaitingForSignatures -> ExitFailure 19

{- | One bundle's state, as admission and the report both read it: pending
with the members still awaited, in the order the bundle holds them; landed
when every member is found on chain; dead with the reason, the members that
died and the members that went through.
-}
data BundleState
    = BundlePending [Text]
    | BundleLanded
    | BundleDead Text [Text] [Text]
    deriving stock (Eq, Show)

{- | Every identity a waiting line names, with its bundle's hash, in the
order the waiting lines name them: a member of that bundle in every later
line. Pure.
-}
bundleMembers :: [JournalEntry] -> [(Text, Text)]
bundleMembers entries =
    nub
        [ (journalTxId e, h)
        | e <- entries
        , journalEvent e == "waiting-for-signatures"
        , Just h <- [journalDetail e]
        ]

-- | The reason on the dead line of a member whose own window is over.
expiredReason :: Text
expiredReason = "expired, rebuild"

-- | The reason on the dead line of a member given up with its bundle.
bundleDiedReason :: Text
bundleDiedReason = "its bundle died"

{- | Of these identities, those a node refused: a dead line of theirs carries
the node's answer, not one of the two reasons a reconciliation writes. Pure.
-}
refusedMembers :: [JournalEntry] -> [Text] -> [Text]
refusedMembers entries ms =
    nub
        [ journalTxId e
        | e <- entries
        , journalEvent e == "dead"
        , journalTxId e `elem` ms
        , journalDetail e
            `notElem` [Just expiredReason, Just bundleDiedReason]
        ]

-- | Each bundle hash in the journal with its state, by the journal phase's rules. Pure.
bundleStates :: [JournalEntry] -> [(Text, BundleState)]
bundleStates entries =
    [ (h, stateOf [m | (m, h') <- members, h' == h])
    | h <- nub (map snd members)
    ]
  where
    members = bundleMembers entries
    linesOf event m = [e | e <- entries, journalTxId e == m, journalEvent e == event]
    landed m = not (null (linesOf "landed" m))
    stateOf ms =
        let notLanded = filter (not . landed) ms
            deadLines =
                [ e
                | e <- entries
                , journalEvent e == "dead"
                , journalTxId e `elem` ms
                ]
        in  case deadLines of
                first : _ ->
                    BundleDead
                        (fromMaybe "" (journalDetail first))
                        notLanded
                        (filter landed ms)
                []
                    | null notLanded -> BundleLanded
                    | otherwise -> BundlePending notLanded

-- | The bundles admission stops on and the report names as pending.
pendingBundles :: [(Text, BundleState)] -> [(Text, [Text])]
pendingBundles states = [(h, awaited) | (h, BundlePending awaited) <- states]
