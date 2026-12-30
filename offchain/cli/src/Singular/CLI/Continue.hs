{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.CLI.Continue
Description : Go on with a run that was saved as a bundle
License     : Apache-2.0

A run that signs from a vault builds every transaction and saves them as one
bundle before the first is sent. 'continueRun' is the way to go on with such
a run after it stopped: it sends what the chain still lacks of that saved
bundle, one transaction at a time, and nothing else.

It first holds the saved record against this run: the bundle's bytes, its
network and signer, the journal's waiting lines, the saved bodies, and an end
to every window. It then asks the chain where each transaction is, shows the
list it will send, and looks again before each send. A transaction counts as
done only when the chain has it with its scripts shown successful. It writes
@landed@ lines for those and never a @dead@ one.
-}
module Singular.CLI.Continue
    ( continueRun
    ) where

import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , feeTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    , referenceInputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.BaseTypes
    ( StrictMaybe (..)
    , TxIx (..)
    , strictMaybeToMaybe
    )
import Cardano.Ledger.Binary (serialize)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , bundleBytesHash
    , decodeBundle
    , renderBundleRefusal
    , signerKeyHashes
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( decodeTransactionEnvelope
    )
import Cardano.Wallet.Tools.Ledger.Resolution
    ( resolveBundle
    , resolvedOutputs
    , resolvedSoFar
    )
import Control.Exception
    ( IOException
    , SomeAsyncException
    , SomeException
    , evaluate
    , fromException
    , throwIO
    , try
    , tryJust
    )
import Control.Monad
    ( filterM
    , forM
    , forM_
    , guard
    , unless
    , when
    , (>=>)
    )
import Control.Tracer (Tracer)
import Data.Aeson (Value, object, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BL
import Data.Char (isHexDigit)
import Data.Either (fromRight)
import Data.Foldable (toList)
import Data.Functor ((<&>))
import Data.IORef
    ( IORef
    , modifyIORef'
    , newIORef
    , readIORef
    , writeIORef
    )
import Data.List (find, nub, partition)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe
    ( catMaybes
    , fromMaybe
    , isJust
    , isNothing
    , listToMaybe
    )
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word32, Word64)
import Lens.Micro ((^.))
import System.Directory (doesFileExist)
import System.FilePath ((</>))
import System.Timeout (timeout)

import Singular.CLI.Budget
    ( UnknownInput (..)
    , adaText
    , shownClock
    , walletBalance
    , walletSaid
    , wholeEnd
    )
import Singular.CLI.Command (WriteSettings (..))
import Singular.CLI.Failure (Env (..), failWith, failWithFields)
import Singular.CLI.FlagGroup
    ( OpenedVault (..)
    , Signer (..)
    , signerAddress
    )
import Singular.CLI.ManagedState
    ( resolveStateRoot
    , walletDirs
    , walletPartition
    )
import Singular.CLI.Receipt
    ( BundleState (..)
    , JournalEntry (..)
    , OutcomeClass (..)
    , appendJournal
    , bodiesDir
    , bundleStates
    , journalPath
    , outcomeName
    , readJournal
    )
import Singular.CLI.ReceiptBody (waitingBody)
import Singular.CLI.Reconcile
    ( chainPointText
    , recoveryLine
    , renderPoint
    )
import Singular.CLI.Session
    ( defaultConfirmSeconds
    , openWriteSigner
    , readsIn
    , submissionVerdict
    , timedRead
    , txIdHex
    , validityOf
    , withTargetLock
    )
import Singular.CLI.Stop (creationSeeds)
import Singular.CLI.Trace
    ( ConfirmVerdict (..)
    , Scope (..)
    , TipAt (..)
    , TxEvent (..)
    , ended
    , txUnder
    , within
    )
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Deployment (renderOutRef)
import Singular.Registry.Evidence qualified as Cage
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider qualified as Cage
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.SessionIO qualified as Cage
import Singular.Registry.SessionServices qualified as Services
import Singular.Registry.Signing (signTx, signedTx)
import Singular.Registry.Standing (Standing (..), includedStanding)
import Singular.Registry.Trace (timedTrace)
import Singular.Registry.WaitTypes (WaitFailure (..), WaitStage (..))
import Singular.Registry.Wallet (Wallet (..))

-- ---------------------------------------------------------
-- The saved run
-- ---------------------------------------------------------

-- | One transaction of the saved bundle, as the record has it.
data Member = Member
    { memberPosition :: Int
    , memberId :: Text
    , memberTx :: ConwayTx
    , memberEnd :: SlotNo
    , memberStart :: Maybe SlotNo
    -- ^ the slot its window begins at, when it names one
    , memberIdentityBytes :: BS.ByteString
    , memberWaiting :: JournalEntry
    , memberDead :: Maybe Text
    -- ^ the text of its @dead@ line, shown and never used to decide
    }

memberStep :: Member -> Text
memberStep = journalStep . memberWaiting

-- | A record that fits this run.
data Saved = Saved
    { savedDir :: FilePath
    , savedHash :: Text
    , savedBundle :: Bundle
    , savedMembers :: [Member]
    , savedGivenUp :: Bool
    -- ^ the journal calls the bundle dead
    , savedLanded :: Set Text
    -- ^ the members with a @landed@ line already
    }

{- | Go on with the saved run of this whole bundle hash, looked for under the
state root given, or the usual one, among the signer's folders on this
network. `name` is what the program calls this command, in the receipt and
in the journal lines. The answer is the receipt; a stop is a
'Singular.CLI.Failure.CommandFailure' whose fields say what was sent before
it.
-}
continueRun
    :: Text
    -> Env
    -> Maybe FilePath
    -> WriteSettings
    -> Text
    -> IO Value
continueRun name env stateDir settings hash = do
    unless (T.length hash == 64 && T.all isHexDigit hash) $
        refuse
            "give the whole bundle hash, the 64 hexadecimal characters the \
            \stopped run named"
    opened <- openWriteSigner settings
    wallet <- signingWallet opened
    let magic = providerMagic (writeProvider opened)
    root <- resolveStateRoot stateDir
    dir <- savedFolder root magic wallet hash
    withTargetLock dir $ do
        saved <- readSaved dir magic wallet hash
        envWrites env (writeProvider opened) $
            newRun name env saved wallet (writeConfirmTimeout opened) >=> goOn

refuse :: String -> IO a
refuse = failWith ClientRefusal

signingWallet :: WriteSettings -> IO Wallet
signingWallet settings = case writeSigner settings of
    SignerVaultOpened (OpenedVault wallet) -> pure wallet
    _ ->
        refuse
            "continue signs each transaction as it sends it: give the signing \
            \vault of the run"

-- | The one folder of this wallet that holds a bundle of this hash.
savedFolder :: FilePath -> Word32 -> Wallet -> Text -> IO FilePath
savedFolder root magic wallet hash = do
    folders <- walletDirs root magic (walletPartition wallet)
    holding <- filterM (doesFileExist . (`bundlePath` hash)) folders
    case holding of
        [dir] -> pure dir
        [] ->
            refuse
                ( "no saved bundle of that hash for this wallet on network "
                    <> show magic
                    <> " under "
                    <> root
                    <> "; nothing was sent"
                )
        _ ->
            refuse
                ( "more than one folder holds that bundle, and nothing was \
                  \sent: "
                    <> unwords holding
                )

bundlePath :: FilePath -> Text -> FilePath
bundlePath dir hash =
    bodiesDir dir </> ("bundle-" <> T.unpack hash <> ".bundle")

{- | Hold the saved record against this run. A record that does not fit stops
here, before anything is read of the chain, signed or written.
-}
readSaved :: FilePath -> Word32 -> Wallet -> Text -> IO Saved
readSaved dir magic wallet hash = do
    let path = bundlePath dir hash
    bytes <- BS.readFile path
    unless (hexText (bundleBytesHash bytes) == hash) $
        refuse
            ( "the bytes of "
                <> path
                <> " do not have that hash: the saved bundle was changed; \
                   \nothing was sent"
            )
    bundle <-
        either
            ( refuse
                . ("the saved bundle cannot be read: " <>)
                . renderBundleRefusal
            )
            pure
            (decodeBundle bytes)
    -- from here on the bundle file is whole, and a person may try it
    let unfit why =
            refuse
                ( why
                    <> "; nothing was sent. The saved bundle is whole: \
                       \singular wallet submit may still be tried with "
                    <> path
                    <> ", and it needs the witnesses, its inputs unspent and \
                       \none of its transactions expired"
                )
    unless (bundleNetworkMagic bundle == magic) $
        unfit
            ( "the bundle was built for another network (magic "
                <> show (bundleNetworkMagic bundle)
                <> ")"
            )
    unless
        ( all
            (== walletPartition wallet)
            (signerKeyHashes (bundleSigners bundle))
        )
        $ unfit
            "the bundle is not signed by this wallet alone: it names another \
            \signer"
    entries <- readEntries unfit
    transactions <-
        forM (toList (bundleTransactions bundle)) $ \entry -> do
            let name = hexText (bundleTxIdentity entry)
            case decodeTransactionEnvelope (bundleTxEnvelope entry) of
                Right tx
                    | txIdHex tx == name ->
                        pure (name, bundleTxIdentity entry, tx)
                _ ->
                    unfit
                        ( "the saved bundle's transaction "
                            <> T.unpack name
                            <> " cannot be read"
                        )
    let waiting =
            [ e
            | e <- entries
            , journalEvent e == "waiting-for-signatures"
            , journalDetail e == Just hash
            ]
    unless
        (map journalTxId waiting == [name | (name, _, _) <- transactions])
        $ unfit
            ( "the journal's waiting lines of bundle "
                <> T.unpack hash
                <> " do not name its transactions, each once and in order"
            )
    members <-
        forM (zip3 [1 ..] waiting transactions) $
            \(position, line, (name, identityBytes, tx)) -> do
                -- the line this run selected, and no other one of the same
                -- transaction
                waitingBody [line] name >>= \case
                    Right _ -> pure ()
                    Left why ->
                        unfit
                            ( "the saved body of "
                                <> T.unpack name
                                <> " cannot be used: "
                                <> T.unpack why
                            )
                let ValidityInterval start upper = tx ^. bodyTxL . vldtTxBodyL
                end <- case upper of
                    SJust end -> pure end
                    SNothing ->
                        unfit
                            ( "transaction "
                                <> T.unpack name
                                <> " has no end to its window"
                            )
                pure
                    Member
                        { memberPosition = position
                        , memberId = name
                        , memberTx = tx
                        , memberEnd = end
                        , memberStart = strictMaybeToMaybe start
                        , memberIdentityBytes = identityBytes
                        , memberWaiting = line
                        , memberDead =
                            lookup
                                name
                                [ ( journalTxId e
                                  , fromMaybe "" (journalDetail e)
                                  )
                                | e <- entries
                                , journalEvent e == "dead"
                                ]
                        }
    pure
        Saved
            { savedDir = dir
            , savedHash = hash
            , savedBundle = bundle
            , savedMembers = members
            , savedGivenUp = case lookup hash (bundleStates entries) of
                Just BundleDead{} -> True
                _ -> False
            , savedLanded =
                Set.fromList
                    [ journalTxId e
                    | e <- entries
                    , journalEvent e == "landed"
                    ]
            }
  where
    -- a journal that cannot be read names the file and the line
    readEntries unfit =
        try @SomeException (readJournal dir) >>= \case
            Right entries -> pure entries
            Left failure -> do
                raw <- BS.readFile (journalPath dir)
                case [ n
                     | (n, line) <- zip [1 :: Int ..] (BC.lines raw)
                     , not (BS.null line)
                     , isNothing
                        (Aeson.decodeStrict' line :: Maybe JournalEntry)
                     ] of
                    n : _ ->
                        unfit
                            ( "the journal "
                                <> journalPath dir
                                <> " cannot be read: line "
                                <> show n
                                <> " does not decode"
                            )
                    [] -> throwIO failure

hexText :: BS.ByteString -> Text
hexText = TE.decodeUtf8 . B16.encode

-- ---------------------------------------------------------
-- One run of the command
-- ---------------------------------------------------------

data Run = Run
    { runName :: Text
    -- ^ what the program calls this command
    , runEnv :: Env
    , runSaved :: Saved
    , runWallet :: Wallet
    , runConfirmSeconds :: Int
    , runCapabilities :: Capabilities Cage.NoWitness IO
    , runHow :: IORef (Map Text Text)
    -- ^ what became of each member; one with no entry was not sent
    , runAnswers :: IORef (Map Text Text)
    -- ^ the ledger's answer to a member it refused
    , runObstacles :: IORef [(Text, Maybe Text)]
    -- ^ what the last look put in the way
    , runDone :: IORef (Set Text)
    -- ^ the members this run has seen done
    , runLanded :: IORef (Set Text)
    -- ^ the members the journal has a @landed@ line for
    }

newRun
    :: Text
    -> Env
    -> Saved
    -> Wallet
    -> Maybe Int
    -> Capabilities Cage.NoWitness IO
    -> IO Run
newRun name env saved wallet seconds caps =
    Run
        name
        env
        saved
        wallet
        (fromMaybe defaultConfirmSeconds seconds)
        caps
        <$> newIORef Map.empty
        <*> newIORef Map.empty
        <*> newIORef []
        <*> newIORef Set.empty
        <*> newIORef (savedLanded saved)

-- | What the receipt says of the run, on success and on every stop.
receiptFields :: Run -> IO [(Text, Value)]
receiptFields run = do
    how <- readIORef (runHow run)
    answers <- readIORef (runAnswers run)
    obstacles <- readIORef (runObstacles run)
    let saved = runSaved run
        command = bundleCommand (savedBundle saved)
        sent m =
            object $
                [ "identity" .= memberId m
                , "step" .= memberStep m
                , "how" .= Map.findWithDefault "not-sent" (memberId m) how
                ]
                    <> [ "ledgerAnswer" .= answer
                       | Just answer <- [Map.lookup (memberId m) answers]
                       ]
        obstacle (kind, name) =
            object $
                ["kind" .= kind]
                    <> ["identity" .= found | Just found <- [name]]
    pure
        [
            ( "continued"
            , object
                [ "command" .= command
                , "bundleHash" .= savedHash saved
                , "note"
                    .= ( "the result fields and the files of \""
                            <> command
                            <> "\" are not made again"
                       )
                ]
            )
        , ("submissions", Aeson.toJSON (map sent (savedMembers saved)))
        , ("obstacles", Aeson.toJSON (map obstacle obstacles))
        ]

stop :: Run -> OutcomeClass -> String -> IO a
stop run outcome why =
    receiptFields run >>= failWithFields outcome why

setHow :: Run -> Member -> Text -> IO ()
setHow run m how =
    modifyIORef' (runHow run) (Map.insert (memberId m) how)

say :: Run -> IO [Text] -> IO ()
say run = envSigningNotice (runEnv run)

named :: Member -> String
named m = T.unpack (memberStep m) <> " " <> T.unpack (memberId m)

-- ---------------------------------------------------------
-- Looking at the chain
-- ---------------------------------------------------------

-- | What one look saw of one member.
data Seen
    = -- | on the chain, its scripts shown successful
      Landed Cage.ChainPoint Word64
    | ScriptsFailed
    | ScriptsUnshown
    | -- | on the chain, its script result not read
      ResultUnread
    | {- | not on the chain; the outputs it needs that were read as not
      unspent and that no member still lacking before it makes, and whether
      one of what it needs could not be read
      -}
      Lacking [TxIn] Bool
    | -- | where it is could not be read
      PlaceUnread

onChain :: Seen -> Bool
onChain = \case
    Lacking _ _ -> False
    PlaceUnread -> False
    _ -> True

landed :: Seen -> Bool
landed = \case
    Landed _ _ -> True
    _ -> False

unread :: Seen -> Bool
unread = \case
    ResultUnread -> True
    Lacking _ failed -> failed
    PlaceUnread -> True
    _ -> False

-- | What the provider answered, read one after the other.
data Look = Look
    { lookTip :: Maybe Cage.TipObservation
    , lookSeen :: [(Member, Seen)]
    }

-- | Whether a read the decision needs was not answered.
incomplete :: Look -> Bool
incomplete seen =
    isNothing (lookTip seen) || any (unread . snd) (lookSeen seen)

seenOf :: Look -> Member -> Seen
seenOf seen m =
    fromMaybe PlaceUnread $
        lookup
            (memberId m)
            [(memberId other, state) | (other, state) <- lookSeen seen]

reading
    :: Run -> (Cage.Session Cage.NoWitness IO -> IO a) -> IO (Maybe a)
reading run ask = do
    let env = runEnv run
        provider =
            readsIn (envSource env) (envTracer env) (runCapabilities run)
    either (const Nothing) Just
        <$> tryJust
            synchronous
            ( timedRead
                (envTracer env)
                (envSource env)
                ["chain tip", "saved run on chain"]
                (Cage.withLatest provider ask)
            )

synchronous :: SomeException -> Maybe SomeException
synchronous failure = case fromException failure of
    Just (_ :: SomeAsyncException) -> Nothing
    Nothing -> Just failure

{- | Ask the provider where each member is, one fresh session, and keep what
stands in the way.
-}
look :: Run -> IO Look
look run = do
    let members = savedMembers (runSaved run)
        answered = either (const Nothing) (Just . Cage.value)
    asked <- reading run $ \session -> do
        tip <- answered <$> Cage.tipObservation session
        placed <-
            Cage.inclusion session (map (txIdTx . memberTx) members)
        seen <- case answered placed of
            Just statuses
                | length statuses == length members ->
                    judge session (zip members statuses)
            _ -> pure [(m, PlaceUnread) | m <- members]
        pure (Look tip seen)
    let seen =
            fromMaybe
                (Look Nothing [(m, PlaceUnread) | m <- members])
                asked
    writeIORef (runObstacles run) (obstaclesOf run seen)
    pure seen

judge
    :: Cage.Session Cage.NoWitness IO
    -> [(Member, Cage.InclusionStatus)]
    -> IO [(Member, Seen)]
judge session = go Set.empty
  where
    go _ [] = pure []
    go lacking ((m, status) : rest) = case status of
        Cage.IncludedAt point confirmations -> do
            seen <- scriptsOf (memberTx m) point confirmations
            ((m, seen) :) <$> go lacking rest
        Cage.NotOnChain -> do
            let body = memberTx m ^. bodyTxL
                needed =
                    Set.toList $
                        (body ^. inputsTxBodyL)
                            <> (body ^. collateralInputsTxBodyL)
                            <> (body ^. referenceInputsTxBodyL)
            answers <- mapM unspent needed
            let gone =
                    [ ref
                    | (ref, Just False) <- zip needed answers
                    , ref `Set.notMember` lacking
                    ]
                made = Set.union lacking (outputRefs (memberTx m))
            ((m, Lacking gone (any isNothing answers)) :) <$> go made rest
    scriptsOf tx point confirmations =
        includedStanding session tx point confirmations <&> \case
            Right (Succeeded at count) -> Landed at count
            Right (Failed _ _) -> ScriptsFailed
            Right _ -> ScriptsUnshown
            Left _ -> ResultUnread
    unspent ref =
        Cage.outputs session (Cage.AtTxIn ref) >>= \case
            Right fact ->
                pure (Just (any ((== ref) . fst) (Cage.value fact)))
            Left (Cage.MissingOutput _) -> pure (Just False)
            Left _ -> pure Nothing

outputRefs :: ConwayTx -> Set TxIn
outputRefs tx =
    Set.fromList
        [ TxIn (txIdTx tx) (TxIx index)
        | (index, _) <-
            zip [0 ..] (toList (tx ^. bodyTxL . outputsTxBodyL))
        ]

-- | Whether the chain has passed the end of the member's window.
closed :: Look -> Member -> Bool
closed seen m =
    maybe
        False
        ((>= memberEnd m) . Cage.observedSlot)
        (lookTip seen)

{- | The slot a member's window begins at, when the chain has not reached it.
A chain can roll back to before a window it had passed.
-}
notBegun :: Look -> Member -> Maybe SlotNo
notBegun seen m = do
    start <- memberStart m
    tip <- lookTip seen
    start <$ guard (Cage.observedSlot tip < start)

{- | The first one still lacking that can never be sent, since its window ends
before its own, or that of one sent before it, has begun; and the one whose
beginning that is. They are sent in the order saved, so none goes before the
latest beginning up to it.
-}
cannotFollow :: Look -> Maybe (Member, Member)
cannotFollow seen =
    listToMaybe
        [ (member, latest)
        | (member, Just (start, latest)) <-
            zip lacking (drop 1 (scanl later Nothing lacking))
        , start >= memberEnd member
        , not (closed seen member)
        ]
  where
    lacking = [m | (m, Lacking _ _) <- lookSeen seen]
    later sofar m = case (memberStart m, sofar) of
        (Just start, Nothing) -> Just (start, m)
        (Just start, Just (before, _))
            | start > before -> Just (start, m)
        _ -> sofar

-- | Every thing a look puts in the way, not only the first.
obstaclesOf :: Run -> Look -> [(Text, Maybe Text)]
obstaclesOf run seen =
    nub $
        [("unread", Nothing) | isNothing (lookTip seen)]
            <> concatMap one (lookSeen seen)
            <> [ ("windows-cannot-follow", Just (memberId m))
               | Just (m, _) <- [cannotFollow seen]
               ]
  where
    unfinished =
        or [True | (_, Lacking _ _) <- lookSeen seen]
    -- the member whose turn it is: the first still lacking
    turn = listToMaybe [memberId m | (m, Lacking _ _) <- lookSeen seen]
    one (m, state) =
        let about kind = (kind, Just (memberId m))
            own = case state of
                PlaceUnread -> [("unread", Nothing)]
                ResultUnread -> [about "unread"]
                ScriptsFailed -> [about "scripts-failed"]
                ScriptsUnshown -> [about "scripts-not-shown"]
                Landed _ _ -> []
                Lacking gone failed ->
                    [about "unread" | failed]
                        <> [about "window-closed" | closed seen m]
                        <> [ about "window-not-begun"
                           | turn == Just (memberId m)
                           , isJust (notBegun seen m)
                           ]
                        <> [about "input-gone" | not (null gone)]
        in  own
                <> [ about "dead"
                   | savedGivenUp (runSaved run)
                   , unfinished
                   , isJust (memberDead m)
                   ]

-- | 'keep', and stop when a journal line cannot be written.
record :: Run -> Look -> IO ()
record run seen = keep run seen >>= mapM_ (stop run Partial)

{- | Keep what a look saw: a member on the chain that this run did not hand
over was found; and journal @landed@ for each one done that has no such
line. A journal line that cannot be written ends the journalling and is
answered, for the caller to say.
-}
keep :: Run -> Look -> IO (Maybe String)
keep run seen = do
    -- all of them first: a journal line that cannot be written stops here,
    -- and what was found has to be said by that stop too
    forM_ (lookSeen seen) $ \(m, state) ->
        when (onChain state) $
            modifyIORef'
                (runHow run)
                (Map.insertWith (\_ before -> before) (memberId m) "found")
    journalling (lookSeen seen)
  where
    journalling = \case
        [] -> pure Nothing
        (m, Landed point confirmations) : rest -> do
            modifyIORef' (runDone run) (Set.insert (memberId m))
            written <- readIORef (runLanded run)
            if memberId m `Set.member` written
                then journalling rest
                else do
                    let line =
                            ( recoveryLine
                                (runName run)
                                (memberWaiting m)
                                "landed"
                                ( T.pack (show confirmations)
                                    <> " confirmations"
                                )
                            )
                                { journalChainPoint =
                                    Just (chainPointText point)
                                , journalObservedTip =
                                    renderPoint <$> lookTip seen
                                }
                    try @IOException
                        (appendJournal (savedDir (runSaved run)) line)
                        >>= \case
                            Right () -> do
                                modifyIORef'
                                    (runLanded run)
                                    (Set.insert (memberId m))
                                journalling rest
                            Left failure ->
                                pure . Just $
                                    "the journal could not be written after "
                                        <> named m
                                        <> " was seen on the chain: "
                                        <> show failure
        _ : rest -> journalling rest

nothingKnown :: Run -> IO a
nothingKnown run =
    stop
        run
        NodeUnavailable
        "nothing is known: the provider did not answer every read the \
        \decision needs"

-- | Stop on a member the chain has without shown successful scripts.
badScripts :: Run -> Member -> Seen -> IO ()
badScripts run m = \case
    ScriptsFailed ->
        stop run Partial ("the scripts failed on the chain for " <> named m)
    ScriptsUnshown ->
        stop run Partial ("the script result is not shown for " <> named m)
    _ -> pure ()

-- | Stop when a member that has to be done is not.
mustBeDone :: Run -> Look -> Member -> IO ()
mustBeDone run seen m = case seenOf seen m of
    Lacking _ _ ->
        stop
            run
            Partial
            (named m <> " is gone from the chain; nothing more is sent")
    state
        | unread state -> nothingKnown run
        | otherwise -> badScripts run m state

-- ---------------------------------------------------------
-- The first look and its decision
-- ---------------------------------------------------------

goOn :: Run -> IO Value
goOn run = do
    first <- look run
    record run first
    when (incomplete first) $ nothingKnown run
    forM_ (lookSeen first) $ uncurry (badScripts run)
    let toSend = [m | (m, Lacking _ _) <- lookSeen first]
    if null toSend
        then
            say run . pure $
                ["all its transactions are on the chain: nothing to send"]
        else do
            when
                ( savedGivenUp (runSaved run)
                    || any (closed first) toSend
                )
                $ tooLate run first
            forM_ toSend $ sendable run first
            followable run first
            forM_ (take 1 toSend) $ begun run first
            showList' run first toSend
            forM_ toSend $ sendOne run
    -- before success, the whole bundle once more
    final <- look run
    record run final
    when (incomplete final) $ nothingKnown run
    mapM_ (mustBeDone run final) (savedMembers (runSaved run))
    fields <- receiptFields run
    pure . object $
        [ "command" .= runName run
        , "outcome" .= outcomeName Success
        ]
            <> [Key.fromText k .= v | (k, v) <- fields]

inputGone :: Member -> TxIn -> String
inputGone m ref =
    named m
        <> " cannot be sent: its input "
        <> T.unpack (renderOutRef ref)
        <> " is not unspent"

-- | How to read the clock time of the start of these slots.
clockReader :: Run -> [SlotNo] -> IO (SlotNo -> Maybe Integer)
clockReader run slots = do
    known <- reading run $ \session ->
        forM slots $ \slot ->
            either (const Nothing) (Just . (,) slot)
                <$> Services.slotStart session slot
    pure (`lookup` catMaybes (fromMaybe [] known))

clockOf :: (SlotNo -> Maybe Integer) -> SlotNo -> Text
clockOf timeOf slot@(SlotNo number) =
    maybe
        ("slot " <> T.pack (show number) <> " (its time cannot be read)")
        shownClock
        (timeOf slot)

feeOf :: Member -> Integer
feeOf m = let Coin fee = memberTx m ^. bodyTxL . feeTxBodyL in fee

{- | Report a run that can no longer be finished, and stop: what is on the
chain, what is not, and whether anything of it can still land.
-}
tooLate :: Run -> Look -> IO ()
tooLate run seen = do
    let done = [m | (m, state) <- lookSeen seen, landed state]
        lacking = [m | (m, Lacking _ _) <- lookSeen seen]
        expired = filter (closed seen) lacking
        open = filter (not . closed seen) lacking
        members = savedMembers (runSaved run)
        command = bundleCommand (savedBundle (runSaved run))
        why
            | not (null expired) =
                "the time of "
                    <> show (length expired)
                    <> " of its "
                    <> show (length members)
                    <> " transactions is over"
            | otherwise = "the journal calls its bundle dead"
        verdict =
            "this run can no longer be finished: "
                <> why
                <> "; nothing was sent"
    say run $ do
        timeOf <- clockReader run (map memberEnd lacking)
        let line m = memberStep m <> " " <> memberId m
            endOf slot@(SlotNo number) =
                wholeEnd (toInteger number) (timeOf slot)
            missing m =
                "not on the chain: "
                    <> line m
                    <> ( if closed seen m
                            then " (expired)"
                            else
                                " (can still land until "
                                    <> endOf (memberEnd m)
                                    <> ")"
                       )
                    <> foldMap (" — the journal: " <>) (memberDead m)
        pure $
            [T.pack verdict]
                <> [ "on the chain: "
                        <> line m
                        <> ", fee "
                        <> adaText (feeOf m)
                        <> " paid"
                   | m <- done
                   ]
                <> map missing lacking
                <> [ "its fees were "
                        <> adaText (sum (map feeOf members))
                        <> " in all."
                   ]
                <> [ "wait until the chain has passed "
                        <> endOf (maximum (map memberEnd open))
                        <> ": a transaction of this run can still land until \
                           \then."
                   | not (null open)
                   ]
                <> [ runningAgain
                        (if null open then "look" else "then look")
                        command
                        (lookSeen seen)
                   ]
    stop run (if null done then ClientRefusal else Partial) verdict

{- | The last line of a run that can no longer be finished: whether and how
to run its command again.

A run that creates a registry keeps its seed, which the mint redeemer of a
saved creation names: a seed that is spent or was never made is refused
before anything is sent, while a creation without it can make a second
registry. A provider that lags can miss a transaction that landed, so what it
does not show never makes creating without the seed the next step. Of any
other run this says what was always said.
-}
runningAgain :: Text -> Text -> [(Member, Seen)] -> Text
runningAgain opening command looked
    | null seeds =
        opening
            <> " whether the work is already done; only if it is not, "
            <> original
            <> ": it builds anew and says its own cost before it sends."
    | any made looked =
        "its creation is on the chain, so the registry is made: do not run \""
            <> command
            <> "\" again."
    | [seed@(TxIn producer _)] <- seeds =
        withSeed (" " <> renderOutRef seed)
            <> " If the seed is refused, do not take another for that alone: \
               \look again later."
            <> foldMap unshown (find (lacks producer) looked)
    | otherwise =
        withSeed " and the first creation's seed"
            <> " The seed is expected.seed in the receipt of the original \""
            <> command
            <> "\"; without that receipt, do not run it again: it can create \
               \a second registry."
  where
    seeds = creationSeeds (memberTx . fst <$> looked)
    made (m, state) =
        landed state && not (null (creationSeeds [memberTx m]))
    lacks producer (m, state) =
        txIdTx (memberTx m) == producer && not (landed state)
    original = "run the original command, \"" <> command <> "\", again"
    withSeed seed =
        opening
            <> " whether the registry was made; only if it was not, "
            <> original
            <> ", only with --seed"
            <> seed
            <> ": without it a second registry can be made. It builds anew \
               \and says its own cost before it sends."
    unshown (m, _) =
        " This seed is an output of transaction "
            <> memberId m
            <> " ("
            <> memberStep m
            <> "), which the chain did not show. If it never landed the seed \
               \is refused, and nothing is spent. Run \""
            <> command
            <> "\" without --seed only when you are sure that this \
               \transaction and the registry are not on the chain."

-- | The list to be sent and what it costs, before the first signature.
showList' :: Run -> Look -> [Member] -> IO ()
showList' run seen toSend = say run $ do
    let saved = runSaved run
        bundle = savedBundle saved
        total = T.pack (show (length (savedMembers saved)))
        earliest = minimum (map memberEnd toSend)
        tip = Cage.observedSlot <$> lookTip seen
    timeOf <- clockReader run (earliest : toList tip)
    let line (m, state) =
            T.pack (show (memberPosition m))
                <> "/"
                <> total
                <> " "
                <> memberStep m
                <> " "
                <> memberId m
                <> case state of
                    Lacking _ _ ->
                        ": will be sent, fee " <> adaText (feeOf m)
                    _ -> ": on the chain, not sent again"
        minutes = do
            end <- timeOf earliest
            at <- tip >>= timeOf
            pure ((end - at) `div` 60_000)
    pure $
        [ "bundle "
            <> savedHash saved
            <> ", \""
            <> bundleCommand bundle
            <> "\""
        ]
            <> map line (lookSeen seen)
            <> [ "to pay now: "
                    <> adaText (sum (map feeOf toSend))
                    <> " in fees"
               , costOf run toSend
               , "the first of these to expire can land until "
                    <> clockOf timeOf earliest
                    <> foldMap
                        ( \count ->
                            " ("
                                <> T.pack (show count)
                                <> " minutes after the tip)"
                        )
                        minutes
               ]

{- | What leaves the wallet besides the fees if each transaction to be sent
succeeds, its inputs resolved over the whole bundle.
-}
costOf :: Run -> [Member] -> Text
costOf run toSend = either ("no amount is shown: " <>) id $ do
    let bundle = savedBundle (runSaved run)
        resolution =
            fromRight
                (resolvedSoFar bundle)
                (resolveBundle bundle)
        signer :| _ = bundleSigners bundle
    payer <-
        either (Left . T.pack) Right $
            signerAddress (bundleNetworkMagic bundle) signer
    either
        ( \(UnknownInput _ ref) ->
            Left ("input " <> renderOutRef ref <> " is unknown")
        )
        (Right . walletSaid)
        $ walletBalance
            payer
            [ ( memberTx m
              , resolvedOutputs resolution (memberIdentityBytes m)
              )
            | m <- toSend
            ]

-- ---------------------------------------------------------
-- Sending
-- ---------------------------------------------------------

{- | Stop unless a member that is not done yet can still be sent: it is on the
chain with successful scripts, or its window has not ended and everything it
needs is unspent or made by a member still to be sent before it.
-}
sendable :: Run -> Look -> Member -> IO ()
sendable run seen m = case seenOf seen m of
    Landed _ _ -> pure ()
    Lacking gone _
        | closed seen m ->
            stop
                run
                Partial
                (named m <> " cannot be sent any more: its time is over")
        | ref : _ <- gone -> stop run Partial (inputGone m ref)
        | otherwise -> pure ()
    state -> badScripts run m state

-- | Stop on a run of which the windows cannot follow one another.
followable :: Run -> Look -> IO ()
followable run seen = forM_ (cannotFollow seen) $ \(m, latest) ->
    stop
        run
        Partial
        ( named m
            <> ": its time ends before "
            <> ( if memberId latest == memberId m
                    then "it"
                    else "that of " <> named latest
               )
            <> " begins; the run cannot go on"
        )

{- | Stop when the window of the member whose turn it is has not begun. A
later member's window opens by itself, so it stops nothing before its turn.
-}
begun :: Run -> Look -> Member -> IO ()
begun run seen m = forM_ (notBegun seen m) $ \start -> do
    timeOf <- clockReader run [start]
    stop
        run
        Partial
        ( named m
            <> " cannot be sent yet: its time begins at "
            <> T.unpack (clockOf timeOf start)
            <> "; run the same command again later"
        )

{- | Look again, and send this one if it is still to be sent. Every member
seen done must still be, and every one not done yet must still be sendable:
nothing is paid for a run that can be seen not to finish.
-}
sendOne :: Run -> Member -> IO ()
sendOne run m = do
    done <- readIORef (runDone run)
    seen <- look run
    record run seen
    when (incomplete seen) $ nothingKnown run
    let (before, rest) =
            partition
                ( \other ->
                    memberPosition other < memberPosition m
                        || memberId other `Set.member` done
                )
                (savedMembers (runSaved run))
    mapM_ (mustBeDone run seen) before
    mapM_ (sendable run seen) rest
    case seenOf seen m of
        Lacking _ _ -> begun run seen m >> submit run m seen
        state -> badScripts run m state

{- | Sign one transaction, hand it over and wait until it is done. What a
signer or a provider threw is not repeated: it may carry the key.
-}
submit :: Run -> Member -> Look -> IO ()
submit run m before = do
    let Coin fee = memberTx m ^. bodyTxL . feeTxBodyL
    signed <-
        tryJust synchronous
            $ timedTrace
                (narrating run m)
                ( \ms end ->
                    TxSigned
                        (memberStep m)
                        (memberId m)
                        (Just fee)
                        ms
                        (ended end)
                )
            $ do
                let signed = signTx (runWallet run) (memberTx m)
                _ <-
                    evaluate . BL.length $
                        serialize
                            (eraProtVerHigh @ConwayEra)
                            (signedTx signed)
                pure signed
    case signed of
        Left _ -> do
            sent <- readIORef (runHow run)
            stop
                run
                (if Map.null sent then ClientRefusal else Partial)
                ( "signing failed for "
                    <> named m
                    <> "; nothing was sent for it"
                )
        Right ready -> do
            setHow run m "sent-unknown"
            let (lower, upper) = validityOf (signedTx ready)
                -- the tip the look just before this send observed
                tip = case Cage.observedSlot <$> lookTip before of
                    Just (SlotNo slot) -> TipSlot slot
                    Nothing -> TipUnreadable
            answer <-
                tryJust synchronous $
                    timedTrace
                        (narrating run m)
                        ( \ms end ->
                            TxSubmitted
                                { submitStep = memberStep m
                                , submitTxId = memberId m
                                , submitLower = lower
                                , submitUpper = upper
                                , submitTip = tip
                                , submitElapsed = ms
                                , submitFee = Just fee
                                , submitVerdict = submissionVerdict end
                                }
                        )
                        (capSubmit (runCapabilities run) ready)
            case answer of
                Right (Cage.SubmitAccepted _) ->
                    awaitDone run m (signedTx ready)
                Right (Cage.SubmitRefused why) -> refused run m why
                Right (Cage.SubmitWrongNetwork _ _) -> do
                    -- this one went nowhere: what counts is the rest
                    modifyIORef' (runHow run) (Map.delete (memberId m))
                    others <- readIORef (runHow run)
                    stop
                        run
                        (if Map.null others then ClientRefusal else Partial)
                        "the provider serves another network"
                _ ->
                    stop
                        run
                        Partial
                        ( "no answer for "
                            <> named m
                            <> ": it may have been taken. The same command \
                               \looks for it before it sends it again"
                        )

-- | Where the mechanics of one member's send are narrated.
narrating :: Run -> Member -> Tracer IO TxEvent
narrating run m =
    txUnder
        (within (InTransaction (memberStep m)) (envTracer (runEnv run)))

-- | Wait, for as long as the person gave, until the chain shows it done.
awaitDone :: Run -> Member -> ConwayTx -> IO ()
awaitDone run m signed = do
    let notSeen :: IO ()
        notSeen =
            stop
                run
                Partial
                (named m <> ": accepted, not seen on the chain yet")
    waited <-
        tryJust synchronous $
            timedTrace
                (narrating run m)
                ( \ms end ->
                    TxConfirmed (memberStep m) (memberId m) ms $ case end of
                        Right (Just ()) -> Confirmed
                        Right Nothing -> ConfirmTimedOut
                        Left thrown -> ConfirmThrew thrown
                )
                ( timeout (runConfirmSeconds run * 1_000_000) $
                    capConfirm (runCapabilities run) signed
                )
    case waited of
        Right (Just ()) -> setHow run m "sent"
        -- the time given ran out, or the wait said so itself
        Right Nothing -> notSeen
        Left thrown -> case fromException thrown of
            Just failure
                | waitStage failure == UndecidedConfirmationWait ->
                    stop
                        run
                        Partial
                        ( named m
                            <> ": accepted, and its window closed: it is not \
                               \known whether it landed; the same command looks \
                               \for it"
                        )
                | otherwise -> notSeen
            Nothing ->
                unreadAfter
                    "accepted, and its place on the chain could not be read. \
                    \It may land; the same command looks for it before it \
                    \sends it again"
    seen <- look run
    record run seen
    case seenOf seen m of
        PlaceUnread ->
            unreadAfter
                "accepted and seen on the chain, and its place could not be \
                \read again; the same command looks for it before it sends it \
                \again"
        ResultUnread ->
            unreadAfter
                "accepted and on the chain, but its script result could not be \
                \read; the same command reads it again and sends nothing while \
                \it is not shown"
        Lacking _ failed
            | failed ->
                unreadAfter
                    "accepted, not on the chain at the last look, and not every \
                    \read was answered; the same command looks for it before it \
                    \sends it again"
            | otherwise -> notSeen
        state -> badScripts run m state
  where
    unreadAfter :: String -> IO a
    unreadAfter known = stop run NodeUnavailable (named m <> ": " <> known)

{- | A refusal: look once more, because an earlier copy may have landed. No
@dead@ line is written, for a copy may still land.
-}
refused :: Run -> Member -> Text -> IO ()
refused run m why = do
    setHow run m "submission-refused"
    modifyIORef' (runAnswers run) (Map.insert (memberId m) why)
    seen <- look run
    let state = seenOf seen m
    -- an earlier copy is there: this one is found, not refused, and is said
    -- so whether or not the journal can be written
    when (landed state) $ setHow run m "found"
    unwritten <- keep run seen
    case state of
        -- still lacking: the refusal is what stopped the run, and a journal
        -- that could not be written is said beside it
        Lacking _ False ->
            stop run LedgerRefusal $
                "the ledger refused "
                    <> named m
                    <> ": "
                    <> T.unpack why
                    <> foldMap ("; and " <>) unwritten
        _ -> do
            mapM_ (stop run Partial) unwritten
            if unread state
                then nothingKnown run
                else badScripts run m state
