{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.CLI.ContinueSpec
Description : Going on with a run that was saved as a bundle
License     : Apache-2.0

A run signed from a vault is made here as the program makes one: admitted,
built, saved as a bundle and stopped before anything is taken. Each row then
brings the chain to a state, goes on with the run and says what may be sent,
what is signed, what the journal holds and what the receipt says.

One recorder stands at every way a transaction can leave: the session's
submission capability, the provider's own submission, and the provider's
address. It counts what was offered, what the chain took and the signatures
asked of the wallet.
-}
module Singular.CLI.ContinueSpec (spec) where

import Cardano.Crypto.Hash.Class (hashFromBytes, hashFromStringAsHex)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Alonzo.Scripts (AsIx (..), ExUnits (..))
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..))
import Cardano.Ledger.Api.Tx
    ( bodyTxL
    , isValidTxL
    , mkBasicTx
    , txIdTx
    , witsTxL
    )
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , feeTxBodyL
    , inputsTxBodyL
    , mintTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    , referenceInputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( coinTxOutL
    , mkBasicTxOut
    , valueTxOutL
    )
import Cardano.Ledger.Api.Tx.Wits (rdmrsTxWitsL)
import Cardano.Ledger.BaseTypes
    ( StrictMaybe (..)
    , TxIx (..)
    , strictMaybeToMaybe
    )
import Cardano.Ledger.Binary (serialize)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway.Scripts (ConwayPlutusPurpose (..))
import Cardano.Ledger.Core (eraProtVerHigh, hashScript)
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (KeyHash (..), ScriptHash (..))
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.Plutus.Data (Data (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Ledger.Val (inject, (<->))
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , decodeBundle
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( decodeTransactionEnvelope
    )
import Control.Concurrent (threadDelay, threadWaitRead)
import Control.Exception
    ( SomeException
    , bracket
    , evaluate
    , finally
    , fromException
    , throwIO
    , try
    )
import Control.Monad (forM, forM_, unless, void, when)
import Control.Tracer (nullTracer)
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BL
import Data.Foldable (toList)
import Data.IORef
    ( IORef
    , atomicModifyIORef'
    , modifyIORef'
    , newIORef
    , readIORef
    , writeIORef
    )
import Data.List (isInfixOf, isPrefixOf, isSuffixOf, sort)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromJust, fromMaybe, isNothing)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Data.Word (Word32, Word64)
import GHC.Clock (getMonotonicTime)
import Lens.Micro ((%~), (&), (.~), (^.))
import Network.HTTP.Types (status200, status400, status500)
import Network.Wai (rawPathInfo, responseLBS, strictRequestBody)
import Network.Wai.Handler.Warp (testWithApplication)
import System.Directory
    ( copyFile
    , createDirectoryIfMissing
    , doesDirectoryExist
    , doesFileExist
    , getPermissions
    , listDirectory
    , removeFile
    , setOwnerWritable
    , setPermissions
    )
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (SeekMode (AbsoluteSeek))
import System.IO.Unsafe (unsafePerformIO)
import System.Posix.IO
    ( LockRequest (WriteLock)
    , OpenFileFlags (creat)
    , OpenMode (WriteOnly)
    , closeFd
    , createPipe
    , defaultFileFlags
    , openFd
    , setLock
    )
import System.Posix.IO.ByteString (fdRead, fdWrite)
import System.Posix.Process
    ( exitImmediately
    , forkProcess
    , getProcessStatus
    )
import System.Timeout (timeout)
import Test.Hspec
    ( Spec
    , describe
    , expectationFailure
    , it
    , shouldBe
    , shouldReturn
    , shouldSatisfy
    )

import Singular.CLI (runHosted)
import Singular.CLI.Command
    ( CLIError (..)
    , Command (..)
    , ContinueArgs (..)
    , WriteSettings (..)
    , parseCommand
    , singularVersion
    )
import Singular.CLI.CommandRunSpec
    ( Rig (..)
    , Run (..)
    , capabilities
    , externalArgs
    , policyArgs
    , readWallet
    , receiptReason
    , runViaHost
    , standInHost
    , standInScript
    , withRig
    )
import Singular.CLI.Continue (continueRun)
import Singular.CLI.Failure (CommandFailure (..), Env (..))
import Singular.CLI.FlagGroup (OpenedVault (..), Signer (..))
import Singular.CLI.Help (singularHelp)
import Singular.CLI.ManagedState (managedDir, walletPartition)
import Singular.CLI.Promise (Promise (..))
import Singular.CLI.Receipt
    ( BundleState (..)
    , JournalEntry (..)
    , OutcomeClass (ClientRefusal)
    , appendJournal
    , bodiesDir
    , bundleStates
    , exitCodeOf
    , journalPath
    , readJournal
    )
import Singular.CLI.Reconcile (reconcileBundles)
import Singular.CLI.Session (deadLine, readsIn, serviceEnv, txIdHex)
import Singular.CLI.State (neutralHost)

import Singular.CLI.Steps (sendStep, stateWrite)
import Singular.CLI.Stop (creationSeeds, goingOnLines)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Confirmation (ConfirmationFailure (..))
import Singular.Registry.Deployment (renderOutRef)
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider
    ( HistoryFailure (..)
    , LedgerProvider (..)
    , Network (..)
    , OutputQuery (..)
    , ReadFailure (..)
    , Session (..)
    , SubmitResult (..)
    )
import Singular.Registry.ProviderAddress
    ( providerAddress
    , shownAddress
    )
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , advanceChain
    , chainNow
    , hideFromHistory
    , jumpChainTo
    , recordTransaction
    , rollBackTransaction
    )
import Singular.Registry.SessionIO qualified as SessionIO
import Singular.Registry.SessionServices qualified as Services
import Singular.Registry.Signing (SignedTx, signTx, signedTx)
import Singular.Registry.WaitTypes (WaitFailure (..), WaitStage (..))
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , parseSignKey
    , walletFromSignKey
    )
import Singular.State.Preimage (stateTokenName)
import Singular.State.Records (genesisRedeemer)

-- ---------------------------------------------------------
-- The world of one row
-- ---------------------------------------------------------

-- | How the recorder answers one hand-over.
data Answer
    = -- | the chain takes it and says so
      Take
    | -- | no answer, and the chain does not have it
      DropNotTaken
    | -- | the chain takes it and the answer is lost
      LoseAnswer
    | -- | accepted, and the wait says it was not seen
      AcceptUnseen
    | -- | accepted, and the wait never returns
      Stall
    | -- | taken, and seen only after this many seconds
      SlowSeen Int
    | -- | refused, after this has happened on the chain
      Refuse (World -> ConwayTx -> IO ())
    | -- | taken with failed scripts
      TakeFailing
    | -- | taken, with no script result to be had
      TakeUnshown
    | -- | answered for another network
      OtherNetwork

-- | A read of the provider that a row can make fail.
data Reading = TipRead | PlaceRead | OutputRead | HistoryRead | TimeRead
    deriving stock (Eq, Show)

data World = World
    { wRig :: Rig
    , wRoot :: FilePath
    -- ^ the state root given to the command
    , wEntered :: IORef Int
    -- ^ calls of the submission capability, counted on entry
    , wHanded :: IORef [Text]
    , wDirect :: IORef Int
    -- ^ submissions straight at the provider
    , wHttp :: IORef [BS.ByteString]
    -- ^ requests at the provider's address
    , wIncluded :: IORef [Text]
    , wSigned :: IORef Int
    , wReads :: IORef Int
    , wScreen :: IORef [Text]
    , wPlan :: IORef (Maybe [Text])
    -- ^ what was on the screen when the first signature was asked
    , wOnShown :: IORef (IO ())
    , wAnswers :: IORef [(Text, Answer)]
    , wStalled :: IORef [(Text, Maybe Int)]
    -- ^ confirmations that return late, or never
    , wStalledAt :: IORef (Maybe Double)
    -- ^ when the confirmation that never returns was asked
    , wOnConfirm :: IORef [(Text, IO ())]
    , wFailing :: IORef [Reading]
    , wFailOnce :: IORef [Reading]
    -- ^ reads that fail the next time only
    , wDownRefs :: IORef [TxIn]
    -- ^ outputs that cannot be read
    , wSignFails :: IORef (Maybe Int)
    -- ^ the signature, counted from one, that fails
    }

withWorld :: (World -> IO a) -> IO a
withWorld use = withRig $ \rig -> do
    world <-
        World rig (rigDir rig </> "state")
            <$> newIORef 0
            <*> newIORef []
            <*> newIORef 0
            <*> newIORef []
            <*> newIORef []
            <*> newIORef 0
            <*> newIORef 0
            <*> newIORef []
            <*> newIORef Nothing
            <*> newIORef (pure ())
            <*> newIORef []
            <*> newIORef []
            <*> newIORef Nothing
            <*> newIORef []
            <*> newIORef []
            <*> newIORef []
            <*> newIORef []
            <*> newIORef Nothing
    use world

-- | The application the folders of these rows are named after.
fixedPolicy :: PolicyID
fixedPolicy = PolicyID (hashScript standInScript)

folderUnder :: Word32 -> Wallet -> FilePath -> FilePath
folderUnder magic signer root =
    managedDir
        root
        magic
        (fixedPolicy, AssetName mempty)
        (walletPartition signer)

folderOf :: World -> FilePath
folderOf w = folderUnder 42 (rigWallet (wRig w)) (wRoot w)

-- ---------------------------------------------------------
-- Transactions of a run
-- ---------------------------------------------------------

-- | The end of the window of a transaction that stays open through a row.
late :: Word64
late = 10_000

-- | A slot the tip of a fresh chain is well under.
soon :: Word64
soon = 500

-- | An output a run can spend, with what it holds.
type Funds = (TxIn, Coin)

wallet :: World -> IO [Funds]
wallet w = do
    held <- readWallet (wRig w)
    pure
        [ (ref, amount)
        | (ref, out) <- held
        , let MaryValue amount _ = out ^. valueTxOutL
        ]

-- | A payment of the wallet to itself, with its fee and the end of its window.
paying :: World -> Funds -> Integer -> Maybe Word64 -> ConwayTx
paying w (input, held) cost end =
    mkBasicTx $
        mkBasicTxBody
            & inputsTxBodyL .~ Set.singleton input
            & outputsTxBodyL
                .~ StrictSeq.singleton
                    ( mkBasicTxOut
                        (walletAddr (rigWallet (wRig w)))
                        (inject held <-> inject (Coin cost))
                    )
            & feeTxBodyL .~ Coin cost
            & vldtTxBodyL
                .~ ValidityInterval
                    SNothing
                    (maybe SNothing (SJust . SlotNo) end)

-- | The output a payment makes, for the next one to spend.
following :: ConwayTx -> Funds -> Funds
following tx (_, held) =
    ( TxIn (txIdTx tx) (TxIx 0)
    , case toList (tx ^. bodyTxL . outputsTxBodyL) of
        out : _ -> out ^. coinTxOutL
        [] -> held
    )

-- | Pay this much of the first output's ada to another address.
gifting :: Addr -> Integer -> ConwayTx -> ConwayTx
gifting to gift tx =
    tx
        & bodyTxL . outputsTxBodyL %~ \outs ->
            case toList outs of
                out : rest ->
                    StrictSeq.fromList
                        ( (out & coinTxOutL %~ (\(Coin c) -> Coin (c - gift)))
                            : rest
                                <> [mkBasicTxOut to (inject (Coin gift))]
                        )
                [] -> outs

-- | The fees of a run's payments, in its order: no two alike.
fees :: [Integer]
fees = [400_000, 500_000, 600_000]

-- | A run of payments, each spending the one before it.
chain :: World -> [Maybe Word64] -> IO [ConwayTx]
chain w ends = do
    first : _ <- wallet w
    pure (go first (zip fees ends))
  where
    go _ [] = []
    go funds ((cost, end) : rest) =
        let tx = paying w funds cost end
        in  tx : go (following tx funds) rest

threeOpen :: World -> IO (ConwayTx, ConwayTx, ConwayTx)
threeOpen w =
    chain w [Just late, Just late, Just late] >>= \case
        [a, b, c] -> pure (a, b, c)
        _ -> fail "three transactions"

-- | Two payments that spend different outputs of the wallet.
twoApart
    :: World -> Maybe Word64 -> Maybe Word64 -> IO (ConwayTx, ConwayTx)
twoApart w one two = do
    first : second : _ <- wallet w
    pure (paying w first 400_000 one, paying w second 500_000 two)

identity :: ConwayTx -> Text
identity = txIdHex

-- ---------------------------------------------------------
-- The first run: admitted, built, saved, nothing taken
-- ---------------------------------------------------------

{- | A provider address that takes nothing: every request is kept and
answered with a failure.
-}
withAddress :: World -> Word32 -> (ProviderSettings -> IO a) -> IO a
withAddress w magic use =
    testWithApplication (pure endpoint) $ \port ->
        use
            ( ProviderSettings
                ( fromJust
                    (providerAddress ("http://127.0.0.1:" <> show port))
                )
                magic
                Nothing
                Nothing
            )
  where
    endpoint request answer = do
        atomicModifyIORef' (wHttp w) $ \seen ->
            (seen <> [rawPathInfo request], ())
        answer (responseLBS status500 [] "")

vaultSettings :: ProviderSettings -> Wallet -> WriteSettings
vaultSettings provider signer =
    WriteSettings
        { writeProvider = provider
        , writeSigner = SignerVaultOpened (OpenedVault signer)
        , writeConfirmTimeout = Just 1
        }

-- | An environment with the rig's own capabilities and no recorder.
plain :: World -> Env
plain w =
    Env
        { envTracer = rigTracer rig
        , envSigningNotice = \_ -> pure ()
        , envProgram = "singular registry"
        , envSource = "fixture"
        , envReads = \_ k -> k (capabilities rig)
        , envReaderReads = \_ k -> k (capabilities rig)
        , envWrites = \_ k -> k (capabilities rig)
        }
  where
    rig = wRig w

{- | The vault run of these transactions, admitted as a registry write is:
it stops where the provider refuses, or before, at admission.
-}
vaultRun
    :: World
    -> Env
    -> ProviderSettings
    -> Maybe FilePath
    -> [ConwayTx]
    -> IO (Either SomeException Aeson.Value)
vaultRun w =
    vaultRunAs (rigWallet (wRig w)) w

vaultRunAs
    :: Wallet
    -> World
    -> Env
    -> ProviderSettings
    -> Maybe FilePath
    -> [ConwayTx]
    -> IO (Either SomeException Aeson.Value)
vaultRunAs signer _ env provider root txs =
    try
        $ stateWrite
            env
            root
            (fixedPolicy, AssetName mempty)
            "probe"
            (vaultSettings provider signer)
        $ \wc _ -> do
            let absent = HoldsToken fixedPolicy (AssetName "absent")
            forM_ txs $ \tx ->
                void . sendStep wc "probe" ["wallet"] (const absent) $
                    \_ -> pure (tx, ())
            pure (Aeson.object ["command" Aeson..= ("probe" :: Text)])

-- | The bundles saved in a folder, each by its hash.
bundlesIn :: FilePath -> IO [Text]
bundlesIn dir = do
    createDirectoryIfMissing True (bodiesDir dir)
    names <- listDirectory (bodiesDir dir)
    pure
        [ T.pack (takeWhile (/= '.') (drop (length prefix) name))
        | name <- names
        , prefix `isPrefixOf` name
        , ".bundle" `isSuffixOf` name
        ]
  where
    prefix = "bundle-"

bundlePathIn :: FilePath -> Text -> FilePath
bundlePathIn dir hash =
    bodiesDir dir </> ("bundle-" <> T.unpack hash <> ".bundle")

-- | The transactions a bundle file holds, in its order.
membersOf :: FilePath -> IO [ConwayTx]
membersOf path = do
    bytes <- BS.readFile path
    bundle <- either (fail . show) pure (decodeBundle bytes)
    forM (toList (bundleTransactions bundle)) $ \entry ->
        either (fail . show) pure $
            decodeTransactionEnvelope (bundleTxEnvelope entry)

saved :: World -> [ConwayTx] -> IO Text
saved w = savedUnder w (Just (wRoot w)) (folderOf w)

{- | The first run, checked: it stopped at the provider, saved exactly these
members, and journalled one waiting line for each and nothing else.
-}
savedUnder
    :: World -> Maybe FilePath -> FilePath -> [ConwayTx] -> IO Text
savedUnder w root dir txs = do
    ran <- withAddress w 42 $ \provider -> vaultRun w (plain w) provider root txs
    case ran of
        Left _ -> pure ()
        Right done -> fail ("the first run did not stop: " <> show done)
    hash <-
        bundlesIn dir >>= \case
            [hash] -> pure hash
            other ->
                fail ("the first run saved " <> show (length other) <> " bundles")
    held <- membersOf (bundlePathIn dir hash)
    map identity held `shouldBe` map identity txs
    events dir
        `shouldReturn` map ((,"waiting-for-signatures") . identity) txs
    -- the first run got as far as sending
    readIORef (wHttp w) >>= (`shouldSatisfy` (not . null))
    -- what the first run asked of the provider is its own
    writeIORef (wHttp w) []
    pure hash

-- ---------------------------------------------------------
-- The chain, moved by hand
-- ---------------------------------------------------------

needed :: ConwayTx -> [TxIn]
needed tx =
    Set.toList $
        (tx ^. bodyTxL . inputsTxBodyL)
            <> (tx ^. bodyTxL . collateralInputsTxBodyL)
            <> (tx ^. bodyTxL . referenceInputsTxBodyL)

unspent :: World -> ConwayTx -> IO Bool
unspent w tx = do
    facts <- chainNow (rigChain (wRig w))
    pure (all (`Map.member` csUTxO facts) (needed tx))

-- | Whether the next block is still inside the transaction's window.
inWindow :: World -> ConwayTx -> IO Bool
inWindow w tx = do
    facts <- chainNow (rigChain (wRig w))
    let next = maybe 1 (succ . fst) (csTip facts)
        ValidityInterval start end = tx ^. bodyTxL . vldtTxBodyL
    pure $
        maybe True (<= next) (strictMaybeToMaybe start)
            && maybe True (next <) (strictMaybeToMaybe end)

-- | The chain takes a transaction, as a ledger does.
lands :: World -> ConwayTx -> IO ()
lands w tx = do
    let chain' = rigChain (wRig w)
        spent = Set.toList (tx ^. bodyTxL . inputsTxBodyL)
        made = zip [0 ..] (toList (tx ^. bodyTxL . outputsTxBodyL))
    recordTransaction chain' tx
    advanceChain chain' $ \facts ->
        facts
            { csUTxO =
                Map.union
                    ( Map.fromList
                        [(TxIn (txIdTx tx) (TxIx ix), out) | (ix, out) <- made]
                    )
                    (foldr Map.delete (csUTxO facts) spent)
            }
    modifyIORef' (wIncluded w) (<> [identity tx])

-- | The chain holds a transaction whose scripts failed: it makes nothing.
landsFailing :: World -> ConwayTx -> IO ()
landsFailing w tx = do
    let chain' = rigChain (wRig w)
    recordTransaction chain' (tx & isValidTxL .~ IsValid False)
    advanceChain chain' id
    modifyIORef' (wIncluded w) (<> [identity tx])

-- | The chain has it and cannot show what its scripts did.
landsUnshown :: World -> ConwayTx -> IO ()
landsUnshown w tx = do
    landsFailing w tx
    hidden w tx

hidden :: World -> ConwayTx -> IO ()
hidden w tx = hideFromHistory (rigChain (wRig w)) (txIdTx tx)

rolledBack :: World -> ConwayTx -> IO ()
rolledBack w tx =
    rollBackTransaction (rigChain (wRig w)) (txIdTx tx)

-- | Something else spends an output.
spentElsewhere :: World -> TxIn -> IO ()
spentElsewhere w ref =
    advanceChain (rigChain (wRig w)) $ \facts ->
        facts{csUTxO = Map.delete ref (csUTxO facts)}

tipAt :: World -> Word64 -> IO ()
tipAt w = jumpChainTo (rigChain (wRig w)) . SlotNo

{- | A hand-over of an earlier run, as the recorder counts them: offered, and
taken when the row says so.
-}
handedBefore :: World -> ConwayTx -> Bool -> IO ()
handedBefore w tx applied = do
    modifyIORef' (wHanded w) (<> [identity tx])
    when applied (lands w tx)

-- ---------------------------------------------------------
-- The recorder
-- ---------------------------------------------------------

handOver :: World -> SignedTx -> IO SubmitResult
handOver w signed = do
    -- the call is counted before the signature it may carry is made
    modifyIORef' (wEntered w) (+ 1)
    let tx = signedTx signed
        name = identity tx
    void . evaluate . BL.length $
        serialize (eraProtVerHigh @ConwayEra) tx
    modifyIORef' (wHanded w) (<> [name])
    answer <-
        atomicModifyIORef' (wAnswers w) $ \queued ->
            case break ((== name) . fst) queued of
                (before, (_, chosen) : rest) -> (before <> rest, chosen)
                (_, []) -> (queued, Take)
    let accepted = SubmitAccepted (txIdTx tx)
    case answer of
        Take -> do
            fresh <- unspent w tx
            open <- inWindow w tx
            if fresh && open
                then lands w tx >> pure accepted
                else pure (SubmitRefused "an input or the window is gone")
        DropNotTaken -> pure (SubmitFailed "no answer")
        LoseAnswer -> do
            lands w tx
            pure (SubmitUncertain "the answer was lost")
        AcceptUnseen -> pure accepted
        Stall -> do
            modifyIORef' (wStalled w) (<> [(name, Nothing)])
            pure accepted
        SlowSeen seconds -> do
            lands w tx
            modifyIORef' (wStalled w) (<> [(name, Just seconds)])
            pure accepted
        Refuse happens -> do
            happens w tx
            pure (SubmitRefused "the ledger said no")
        TakeFailing -> landsFailing w tx >> pure accepted
        TakeUnshown -> landsUnshown w tx >> pure accepted
        OtherNetwork ->
            pure (SubmitWrongNetwork (Network 1) (Network 42))

confirmed :: World -> ConwayTx -> IO ()
confirmed w tx = do
    let name = identity tx
    hooks <- readIORef (wOnConfirm w)
    forM_ [act | (on, act) <- hooks, on == name] id
    stalled <- readIORef (wStalled w)
    case lookup name stalled of
        Just (Just seconds) -> threadDelay (seconds * 1_000_000)
        Just Nothing -> do
            getMonotonicTime >>= writeIORef (wStalledAt w) . Just
            threadDelay 60_000_000
        Nothing -> pure ()
    included <- readIORef (wIncluded w)
    unless (name `elem` included) $
        throwIO (WaitFailure SessionConfirmationWait (txIdTx tx) 1 1 Nothing)

-- | The provider with its reads counted and the ones a row names failing.
watched :: World -> LedgerProvider w IO -> LedgerProvider w IO
watched w provider =
    provider
        { acquire = \request action ->
            acquire provider request (action . broken)
        , submitTx = \_ _ -> do
            modifyIORef' (wDirect w) (+ 1)
            pure (SubmitFailed "not the way to send")
        }
  where
    down = BackendReadFailure "the provider is down"
    reading what broke otherwise' = do
        modifyIORef' (wReads w) (+ 1)
        failing <- readIORef (wFailing w)
        now <- atomicModifyIORef' (wFailOnce w) $ \queued ->
            (filter (/= what) queued, what `elem` queued)
        if now || what `elem` failing
            then pure (Left broke)
            else otherwise'
    outputsOf session selector = do
        downed <- readIORef (wDownRefs w)
        case selector of
            AtTxIn ref | ref `elem` downed -> pure (Left down)
            _ -> reading OutputRead down (outputs session selector)
    broken session =
        session
            { tipObservation = reading TipRead down (tipObservation session)
            , networkTime = reading TimeRead down (networkTime session)
            , inclusion = reading PlaceRead down . inclusion session
            , outputs = outputsOf session
            , transactions =
                reading HistoryRead (HistoryReadFailure down)
                    . transactions session
            }

continuing :: World -> Env
continuing w =
    (plain w)
        { envSigningNotice = \make -> do
            said <- make
            modifyIORef' (wScreen w) (<> said)
            act <- readIORef (wOnShown w)
            writeIORef (wOnShown w) (pure ())
            act
        , envReads = \_ k -> k recorded
        , envReaderReads = \_ k -> k recorded
        , envWrites = \_ k -> k recorded
        }
  where
    recorded =
        let base = capabilities (wRig w)
            (network, provider) = capReads base
        in  base
                { capReads = (network, watched w provider)
                , capSubmit = handOver w
                , capConfirm = confirmed w
                }

{- | The wallet of the vault, its signatures counted and able to fail; the
screen as it stood at the first of them is kept.
-}
counted :: World -> Wallet -> Wallet
counted w signer =
    signer
        { walletSignBody = \body -> unsafePerformIO $ do
            n <- atomicModifyIORef' (wSigned w) (\k -> (k + 1, k + 1))
            plan <- readIORef (wPlan w)
            when (isNothing plan) $
                readIORef (wScreen w) >>= writeIORef (wPlan w) . Just
            failsAt <- readIORef (wSignFails w)
            when (failsAt == Just n) $
                fail ("the signer broke while holding " <> secretHex)
            pure (walletSignBody signer body)
        }
{-# NOINLINE counted #-}

-- | The rig's signing key as its file holds it.
secretHex :: String
secretHex = BC.unpack (B16.encode (BC.replicate 32 'w'))

-- ---------------------------------------------------------
-- Going on
-- ---------------------------------------------------------

data Ended = Ended
    { endedStatus :: Int
    , endedReason :: Text
    , endedReceipt :: Aeson.Object
    }

data Going = Going
    { goingRoot :: Maybe FilePath
    , goingMagic :: Word32
    , goingWallet :: Wallet
    , goingConfirm :: Int
    -- ^ the seconds given for a confirmation
    }

usual :: World -> Going
usual w = Going (Just (wRoot w)) 42 (rigWallet (wRig w)) 1

{- | Go on with a run. Whatever the row is about, nothing may leave by
another way than the submission capability.
-}
goWith :: World -> Going -> Text -> IO Ended
goWith = goAs "registry continue"

-- | 'goWith' as the program that says this name for the command.
goAs :: Text -> World -> Going -> Text -> IO Ended
goAs program w going hash =
    withAddress w (goingMagic going) $ \provider -> do
        answer <-
            try @CommandFailure $
                continueRun
                    program
                    (continuing w)
                    (goingRoot going)
                    (vaultSettings provider (counted w (goingWallet going)))
                        { writeConfirmTimeout = Just (goingConfirm going)
                        }
                    hash
        readIORef (wHttp w) `shouldReturn` []
        readIORef (wDirect w) `shouldReturn` 0
        pure $ case answer of
            Right (Aeson.Object receipt) -> Ended 0 "" receipt
            Right other ->
                Ended 0 (T.pack ("no receipt object: " <> show other)) mempty
            Left (CommandFailure class_ why fields) ->
                Ended
                    (status (exitCodeOf class_))
                    (T.pack why)
                    ( KeyMap.fromList
                        [(Key.fromText k, v) | (k, v) <- fields]
                    )
  where
    status = \case
        ExitSuccess -> 0
        ExitFailure n -> n

goOn :: World -> Text -> IO Ended
goOn w = goWith w (usual w)

-- ---------------------------------------------------------
-- What a row looks at
-- ---------------------------------------------------------

-- | What the list says of one member.
data Shown = OnChain | ToSend Text

{- | The whole list as it has to stand before the first signature, for a
chain whose tip is where it is now.
-}
listOf
    :: World
    -> Text
    -> [(ConwayTx, Shown)]
    -> Text
    -> Text
    -> Word64
    -> IO [Text]
listOf w hash members toPay leaving end = do
    facts <- chainNow (rigChain (wRig w))
    tip <- maybe (fail "no tip") (pure . fst) (csTip facts)
    endMs <- msOf w end
    tipMs <- msOf w (unSlotNo tip)
    let count = T.pack (show (length members))
        line n (tx, shown) =
            T.pack (show (n :: Int))
                <> "/"
                <> count
                <> " probe "
                <> identity tx
                <> case shown of
                    OnChain -> ": on the chain, not sent again"
                    ToSend fee -> ": will be sent, fee " <> fee <> " ADA"
    clock <- clockOf w end
    pure $
        ["bundle " <> hash <> ", \"probe\""]
            <> zipWith line [1 ..] members
            <> [ "to pay now: " <> toPay <> " ADA in fees"
               , leaving
                    <> " ADA leaves your wallet if every transaction succeeds \
                       \(held by scripts, deposits, or paid to others)"
               , "the first of these to expire can land until "
                    <> clock
                    <> " ("
                    <> T.pack (show ((endMs - tipMs) `div` 60_000))
                    <> " minutes after the tip)"
               ]

-- | The list of three payments, all of them still to be sent.
allThree
    :: World -> Text -> (ConwayTx, ConwayTx, ConwayTx) -> IO [Text]
allThree w hash (a, b, c) =
    listOf
        w
        hash
        [ (a, ToSend "0.400000")
        , (b, ToSend "0.500000")
        , (c, ToSend "0.600000")
        ]
        "1.500000"
        "0.000000"
        late

handed :: World -> IO [Text]
handed = readIORef . wHanded

entered :: World -> IO Int
entered = readIORef . wEntered

taken :: World -> IO [Text]
taken = readIORef . wIncluded

signatures :: World -> IO Int
signatures = readIORef . wSigned

screen :: World -> IO [Text]
screen = readIORef . wScreen

screenText :: World -> IO Text
screenText w = T.unlines <$> screen w

planOf :: World -> IO [Text]
planOf w = fromMaybe [] <$> readIORef (wPlan w)

objects :: Text -> Ended -> [Aeson.Object]
objects field e = case KeyMap.lookup (Key.fromText field) (endedReceipt e) of
    Just (Aeson.Array xs) -> [o | Aeson.Object o <- toList xs]
    _ -> []

textOf :: Text -> Aeson.Object -> Text
textOf field o = case KeyMap.lookup (Key.fromText field) o of
    Just (Aeson.String t) -> t
    _ -> ""

continuedOf :: Ended -> Aeson.Object
continuedOf e = case KeyMap.lookup "continued" (endedReceipt e) of
    Just (Aeson.Object o) -> o
    _ -> mempty

-- | What the receipt says became of each transaction.
hows :: Ended -> [(Text, Text)]
hows e =
    [(textOf "identity" o, textOf "how" o) | o <- objects "submissions" e]

{- | The receipt of a run of these members: the run's hash, and for every
member, in order, what became of it.
-}
keeps :: Ended -> Text -> [(ConwayTx, Text)] -> IO ()
keeps e hash members = do
    textOf "bundleHash" (continuedOf e) `shouldBe` hash
    hows e `shouldBe` [(identity tx, how) | (tx, how) <- members]

-- | What stands in the way, as the receipt lists it.
obstacles :: Ended -> [(Text, Text)]
obstacles e =
    [(textOf "kind" o, textOf "identity" o) | o <- objects "obstacles" e]

-- | These are the obstacles listed, and there is no other.
blocks :: Ended -> [(Text, ConwayTx)] -> IO ()
blocks e wanted =
    sort (obstacles e)
        `shouldBe` sort [(kind, identity tx) | (kind, tx) <- wanted]

events :: FilePath -> IO [(Text, Text)]
events dir = map (\e -> (journalTxId e, journalEvent e)) <$> readJournal dir

landedOf, deadOf :: World -> IO [Text]
landedOf w = do
    lines' <- events (folderOf w)
    pure [tx | (tx, "landed") <- lines']
deadOf w = do
    lines' <- events (folderOf w)
    pure [tx | (tx, "dead") <- lines']

-- | Every file of a folder and its bytes, the lock aside.
snapshot :: FilePath -> IO [(FilePath, BS.ByteString)]
snapshot dir = sort <$> go ""
  where
    go under = do
        names <- listDirectory (dir </> under)
        concat <$> mapM (entry . (under </>)) (filter (/= ".lock") names)
    entry path = do
        folder <- doesDirectoryExist (dir </> path)
        if folder
            then go path
            else pure . (path,) <$> BS.readFile (dir </> path)

journalBytes :: World -> IO BS.ByteString
journalBytes w = BS.readFile (journalPath (folderOf w))

-- | A stop by its status and a phrase of its reason.
stops :: Ended -> Int -> Text -> IO ()
stops e status phrase =
    (endedStatus e, endedReason e) `shouldSatisfy` \(got, why) ->
        got == status && phrase `T.isInfixOf` why

succeeds :: Ended -> IO ()
succeeds e = (endedStatus e, endedReason e) `shouldBe` (0, "")

-- | Nothing was signed or sent.
quiet :: World -> IO ()
quiet w = do
    signatures w `shouldReturn` 0
    entered w `shouldReturn` 0

-- | A dead line for a member, made as the run that gives one up makes it.
givenUp :: World -> ConwayTx -> Text -> IO ()
givenUp w tx why = do
    entries <- readJournal (folderOf w)
    forM_
        [ e
        | e <- entries
        , journalTxId e == identity tx
        , journalEvent e == "waiting-for-signatures"
        ]
        $ \waiting ->
            appendJournal (folderOf w) (deadLine waiting "7.0a0b" why)

-- | What the next write would journal of the waiting bundle, now.
reconciled :: World -> IO ()
reconciled w =
    SessionIO.withLatest
        (readsIn "fixture" (rigTracer (wRig w)) (capabilities (wRig w)))
        $ \view ->
            void (reconcileBundles "probe" (folderOf w) view)

-- | When a slot starts, in milliseconds.
msOf :: World -> Word64 -> IO Integer
msOf w slot =
    SessionIO.withLatest
        (readsIn "fixture" (rigTracer (wRig w)) (capabilities (wRig w)))
        $ \session ->
            Services.slotStart session (SlotNo slot) >>= \case
                Left why -> fail ("no time for a slot: " <> show why)
                Right ms -> pure ms

-- | The clock time of a slot, as a person reads it.
clockOf :: World -> Word64 -> IO Text
clockOf w slot = do
    ms <- msOf w slot
    pure . T.pack $
        formatTime
            defaultTimeLocale
            "%H:%M UTC"
            (posixSecondsToUTCTime (fromIntegral ms / 1000))

{- | The end of a window as it is shown where the words lead to a new run:
the slot, and the day and time to the second, never earlier than the end.
-}
wholeClockOf :: World -> Word64 -> IO Text
wholeClockOf w slot = do
    ms <- msOf w slot
    pure . T.pack $
        "slot "
            <> show slot
            <> ", "
            <> formatTime
                defaultTimeLocale
                "%Y-%m-%d %H:%M:%S UTC"
                ( posixSecondsToUTCTime
                    (fromIntegral ((ms + 999) `div` 1000))
                )

{- | Another process holding the folder's lock, taken as a write takes it,
until the row releases it.
-}
lockedElsewhere :: FilePath -> (IO () -> IO a) -> IO a
lockedElsewhere dir use = do
    createDirectoryIfMissing True dir
    (readyRead, readyWrite) <- createPipe
    (goRead, goWrite) <- createPipe
    child <- forkProcess $ do
        closeFd readyRead
        closeFd goWrite
        fd <-
            openFd
                (dir </> ".lock")
                WriteOnly
                defaultFileFlags{creat = Just 0o644}
        setLock fd (WriteLock, AbsoluteSeek, 0, 0)
        _ <- fdWrite readyWrite "k"
        _ <- fdRead goRead 1
        exitImmediately ExitSuccess
    closeFd readyWrite
    closeFd goRead
    ready <- timeout 10_000_000 (threadWaitRead readyRead)
    when (isNothing ready) $ fail "the other process never took the lock"
    _ <- fdRead readyRead 1
    released <- newIORef False
    let release = do
            done <- readIORef released
            unless done $ do
                writeIORef released True
                _ <- fdWrite goWrite "g"
                void (getProcessStatus True False child)
    use release `finally` release

withVariable :: String -> String -> IO a -> IO a
withVariable name value action =
    bracket
        (lookupEnv name <* setEnv name value)
        (maybe (unsetEnv name) (setEnv name))
        (const action)

-- ---------------------------------------------------------
-- The rows
-- ---------------------------------------------------------

spec :: Spec
spec = describe "going on with a run saved as a bundle" $ do
    theRecorder
    normalSend
    thePlan
    afterAStop
    aMemberLandsAlone
    aMemberIsGone
    anInputIsGone
    theScriptResult
    moreThanOneObstacle
    deadAndExpired
    aReadFails
    theRecord
    theWindowEnd
    theRest
    theCommand
    theFirstStop
    theWholeRest
    notBegunYet
    keptWhatWasSeen
    aReadThatFailsOnce
    everyObstacle
    aCreationThatCannotGoOn
    anotherNetwork
    theWords

theRecorder :: Spec
theRecorder = describe "the recorder itself, without the command"
    $ it
        "sees a hand-over, one straight at the provider and a request at its address"
    $ withWorld
    $ \w -> do
        (a, _, _) <- threeOpen w
        let signer = counted w (rigWallet (wRig w))
        withAddress w 42 $ \provider ->
            envWrites (continuing w) provider $ \caps -> do
                _ <- capSubmit caps (signTx signer a)
                let (network, provider') = capReads caps
                _ <- submitTx provider' network (signTx signer a)
                pure ()
        entered w `shouldReturn` 1
        handed w `shouldReturn` [identity a]
        signatures w >>= (`shouldSatisfy` (>= 1))
        readIORef (wDirect w) `shouldReturn` 1
        (b, _) <- twoApart w (Just late) (Just late)
        _ <- withAddress w 42 $ \provider ->
            vaultRun w (plain w) provider (Just (wRoot w)) [b]
        readIORef (wHttp w) >>= (`shouldSatisfy` (not . null))

normalSend :: Spec
normalSend = describe "a run stopped after signing, nothing sent" $ do
    it
        "is the control: each is handed over once, taken once and signed once"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            before <- snapshot (folderOf w)
            wanted <- allThree w hash (a, b, c)
            e <- goOn w hash
            succeeds e
            planOf w `shouldReturn` wanted
            let names = map identity [a, b, c]
            handed w `shouldReturn` names
            entered w `shouldReturn` 3
            taken w `shouldReturn` names
            signatures w `shouldReturn` 3
            keeps e hash [(a, "sent"), (b, "sent"), (c, "sent")]
            obstacles e `shouldBe` []
            landedOf w `shouldReturn` names
            deadOf w `shouldReturn` []
            -- the journal only grew; the saved bytes are as they were
            after <- snapshot (folderOf w)
            let kept = filter ((/= "journal.jsonl") . fst)
                journalOf = fromMaybe "" . lookup "journal.jsonl"
            kept after `shouldBe` kept before
            journalOf after
                `shouldSatisfy` BS.isPrefixOf (journalOf before)
    it "names itself and the run, and says what it does not make again" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            e <- goOn w hash
            textOf "command" (endedReceipt e) `shouldBe` "registry continue"
            textOf "command" (continuedOf e) `shouldBe` "probe"
            textOf "bundleHash" (continuedOf e) `shouldBe` hash
            textOf "note" (continuedOf e)
                `shouldBe` "the result fields and the files of \"probe\" are not \
                           \made again"

thePlan :: Spec
thePlan = describe "the list shown before the first signature" $
    it "names every member, what will be done with it, and what is to pay" $
        withWorld $ \w -> do
            -- the one already on the chain has the earliest end and pays
            -- one ada to somebody else; the last one pays two
            other <- walletAddr <$> otherWallet
            first : _ <- wallet w
            let a = gifting other 1_000_000 (paying w first 400_000 (Just 5_000))
                b = paying w (following a first) 500_000 (Just late)
                c =
                    gifting other 2_000_000 $
                        paying w (following b first) 600_000 (Just 8_000)
            hash <- saved w [a, b, c]
            handedBefore w a True
            wanted <-
                listOf
                    w
                    hash
                    [(a, OnChain), (b, ToSend "0.500000"), (c, ToSend "0.600000")]
                    "1.100000"
                    "2.000000"
                    8_000
            e <- goOn w hash
            succeeds e
            planOf w `shouldReturn` wanted
            -- what was sent is the part of the list marked to be sent
            handed w `shouldReturn` map identity [a, b, c]
            entered w `shouldReturn` 2

afterAStop :: Spec
afterAStop = describe "after a first run that stopped part way" $ do
    it "sends what was dropped and not taken, and the rest" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            handedBefore w b False
            e <- goOn w hash
            succeeds e
            handed w `shouldReturn` map identity [a, b, b, c]
            taken w `shouldReturn` map identity [a, b, c]
            keeps e hash [(a, "found"), (b, "sent"), (c, "sent")]
    it "does not send again one taken whose answer was lost" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            handedBefore w b True
            e <- goOn w hash
            succeeds e
            handed w `shouldReturn` map identity [a, b, c]
            keeps e hash [(a, "found"), (b, "found"), (c, "sent")]
    it
        "hands over one seen late again, finds it at the second look and goes on"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            handedBefore w b False
            writeIORef (wAnswers w) [(identity b, Refuse lands)]
            e <- goOn w hash
            succeeds e
            handed w `shouldReturn` map identity [a, b, b, c]
            taken w `shouldReturn` map identity [a, b, c]
            keeps e hash [(a, "found"), (b, "found"), (c, "sent")]
            deadOf w `shouldReturn` []
    it
        "stops at a refusal it cannot explain, leaves the bundle waiting, and goes on later"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            handedBefore w b False
            writeIORef
                (wAnswers w)
                [(identity b, Refuse (\_ _ -> pure ()))]
            e <- goOn w hash
            stops e 11 "refused"
            endedReason e `shouldSatisfy` T.isInfixOf "the ledger said no"
            keeps
                e
                hash
                [(a, "found"), (b, "submission-refused"), (c, "not-sent")]
            [ textOf "ledgerAnswer" o
              | o <- objects "submissions" e
              , textOf "identity" o == identity b
              ]
                `shouldBe` ["the ledger said no"]
            deadOf w `shouldReturn` []
            landedOf w `shouldReturn` [identity a]
            lands w b
            again <- goOn w hash
            succeeds again
            handed w `shouldReturn` map identity [a, b, b, c]
    forM_
        [ ("with failed scripts", landsFailing, "scripts failed")
        ,
            ( "with no script result shown"
            , landsUnshown
            , "script result is not shown"
            )
        ]
        $ \(name, land, phrase) ->
            it ("stops at a refusal whose second look finds it " <> name) $
                withWorld $ \w -> do
                    (a, b, c) <- threeOpen w
                    hash <- saved w [a, b, c]
                    writeIORef (wAnswers w) [(identity b, Refuse land)]
                    e <- goOn w hash
                    stops e 15 phrase
                    handed w `shouldReturn` map identity [a, b]
                    keeps
                        e
                        hash
                        [(a, "sent"), (b, "submission-refused"), (c, "not-sent")]
    it "stops at a refusal whose second look cannot be made" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef
                (wAnswers w)
                [
                    ( identity b
                    , Refuse (\_ _ -> writeIORef (wFailing w) [PlaceRead])
                    )
                ]
            e <- goOn w hash
            stops e 12 "nothing is known"
            handed w `shouldReturn` map identity [a, b]
            keeps e hash [(a, "sent"), (b, "submission-refused"), (c, "not-sent")]
    forM_
        [ ("an answer that never came", DropNotTaken, "may have been taken")
        , ("an answer that was lost", LoseAnswer, "may have been taken")
        ,
            ( "one accepted and not seen"
            , AcceptUnseen
            , "accepted, not seen on the chain yet"
            )
        ]
        $ \(name, answer, phrase) ->
            it ("stops at " <> name <> " and keeps what was sent") $
                withWorld $ \w -> do
                    (a, b, c) <- threeOpen w
                    hash <- saved w [a, b, c]
                    writeIORef (wAnswers w) [(identity b, answer)]
                    e <- goOn w hash
                    stops e 15 phrase
                    handed w `shouldReturn` map identity [a, b]
                    keeps
                        e
                        hash
                        [(a, "sent"), (b, "sent-unknown"), (c, "not-sent")]
                    deadOf w `shouldReturn` []
    it "stops soon after the one second given for a confirmation" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef (wAnswers w) [(identity b, Stall)]
            timeout 30_000_000 (goOn w hash) >>= \case
                Nothing -> expectationFailure "still waiting after thirty seconds"
                Just e -> do
                    ended <- getMonotonicTime
                    asked <- readIORef (wStalledAt w)
                    stops e 15 "accepted, not seen on the chain yet"
                    fmap (ended -) asked
                        `shouldSatisfy` maybe False (< 4)
                    keeps
                        e
                        hash
                        [(a, "sent"), (b, "sent-unknown"), (c, "not-sent")]
                    handed w `shouldReturn` map identity [a, b]
    it "waits past five seconds when ten are given" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef (wAnswers w) [(identity b, SlowSeen 5)]
            e <- goWith w (usual w){goingConfirm = 10} hash
            succeeds e
            keeps e hash [(a, "sent"), (b, "sent"), (c, "sent")]
    it "sends nothing when all had landed, and journals them" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            forM_ [a, b, c] $ \tx -> handedBefore w tx True
            e <- goOn w hash
            succeeds e
            quiet w
            keeps e hash [(a, "found"), (b, "found"), (c, "found")]
            landedOf w `shouldReturn` map identity [a, b, c]
    it "completes the journal when only the first run's check had failed" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            reconciled w
            landedOf w `shouldReturn` [identity a]
            forM_ [b, c] $ \tx -> handedBefore w tx True
            e <- goOn w hash
            succeeds e
            quiet w
            landedOf w `shouldReturn` map identity [a, b, c]

aMemberLandsAlone :: Spec
aMemberLandsAlone = describe "one lands by itself while the one before is waited for" $ do
    it "is found at the look before its turn and not sent" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef (wOnConfirm w) [(identity a, lands w b)]
            wanted <- allThree w hash (a, b, c)
            e <- goOn w hash
            succeeds e
            planOf w `shouldReturn` wanted
            handed w `shouldReturn` map identity [a, c]
            keeps e hash [(a, "sent"), (b, "found"), (c, "sent")]
    forM_
        [ ("with failed scripts", landsFailing, "scripts failed")
        ,
            ( "with no script result shown"
            , landsUnshown
            , "script result is not shown"
            )
        ]
        $ \(name, land, phrase) ->
            it
                ("stops the run when it landed " <> name <> ", though it is the last")
                $ withWorld
                $ \w -> do
                    (a, b) <- twoApart w (Just late) (Just late)
                    hash <- saved w [a, b]
                    writeIORef (wOnConfirm w) [(identity a, land w b)]
                    e <- goOn w hash
                    stops e 15 phrase
                    endedReason e `shouldSatisfy` T.isInfixOf (identity b)
                    handed w `shouldReturn` [identity a]
                    keeps e hash [(a, "sent"), (b, "found")]
                    landedOf w `shouldReturn` [identity a]

aMemberIsGone :: Spec
aMemberIsGone = describe
    "what was on the chain, or open, is no longer at a later look"
    $ do
        it
            "stops at the look before the next, and does not send the gone one again"
            $ withWorld
            $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                handedBefore w a True
                writeIORef (wOnShown w) (rolledBack w a)
                e <- goOn w hash
                stops e 15 "is gone"
                endedReason e `shouldSatisfy` T.isInfixOf (identity a)
                handed w `shouldReturn` [identity a]
                entered w `shouldReturn` 0
                keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
        it "stops when a found one goes while another is confirmed" $
            withWorld $ \w -> do
                (a, b) <- twoApart w (Just late) (Just late)
                hash <- saved w [a, b]
                handedBefore w b True
                writeIORef (wOnConfirm w) [(identity a, rolledBack w b)]
                e <- goOn w hash
                stops e 15 "is gone"
                endedReason e `shouldSatisfy` T.isInfixOf (identity b)
                handed w `shouldReturn` map identity [b, a]
                keeps e hash [(a, "sent"), (b, "found")]
        it "stops at the last look when a sent one's script result is gone" $
            withWorld $ \w -> do
                txs <- chain w [Just late, Just late]
                (a, b) <- case txs of
                    [a, b] -> pure (a, b)
                    _ -> fail "two transactions"
                hash <- saved w [a, b]
                writeIORef (wOnConfirm w) [(identity b, hidden w a)]
                e <- goOn w hash
                stops e 15 "script result is not shown"
                endedReason e `shouldSatisfy` T.isInfixOf (identity a)
                handed w `shouldReturn` map identity [a, b]
                keeps e hash [(a, "sent"), (b, "sent")]
        it "stops when a sent one goes while the next is confirmed" $
            withWorld $ \w -> do
                (a, b) <- twoApart w (Just late) (Just late)
                hash <- saved w [a, b]
                writeIORef (wOnConfirm w) [(identity b, rolledBack w a)]
                e <- goOn w hash
                stops e 15 "is gone"
                endedReason e `shouldSatisfy` T.isInfixOf (identity a)
                handed w `shouldReturn` map identity [a, b]
                keeps e hash [(a, "sent"), (b, "sent")]
        it
            "stops when a sent one's script result goes while the next is confirmed"
            $ withWorld
            $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                writeIORef (wOnConfirm w) [(identity b, hidden w a)]
                e <- goOn w hash
                stops e 15 "script result is not shown"
                endedReason e `shouldSatisfy` T.isInfixOf (identity a)
                handed w `shouldReturn` map identity [a, b]
                keeps e hash [(a, "sent"), (b, "sent"), (c, "not-sent")]
        it
            "stops when the next one's window closes while the one before is confirmed"
            $ withWorld
            $ \w -> do
                txs <- chain w [Just late, Just soon]
                (a, b) <- case txs of
                    [a, b] -> pure (a, b)
                    _ -> fail "two transactions"
                hash <- saved w [a, b]
                writeIORef (wOnConfirm w) [(identity a, tipAt w soon)]
                e <- goOn w hash
                stops e 15 "is over"
                endedReason e `shouldSatisfy` T.isInfixOf (identity b)
                handed w `shouldReturn` [identity a]
                keeps e hash [(a, "sent"), (b, "not-sent")]
                deadOf w `shouldReturn` []

anInputIsGone :: Spec
anInputIsGone = describe "an input of one still to send is not unspent" $ do
    it
        "stops and names both, when its peer landed and the output was spent"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            let made = TxIn (txIdTx a) (TxIx 0)
            spentElsewhere w made
            e <- goOn w hash
            stops e 15 "not unspent"
            endedReason e `shouldSatisfy` T.isInfixOf (identity b)
            endedReason e `shouldSatisfy` T.isInfixOf (renderOutRef made)
            keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
            e `blocks` [("input-gone", b)]
            signatures w `shouldReturn` 0
            handed w `shouldReturn` [identity a]
    it
        "stops at the second look when the output is spent after its peer lands"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef
                (wOnConfirm w)
                [(identity a, spentElsewhere w (TxIn (txIdTx a) (TxIx 0)))]
            e <- goOn w hash
            stops e 15 "not unspent"
            keeps e hash [(a, "sent"), (b, "not-sent"), (c, "not-sent")]
            handed w `shouldReturn` [identity a]
    forM_
        [ ("a collateral input", True)
        , ("a reference input", False)
        ]
        $ \(name, collateral) -> do
            let prepare w = do
                    first : second : third : _ <- wallet w
                    let other = fst third
                        a = paying w first 400_000 (Just late)
                        b0 = paying w second 500_000 (Just late)
                        b =
                            if collateral
                                then
                                    b0
                                        & bodyTxL . collateralInputsTxBodyL
                                            .~ Set.singleton other
                                else
                                    b0
                                        & bodyTxL . referenceInputsTxBodyL
                                            .~ Set.singleton other
                    pure (a, b, other)
            it ("stops for " <> name <> " gone at the first look") $
                withWorld $ \w -> do
                    (a, b, other) <- prepare w
                    hash <- saved w [a, b]
                    spentElsewhere w other
                    e <- goOn w hash
                    stops e 15 "not unspent"
                    keeps e hash [(a, "not-sent"), (b, "not-sent")]
                    quiet w
            it ("stops for " <> name <> " gone before its turn") $
                withWorld $ \w -> do
                    (a, b, other) <- prepare w
                    hash <- saved w [a, b]
                    writeIORef (wOnConfirm w) [(identity a, spentElsewhere w other)]
                    e <- goOn w hash
                    stops e 15 "not unspent"
                    keeps e hash [(a, "sent"), (b, "not-sent")]
                    handed w `shouldReturn` [identity a]

theScriptResult :: Spec
theScriptResult = describe "a transaction without shown successful scripts is not done" $ do
    forM_
        [
            ( "failed scripts"
            , landsFailing
            , TakeFailing
            , "scripts failed"
            , "scripts-failed"
            )
        ,
            ( "no result shown"
            , landsUnshown
            , TakeUnshown
            , "script result is not shown"
            , "scripts-not-shown"
            )
        ]
        $ \(name, land, answer, phrase, kind) -> do
            it ("stops at the first look on " <> name) $
                withWorld $ \w -> do
                    (a, b, c) <- threeOpen w
                    hash <- saved w [a, b, c]
                    land w a
                    e <- goOn w hash
                    stops e 15 phrase
                    endedReason e `shouldSatisfy` T.isInfixOf (identity a)
                    obstacles e `shouldSatisfy` elem (kind, identity a)
                    keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
                    quiet w
                    landedOf w `shouldReturn` []
            it ("stops after a send that ends with " <> name) $
                withWorld $ \w -> do
                    (a, b, c) <- threeOpen w
                    hash <- saved w [a, b, c]
                    writeIORef (wAnswers w) [(identity b, answer)]
                    e <- goOn w hash
                    stops e 15 phrase
                    handed w `shouldReturn` map identity [a, b]
                    keeps e hash [(a, "sent"), (b, "sent"), (c, "not-sent")]
                    landedOf w `shouldReturn` [identity a]

moreThanOneObstacle :: Spec
moreThanOneObstacle = describe
    "several things in the way: the first gives the status, all are listed"
    $ do
        let run w endB endC = do
                first : second : third : _ <- wallet w
                let a = paying w first 400_000 (Just late)
                    b = paying w second 500_000 (Just endB)
                    c = paying w third 600_000 (Just endC)
                hash <- saved w [a, b, c]
                pure (a, b, c, hash)
            spendsOf tx = Set.toList (tx ^. bodyTxL . inputsTxBodyL)
        it "a failed read and failed scripts" $
            withWorld $ \w -> do
                (a, b, c, hash) <- run w late late
                landsFailing w a
                writeIORef (wFailing w) [OutputRead]
                e <- goOn w hash
                stops e 12 "nothing is known"
                e `blocks` [("scripts-failed", a), ("unread", b), ("unread", c)]
                keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
                quiet w
        it "a failed read and a closed window" $
            withWorld $ \w -> do
                (a, b, c, hash) <- run w late soon
                tipAt w soon
                writeIORef (wFailing w) [OutputRead]
                e <- goOn w hash
                stops e 12 "nothing is known"
                e
                    `blocks` [ ("unread", a)
                             , ("unread", b)
                             , ("unread", c)
                             , ("window-closed", c)
                             ]
                keeps e hash [(a, "not-sent"), (b, "not-sent"), (c, "not-sent")]
                quiet w
        it "a failed read and an input gone" $
            withWorld $ \w -> do
                (a, b, c, hash) <- run w late late
                landsFailing w a
                forM_ (spendsOf b) (spentElsewhere w)
                writeIORef (wFailing w) [HistoryRead]
                e <- goOn w hash
                stops e 12 "nothing is known"
                e `blocks` [("unread", a), ("input-gone", b)]
                keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
                quiet w
        it "failed scripts and a closed window" $
            withWorld $ \w -> do
                (a, b, c, hash) <- run w late soon
                landsFailing w a
                tipAt w soon
                e <- goOn w hash
                stops e 15 "scripts failed"
                e `blocks` [("scripts-failed", a), ("window-closed", c)]
                keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
                quiet w
        it "failed scripts and an input gone" $
            withWorld $ \w -> do
                (a, b, c, hash) <- run w late late
                landsFailing w a
                forM_ (spendsOf b) (spentElsewhere w)
                e <- goOn w hash
                stops e 15 "scripts failed"
                e `blocks` [("scripts-failed", a), ("input-gone", b)]
                keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
                quiet w
        it "a closed window and an input gone, nothing landed" $
            withWorld $ \w -> do
                (a, b, c, hash) <- run w late soon
                forM_ (spendsOf b) (spentElsewhere w)
                tipAt w soon
                e <- goOn w hash
                stops e 10 "can no longer be finished"
                e `blocks` [("window-closed", c), ("input-gone", b)]
                keeps e hash [(a, "not-sent"), (b, "not-sent"), (c, "not-sent")]
                quiet w

deadAndExpired :: Spec
deadAndExpired = describe "a bundle given up, or with a window that is over" $ do
    let stillDead w hash went = do
            states <- bundleStates <$> readJournal (folderOf w)
            case lookup hash states of
                Just (BundleDead _ _ through) ->
                    sort through `shouldBe` sort (map identity went)
                other -> expectationFailure ("not dead: " <> show other)
        linesFrom heading said =
            [l | l <- said, heading `T.isPrefixOf` l]
    it
        "is complete when all of it is on the chain, whatever an old line says"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            givenUp w b "expired, rebuild"
            forM_ [a, b, c] (lands w)
            e <- goOn w hash
            succeeds e
            quiet w
            stillDead w hash [a, b, c]
    it "reports what landed and sends nothing when one has expired" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just soon)
            hash <- saved w [a, b]
            lands w a
            tipAt w soon
            e <- goOn w hash
            stops e 15 "can no longer be finished"
            keeps e hash [(a, "found"), (b, "not-sent")]
            quiet w
            deadOf w `shouldReturn` []
            said <- screen w
            linesFrom "on the chain:" said `shouldSatisfy` \found ->
                not (null found)
                    && all (T.isInfixOf (identity a)) found
                    && not (any (T.isInfixOf (identity b)) found)
            linesFrom "not on the chain:" said `shouldSatisfy` \lacking ->
                not (null lacking)
                    && all (T.isInfixOf (identity b)) lacking
                    && all (T.isInfixOf "(expired)") lacking
            linesFrom "wait until the chain has passed" said `shouldBe` []
            linesFrom "then look whether" said `shouldBe` []
            linesFrom "look whether" said `shouldSatisfy` \advice ->
                length advice == 1
                    && all (T.isInfixOf "only if it is not") advice
    it "gives the end a person waits for whole, at second 59 too" $
        withWorld $ \w -> do
            at <- msOf w late
            let end = late + fromIntegral ((59 - at `div` 1000) `mod` 60)
            (a, b) <- twoApart w (Just soon) (Just end)
            hash <- saved w [a, b]
            tipAt w soon
            e <- goOn w hash
            stops e 10 "can no longer be finished"
            shown <- wholeClockOf w end
            shown `shouldSatisfy` T.isSuffixOf ":59 UTC"
            said <- screen w
            said
                `shouldSatisfy` any
                    (T.isInfixOf ("(can still land until " <> shown <> ")"))
            linesFrom "wait until the chain has passed" said
                `shouldSatisfy` any
                    ( T.isPrefixOf
                        ("wait until the chain has passed " <> shown <> ":")
                    )
    it "says to wait while one of them can still land" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just soon) (Just late)
            hash <- saved w [a, b]
            tipAt w soon
            e <- goOn w hash
            stops e 10 "can no longer be finished"
            keeps e hash [(a, "not-sent"), (b, "not-sent")]
            quiet w
            said <- screen w
            let ordered =
                    dropWhile
                        ( not
                            . T.isPrefixOf "wait until the chain has passed"
                        )
                        said
            take 1 (drop 1 ordered)
                `shouldSatisfy` any
                    ( \advice ->
                        "then look whether the work is already done; only if \
                        \it is not"
                            `T.isPrefixOf` advice
                    )
            deadOf w `shouldReturn` []
    it "is complete when a refused one landed later" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            givenUp w b "the node refused it: no"
            forM_ [a, b, c] (lands w)
            e <- goOn w hash
            succeeds e
            quiet w
            stillDead w hash [a, b, c]
    it "shows the journal's text for a refused one that is still lacking" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            lands w a
            givenUp w b "the node refused it: no"
            e <- goOn w hash
            stops e 15 "can no longer be finished"
            keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
            said <- screenText w
            said `shouldSatisfy` T.isInfixOf "the node refused it: no"
            quiet w
            landedOf w `shouldReturn` [identity a]
            stillDead w hash [a]
    it
        "sends nothing of a bundle given up with nothing landed and every window open"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            givenUp w b "the provider was replaced"
            e <- goOn w hash
            stops e 10 "can no longer be finished"
            keeps e hash [(a, "not-sent"), (b, "not-sent"), (c, "not-sent")]
            quiet w
            said <- screenText w
            said `shouldSatisfy` T.isInfixOf "the provider was replaced"
            deadOf w `shouldReturn` [identity b]

aReadFails :: Spec
aReadFails = describe "a read that fails" $ do
    forM_ [TipRead, PlaceRead, OutputRead] $ \reading ->
        it
            ("signs nothing when the first look cannot make the " <> show reading)
            $ withWorld
            $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                writeIORef (wFailing w) [reading]
                before <- snapshot (folderOf w)
                e <- goOn w hash
                stops e 12 "nothing is known"
                keeps e hash [(a, "not-sent"), (b, "not-sent"), (c, "not-sent")]
                quiet w
                snapshot (folderOf w) `shouldReturn` before
    it "signs nothing when the first look cannot make the history read" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            forM_ [a, b] (lands w)
            writeIORef (wFailing w) [HistoryRead]
            e <- goOn w hash
            stops e 12 "nothing is known"
            keeps e hash [(a, "found"), (b, "found"), (c, "not-sent")]
            quiet w
    forM_ [TipRead, PlaceRead, OutputRead] $ \reading ->
        it
            ( "keeps what was sent when a later look cannot make the "
                <> show reading
            )
            $ withWorld
            $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                writeIORef
                    (wOnConfirm w)
                    [(identity a, writeIORef (wFailing w) [reading])]
                e <- goOn w hash
                stops e 12 $ case reading of
                    PlaceRead -> "its place could not be read again"
                    _ -> "nothing is known"
                handed w `shouldReturn` [identity a]
                keeps e hash [(a, "sent"), (b, "not-sent"), (c, "not-sent")]
    it
        "keeps what was sent when a later look cannot make the history read"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef
                (wOnConfirm w)
                [(identity b, writeIORef (wFailing w) [HistoryRead])]
            e <- goOn w hash
            stops e 12 "nothing is known"
            handed w `shouldReturn` map identity [a, b]
            keeps e hash [(a, "sent"), (b, "sent"), (c, "not-sent")]
    it
        "keeps what was sent when the journal cannot be written after a send"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef (wOnConfirm w) [(identity a, writable w False)]
            e <- goOn w hash
            stops e 15 "journal"
            handed w `shouldReturn` [identity a]
            keeps e hash [(a, "sent"), (b, "not-sent"), (c, "not-sent")]
            landedOf w `shouldReturn` []
            writable w True
            writeIORef (wOnConfirm w) []
            again <- goOn w hash
            succeeds again
            handed w `shouldReturn` map identity [a, b, c]
            keeps again hash [(a, "found"), (b, "sent"), (c, "sent")]
            landedOf w `shouldReturn` map identity [a, b, c]

theRecord :: Spec
theRecord = describe "a record that does not fit: nothing is signed or written" $ do
    let prepared w = do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            pure (a, b, c, hash)
        bodyFile w tx =
            bodiesDir (folderOf w) </> (T.unpack (identity tx) <> ".cbor.hex")
        -- the folder the command was pointed to is as it was
        refusedIn w dir going hash phrases = do
            before <- snapshot dir
            e <- goWith w going hash
            forM_ phrases (stops e 10)
            quiet w
            snapshot dir `shouldReturn` before
            pure e
        refused w hash phrases =
            void (refusedIn w (folderOf w) (usual w) hash phrases)
        -- a whole bundle can still be tried by hand
        byHand =
            [ "singular wallet submit"
            , "witnesses"
            , "unspent"
            , "expired"
            ]
        rewrite w change = do
            held <- journalBytes w
            BS.writeFile
                (journalPath (folderOf w))
                (BC.unlines (change (BC.lines held)))
        isWaiting tx line =
            BC.pack (T.unpack (identity tx)) `BS.isInfixOf` line
                && "waiting-for-signatures" `BS.isInfixOf` line
        moved w destination = do
            createDirectoryIfMissing True (bodiesDir destination)
            copyFile (journalPath (folderOf w)) (journalPath destination)
            names <- listDirectory (bodiesDir (folderOf w))
            forM_ names $ \name ->
                copyFile
                    (bodiesDir (folderOf w) </> name)
                    (bodiesDir destination </> name)
    it "a hash of no saved bundle" $
        withWorld $ \w -> do
            _ <- prepared w
            refused w (T.replicate 64 "0") ["no saved bundle"]
    it "a hash that is not whole" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            refused w (T.take 12 hash) ["whole bundle hash"]
    it "another network in the settings" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            void $
                refusedIn
                    w
                    (folderOf w)
                    (usual w){goingMagic = 1}
                    hash
                    ["no saved bundle"]
    it "a bundle of another network, moved into this network's folder" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            let elsewhere = folderUnder 1 (rigWallet (wRig w)) (wRoot w)
            moved w elsewhere
            void $
                refusedIn
                    w
                    elsewhere
                    (usual w){goingMagic = 1}
                    hash
                    ("another network" : byHand)
    it "another key, which finds no bundle" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            other <- otherWallet
            void $
                refusedIn
                    w
                    (folderOf w)
                    (usual w){goingWallet = other}
                    hash
                    ["no saved bundle"]
    it "another key, with the bundle moved into its folder" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            other <- otherWallet
            let theirs = folderUnder 42 other (wRoot w)
            moved w theirs
            void $
                refusedIn
                    w
                    theirs
                    (usual w){goingWallet = other}
                    hash
                    ("not signed by this wallet" : byHand)
    it "the same payment key with another stake part passes" $
        withWorld $ \w -> do
            (a, b, c, hash) <- prepared w
            let own = rigWallet (wRig w)
            staked <- case walletAddr own of
                Addr network payment _ ->
                    pure
                        own
                            { walletAddr =
                                Addr network payment (StakeRefBase stakeKey)
                            }
                _ -> fail "the rig's wallet has no key address"
            e <- goWith w (usual w){goingWallet = staked} hash
            succeeds e
            handed w `shouldReturn` map identity [a, b, c]
    it "a changed bundle" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            BS.appendFile (bundlePathIn (folderOf w) hash) "\n"
            e <-
                refusedIn
                    w
                    (folderOf w)
                    (usual w)
                    hash
                    ["do not have that hash"]
            endedReason e
                `shouldSatisfy` (not . T.isInfixOf "singular wallet submit")
    it "a missing waiting line" $
        withWorld $ \w -> do
            (_, b, _, hash) <- prepared w
            rewrite w (filter (not . isWaiting b))
            refused w hash ("waiting lines" : byHand)
    it "a doubled waiting line" $
        withWorld $ \w -> do
            (_, b, _, hash) <- prepared w
            rewrite w (concatMap (\l -> if isWaiting b l then [l, l] else [l]))
            refused w hash ("waiting lines" : byHand)
    it "two waiting lines in each other's place" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            rewrite w $ \case
                one : two : rest -> two : one : rest
                other -> other
            refused w hash ("waiting lines" : byHand)
    let waitingFor tx e =
            journalTxId e == identity tx
                && journalEvent e == "waiting-for-signatures"
        bodiless e = e{journalBodyHash = Nothing}
        -- the line of another bundle for the same transaction, put first
        ahead w tx other own = do
            entries <- readJournal (folderOf w)
            let foreign' =
                    [ other e{journalDetail = Just (T.replicate 64 "a")}
                    | e <- entries
                    , waitingFor tx e
                    ]
                mine e = if waitingFor tx e then own e else e
            BS.writeFile (journalPath (folderOf w)) . BC.unlines $
                map
                    (BL.toStrict . Aeson.encode)
                    (foreign' <> map mine entries)
    it
        "a broken waiting line of this run, with a good one of another ahead"
        $ withWorld
        $ \w -> do
            (a, _, _, hash) <- prepared w
            ahead w a id bodiless
            refused w hash ("cannot be used" : byHand)
    it "is not stopped by a broken line of another run ahead of its own" $
        withWorld $ \w -> do
            (a, b, c, hash) <- prepared w
            ahead w a bodiless id
            e <- goOn w hash
            succeeds e
            handed w `shouldReturn` map identity [a, b, c]
    it "a journal line cut in half" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            held <- journalBytes w
            BS.writeFile
                (journalPath (folderOf w))
                (BS.take (BS.length held - 40) held)
            count <- length . BC.lines <$> journalBytes w
            refused
                w
                hash
                ( T.pack (journalPath (folderOf w))
                    : ("line " <> T.pack (show count))
                    : byHand
                )
    it "a missing saved body" $
        withWorld $ \w -> do
            (_, b, _, hash) <- prepared w
            removeFile (bodyFile w b)
            refused w hash (identity b : byHand)
    it "a saved body that is another transaction" $
        withWorld $ \w -> do
            (a, b, _, hash) <- prepared w
            copyFile (bodyFile w a) (bodyFile w b)
            refused w hash (identity b : byHand)
    forM_
        [ ("last, after one that could be sent", [Just late, Nothing], 1)
        , ("first and already on the chain", [Nothing, Just late], 0)
        ]
        $ \(name, ends, which) ->
            it ("a transaction without an end, " <> name) $
                withWorld $ \w -> do
                    txs <- chain w ends
                    hash <- saved w txs
                    let endless = txs !! which
                    when (which == 0) (lands w endless)
                    refused
                        w
                        hash
                        ( ["has no end to its window", identity endless]
                            <> byHand
                        )
    it "every transaction of a saved creation has an end" $
        withWorld $ \w -> do
            let rig = wRig w
                path = rigDir rig </> "create.bundle"
            first : _ <- map fst <$> wallet w
            r <-
                runViaHost
                    standInHost
                    rig
                    (plain w)
                    "bob"
                    "a saved creation"
                    ( ["registry", "create"]
                        <> policyArgs
                        <> ["--seed", T.unpack (renderOutRef first)]
                        <> externalArgs rig path
                    )
            runExit r `shouldBe` ExitFailure 19
            receiptReason r `shouldBe` Nothing
            members <- membersOf path
            length members `shouldSatisfy` (>= 2)
            forM_ members $ \tx ->
                case tx ^. bodyTxL . vldtTxBodyL of
                    ValidityInterval _ (SJust _) -> pure ()
                    _ ->
                        expectationFailure
                            ("no end: " <> T.unpack (identity tx))

theWindowEnd :: Spec
theWindowEnd = describe
    "a window that is over by the clock while the tip stands still"
    $ do
        let prepared w = do
                (a, b) <- twoApart w (Just late) (Just soon)
                hash <- saved w [a, b]
                lands w a
                pure (a, b, hash)
            another w = do
                _ : _ : third : _ <- wallet w
                ran <- withAddress w 42 $ \provider ->
                    vaultRun
                        w
                        (plain w)
                        provider
                        (Just (wRoot w))
                        [paying w third 600_000 (Just late)]
                pure $ case ran of
                    Left why
                        | Just (CommandFailure _ reason _) <- fromException why ->
                            T.pack reason
                    other -> T.pack (show other)
        it
            "holds another write back until the last missing one's end, and says why"
            $ withWorld
            $ \w -> do
                (_, _, hash) <- prepared w
                tipAt w (soon - 1)
                held <- another w
                forM_
                    [ "the journal holds bundle " <> hash
                    , "waiting for signatures"
                    , "deadline"
                    ]
                    $ \part -> held `shouldSatisfy` T.isInfixOf part
                length <$> bundlesIn (folderOf w) `shouldReturn` 1
                tipAt w soon
                _ <- another w
                length <$> bundlesIn (folderOf w) `shouldReturn` 2
        it "goes on when an end has no clock time to be read, and says that" $
            withWorld $ \w -> do
                (_, b, hash) <- prepared w
                writeIORef (wFailing w) [TimeRead]
                e <- goOn w hash
                succeeds e
                handed w `shouldReturn` [identity b]
                said <- screenText w
                said `shouldSatisfy` T.isInfixOf "cannot be read"
        it "still sends it with the tip open under the end" $
            withWorld $ \w -> do
                (a, b, hash) <- prepared w
                tipAt w (soon - 2)
                e <- goOn w hash
                succeeds e
                keeps e hash [(a, "found"), (b, "sent")]
                handed w `shouldReturn` [identity b]
                taken w `shouldReturn` map identity [a, b]
        it "does not send it with the tip at the end" $
            withWorld $ \w -> do
                (a, b, hash) <- prepared w
                tipAt w soon
                e <- goOn w hash
                stops e 15 "can no longer be finished"
                keeps e hash [(a, "found"), (b, "not-sent")]
                quiet w

theRest :: Spec
theRest = do
    describe "another process holds the folder's lock" $
        it "stops before any read or signature, and goes on once released" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                before <- snapshot (folderOf w)
                lockedElsewhere (folderOf w) $ \release -> do
                    e <- goOn w hash
                    stops e 16 "another singular process"
                    readIORef (wReads w) `shouldReturn` 0
                    quiet w
                    snapshot (folderOf w) `shouldReturn` before
                    release
                    goOn w hash >>= succeeds
                handed w `shouldReturn` map identity [a, b, c]
    describe "a signer that is not the vault of the run" $
        it "is refused before any read or signature" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                answer <-
                    withAddress w 42 $ \provider ->
                        try @CommandFailure $
                            continueRun
                                "registry continue"
                                (continuing w)
                                (Just (wRoot w))
                                (vaultSettings provider (rigWallet (wRig w)))
                                    { writeSigner =
                                        SignerKeyFile (rigKey (wRig w))
                                    }
                                hash
                case answer of
                    Left (CommandFailure ClientRefusal why _) ->
                        T.pack why
                            `shouldSatisfy` T.isInfixOf "the signing vault"
                    Left (CommandFailure class_ why _) ->
                        expectationFailure (show class_ <> ": " <> why)
                    Right receipt -> expectationFailure (show receipt)
                readIORef (wReads w) `shouldReturn` 0
                quiet w
    describe "the first command repeated while the bundle waits" $
        it "stops as it does today and sends nothing" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                lands w a
                again <- withAddress w 42 $ \provider ->
                    vaultRun w (continuing w) provider (Just (wRoot w)) [a, b, c]
                case again of
                    Left why
                        | Just (CommandFailure _ reason _) <- fromException why ->
                            T.pack reason
                                `shouldSatisfy` T.isInfixOf
                                    ("the journal holds bundle " <> hash)
                    other -> expectationFailure ("not stopped: " <> show other)
                bundlesIn (folderOf w) `shouldReturn` [hash]
                entered w `shouldReturn` 0
                readIORef (wHttp w) `shouldReturn` []
                readIORef (wDirect w) `shouldReturn` 0
    describe "a continue after one that succeeded" $
        it "sends nothing and adds nothing to the journal" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                goOn w hash >>= succeeds
                held <- snapshot (folderOf w)
                again <- goOn w hash
                succeeds again
                keeps again hash [(a, "found"), (b, "found"), (c, "found")]
                handed w `shouldReturn` map identity [a, b, c]
                signatures w `shouldReturn` 3
                snapshot (folderOf w) `shouldReturn` held
    describe "a signer that fails" $ do
        it "with something of the run sent: partial, kept, and no secret said" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                writeIORef (wSignFails w) (Just 2)
                e <- goOn w hash
                stops e 15 "signing failed"
                entered w `shouldReturn` 1
                keeps e hash [(a, "sent"), (b, "not-sent"), (c, "not-sent")]
                said <- screenText w
                held <- TE.decodeUtf8 <$> journalBytes w
                let receipt =
                        TE.decodeUtf8 . BL.toStrict $
                            Aeson.encode (endedReceipt e)
                    secret = T.pack (take 32 secretHex)
                forM_ [said, held, receipt, endedReason e] $ \text ->
                    text `shouldSatisfy` (not . T.isInfixOf secret)
        it "with one found from the earlier run and none sent now: partial" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                handedBefore w a True
                writeIORef (wSignFails w) (Just 1)
                e <- goOn w hash
                stops e 15 "signing failed"
                entered w `shouldReturn` 0
                keeps e hash [(a, "found"), (b, "not-sent"), (c, "not-sent")]
        it "with nothing of the run on the chain: refused, nothing sent" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                writeIORef (wSignFails w) (Just 1)
                e <- goOn w hash
                stops e 10 "signing failed"
                entered w `shouldReturn` 0
                keeps e hash [(a, "not-sent"), (b, "not-sent"), (c, "not-sent")]
    describe "the state root" $
        it "is the usual one when none is given" $
            withWorld $ \w -> do
                let home = rigDir (wRig w) </> "xdg"
                    folder =
                        folderUnder 42 (rigWallet (wRig w)) (home </> "singular")
                withVariable "XDG_STATE_HOME" home $ do
                    (a, b, c) <- threeOpen w
                    hash <- savedUnder w Nothing folder [a, b, c]
                    e <- goWith w (usual w){goingRoot = Nothing} hash
                    succeeds e
                    handed w `shouldReturn` map identity [a, b, c]

otherWallet :: IO Wallet
otherWallet =
    either
        (fail . ("the other key: " <>))
        (pure . walletFromSignKey 42)
        (parseSignKey (B16.encode (BS.replicate 32 122)))

stakeKey :: Credential r
stakeKey =
    KeyHashObj
        (KeyHash (fromJust (hashFromStringAsHex (replicate 56 '5'))))

-- | Run the typed command, the world's provider and vault behind it.
typedRun
    :: World -> [String] -> Text -> IO (ExitCode, Aeson.Object)
typedRun w typed hash =
    withAddress w 42 $ \provider -> do
        let out = wRoot w </> "typed-receipt.json"
        args <- case parseCommand (typed <> ["--receipt", out]) of
            Right (RegistryContinue a) -> pure a
            other -> fail (show other)
        code <-
            runHosted neutralHost "singular" (continuing w) $
                RegistryContinue
                    args
                        { continueBundleHash = hash
                        , continueStateDir = Just (wRoot w)
                        , continueWrite =
                            vaultSettings
                                provider
                                (counted w (rigWallet (wRig w)))
                        }
        receipt <- Aeson.eitherDecodeFileStrict' out >>= either fail pure
        pure (code, receipt)

{- | The command line in front of the function: what it takes, what it
refuses, and that the command a person types gets to the function.
-}
theCommand :: Spec
theCommand = describe "the command a person types" $ do
    let whole = replicate 64 'a'
        typed =
            [ "registry"
            , "continue"
            , whole
            , "--koios-url"
            , "http://127.0.0.1:1"
            , "--network-magic"
            , "42"
            , "--signing-key-vault"
            , "a.vault"
            ]
    it "takes the hash, the vault, a state root, a limit and a receipt" $
        case parseCommand
            ( typed
                <> [ "--state-dir"
                   , "root"
                   , "--confirm-timeout"
                   , "7"
                   , "--receipt"
                   , "out.json"
                   ]
            ) of
            Right (RegistryContinue a) -> do
                continueBundleHash a `shouldBe` T.pack whole
                continueStateDir a `shouldBe` Just "root"
                continueReceipt a `shouldBe` Just "out.json"
                writeConfirmTimeout (continueWrite a) `shouldBe` Just 7
            other -> expectationFailure (show other)
    forM_ ["--signing-key-vault", "--koios-url", "--network-magic"] $
        \flag ->
            it ("offers only the vault when " <> flag <> " is missing") $ do
                let without = \case
                        given : value : rest
                            | given == flag -> rest
                            | otherwise -> given : without (value : rest)
                        rest -> rest
                case parseCommand (take 3 typed <> without (drop 3 typed)) of
                    Left (UnsafeSettings why) -> do
                        why `shouldSatisfy` isInfixOf "--signing-key-vault"
                        forM_
                            [ "--signing-key "
                            , "--bundle"
                            , "--wallet-address"
                            ]
                            $ \other ->
                                why
                                    `shouldSatisfy` (not . isInfixOf other)
                    other -> expectationFailure (show other)
    it "asks for the hash when none is given" $
        parseCommand (take 2 typed <> drop 3 typed)
            `shouldBe` Left (MissingFlag "BUNDLE_HASH")
    it "refuses the settings of a command that builds or waits elsewhere"
        $ forM_
            [ "--blueprint"
            , "--seed"
            , "--bundle"
            , "--wallet-address"
            , "--signing-key"
            ]
        $ \flag ->
            parseCommand (typed <> [flag, "x"])
                `shouldBe` Left
                    ( BadValue
                        flag
                        "is not accepted by registry continue"
                    )
    it "sends the saved run and writes its receipt" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            (code, receipt) <- typedRun w typed hash
            code `shouldBe` ExitSuccess
            textOf "command" receipt `shouldBe` "registry continue"
            textOf "outcome" receipt `shouldBe` "success"
            handed w `shouldReturn` map identity [a, b, c]
    it "writes the receipt of a stop, with what was sent" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef (wAnswers w) [(identity b, LoseAnswer)]
            (code, receipt) <- typedRun w typed hash
            code `shouldBe` ExitFailure 15
            textOf "command" receipt `shouldBe` "registry continue"
            KeyMap.member "submissions" receipt `shouldBe` True
            handed w `shouldReturn` map identity [a, b]

-- ---------------------------------------------------------
-- The whole rest of the list, at every look before a send
-- ---------------------------------------------------------

-- | Two payments of different outputs, saved, both open.
twoSaved :: World -> IO (ConwayTx, ConwayTx, Text)
twoSaved w = do
    (a, b) <- twoApart w (Just late) (Just late)
    hash <- saved w [a, b]
    pure (a, b, hash)

theWholeRest :: Spec
theWholeRest = describe "the rest of the list, before each send" $ do
    it "stops before the first when a later one's time has ended" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just soon)
            hash <- saved w [a, b]
            writeIORef (wOnShown w) (tipAt w soon)
            e <- goOn w hash
            stops e 15 "is over"
            endedReason e `shouldSatisfy` T.isInfixOf (identity b)
            quiet w
            keeps e hash [(a, "not-sent"), (b, "not-sent")]
            blocks e [("window-closed", b)]
    it "stops before the first when a later one's input is spent" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef (wOnShown w) (mapM_ (spentElsewhere w) (needed b))
            e <- goOn w hash
            stops e 15 "is not unspent"
            endedReason e `shouldSatisfy` T.isInfixOf (identity b)
            quiet w
            keeps e hash [(a, "not-sent"), (b, "not-sent")]
            blocks e [("input-gone", b)]
    forM_
        [
            ( "failed scripts"
            , landsFailing
            , "scripts failed"
            , "scripts-failed"
            )
        ,
            ( "no script result shown"
            , landsUnshown
            , "script result is not shown"
            , "scripts-not-shown"
            )
        ]
        $ \(name, land, phrase, kind) ->
            it
                ( "stops before the first when a later one is on the chain with "
                    <> name
                )
                $ withWorld
                $ \w -> do
                    (a, b, hash) <- twoSaved w
                    writeIORef (wOnShown w) (land w b)
                    e <- goOn w hash
                    stops e 15 phrase
                    quiet w
                    keeps e hash [(a, "not-sent"), (b, "found")]
                    blocks e [(kind, b)]
    it
        "is the control: a later one that landed successfully stops nothing"
        $ withWorld
        $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef (wOnShown w) (lands w b)
            e <- goOn w hash
            succeeds e
            handed w `shouldReturn` [identity a]
            keeps e hash [(a, "sent"), (b, "found")]

-- ---------------------------------------------------------
-- A window that has not begun
-- ---------------------------------------------------------

-- | The same payment, not to be taken before this slot.
starting :: Word64 -> ConwayTx -> ConwayTx
starting slot =
    bodyTxL . vldtTxBodyL %~ \(ValidityInterval _ end) ->
        ValidityInterval (SJust (SlotNo slot)) end

notBegunYet :: Spec
notBegunYet = describe "one whose time has not begun" $ do
    it
        "is the control: the chain of these rows refuses it, as a ledger does"
        $ withWorld
        $ \w -> do
            (a, _) <- twoApart w (Just late) (Just late)
            let early = signTx (rigWallet (wRig w)) (starting soon a)
            refusal <- handOver w early
            refusal
                `shouldBe` SubmitRefused "an input or the window is gone"
            tipAt w soon
            taken' <- handOver w early
            taken' `shouldBe` SubmitAccepted (txIdTx (signedTx early))
    it "stops at the first look, and goes on once its time has begun" $
        withWorld $ \w -> do
            (first, b) <- twoApart w (Just late) (Just late)
            let a = starting soon first
            hash <- saved w [a, b]
            e <- goOn w hash
            stops e 15 "cannot be sent yet: its time begins at"
            stops e 15 "run the same command again later"
            endedReason e `shouldSatisfy` T.isInfixOf (identity a)
            quiet w
            keeps e hash [(a, "not-sent"), (b, "not-sent")]
            blocks e [("window-not-begun", a)]
            screen w `shouldReturn` []
            tipAt w soon
            again <- goOn w hash
            succeeds again
            handed w `shouldReturn` map identity [a, b]
    it "prints no list of sends when the first look already stops" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            mapM_ (spentElsewhere w) (needed b)
            e <- goOn w hash
            stops e 15 "is not unspent"
            quiet w
            keeps e hash [(a, "not-sent"), (b, "not-sent")]
            screen w `shouldReturn` []
    it
        "stops at a later one's turn when the chain rolls back before its time"
        $ withWorld
        $ \w -> do
            (a, second) <- twoApart w (Just late) (Just late)
            let b = starting (soon - 100) second
            hash <- saved w [a, b]
            tipAt w soon
            writeIORef (wOnShown w) (tipAt w 1)
            e <- goOn w hash
            stops e 15 "cannot be sent yet"
            endedReason e `shouldSatisfy` T.isInfixOf (identity b)
            handed w `shouldReturn` [identity a]
            keeps e hash [(a, "sent"), (b, "not-sent")]
            blocks e [("window-not-begun", b)]
    it "does not list a later window that will open by itself" $
        withWorld $ \w -> do
            (a, second) <- twoApart w (Just late) (Just late)
            hash <- saved w [a, starting soon second]
            mapM_ (spentElsewhere w) (needed a)
            e <- goOn w hash
            stops e 15 "is not unspent"
            blocks e [("input-gone", a)]
    it "signs nothing when a later time ends before an earlier one begins" $
        withWorld $ \w -> do
            first : _ <- wallet w
            let a = paying w first 400_000 (Just late)
                funds = following a first
                b = starting 1000 (paying w funds 500_000 (Just late))
                c = paying w (following b funds) 600_000 (Just 600)
            hash <- saved w [a, b, c]
            tipAt w 498
            e <- goOn w hash
            stops
                e
                15
                ( "probe "
                    <> identity c
                    <> ": its time ends before that of probe "
                    <> identity b
                    <> " begins; the run cannot go on"
                )
            quiet w
            keeps e hash [(a, "not-sent"), (b, "not-sent"), (c, "not-sent")]
            blocks e [("windows-cannot-follow", c)]
    it "signs nothing when a time ends before it begins" $
        withWorld $ \w -> do
            (a, second) <- twoApart w (Just late) (Just soon)
            let b = starting (soon + 100) second
            hash <- saved w [a, b]
            tipAt w (soon - 2)
            e <- goOn w hash
            stops e 15 "its time ends before it begins; the run cannot go on"
            quiet w
            blocks e [("windows-cannot-follow", b)]
    it "sends the one before a window that opens later, then finishes" $
        withWorld $ \w -> do
            (a, second) <- twoApart w (Just soon) (Just late)
            let b = starting soon second
            hash <- saved w [a, b]
            tipAt w (soon - 2)
            e <- goOn w hash
            stops e 15 "cannot be sent yet: its time begins at"
            stops e 15 "run the same command again later"
            endedReason e `shouldSatisfy` T.isInfixOf (identity b)
            handed w `shouldReturn` [identity a]
            keeps e hash [(a, "sent"), (b, "not-sent")]
            blocks e [("window-not-begun", b)]
            tipAt w soon
            again <- goOn w hash
            succeeds again
            handed w `shouldReturn` map identity [a, b]
            keeps again hash [(a, "found"), (b, "sent")]

-- ---------------------------------------------------------
-- What a look found is kept
-- ---------------------------------------------------------

writable :: World -> Bool -> IO ()
writable w yes = do
    let journal = journalPath (folderOf w)
    held <- getPermissions journal
    setPermissions journal (setOwnerWritable yes held)

keptWhatWasSeen :: Spec
keptWhatWasSeen = describe "what a look found, when the run stops after it" $ do
    it "is said when the first signature fails" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef (wOnShown w) (lands w b)
            writeIORef (wSignFails w) (Just 1)
            e <- goOn w hash
            stops e 15 "signing failed"
            keeps e hash [(a, "not-sent"), (b, "found")]
            landedOf w `shouldReturn` [identity b]
    forM_ [("at the first look", True), ("before a send", False)] $
        \(name, atFirst) ->
            it
                ("is said when its journal line cannot be written " <> name)
                $ withWorld
                $ \w -> do
                    (a, b, hash) <- twoSaved w
                    let meet = lands w b >> writable w False
                    if atFirst
                        then meet
                        else writeIORef (wOnShown w) meet
                    e <- goOn w hash
                    writable w True
                    stops e 15 "journal"
                    quiet w
                    keeps e hash [(a, "not-sent"), (b, "found")]
    it "is journalled and said after a refusal, whose status stays" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef
                (wAnswers w)
                [(identity a, Refuse (\w' _ -> lands w' b))]
            e <- goOn w hash
            stops e 11 "the ledger refused"
            keeps e hash [(a, "submission-refused"), (b, "found")]
            landedOf w `shouldReturn` [identity b]
    it "is said with the refusal when the journal cannot be written" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef
                (wAnswers w)
                [
                    ( identity a
                    , Refuse (\w' _ -> lands w' b >> writable w' False)
                    )
                ]
            e <- goOn w hash
            writable w True
            stops e 11 "the ledger refused"
            forM_
                [ identity a
                , "the ledger said no"
                , "the journal could not be written"
                ]
                $ \said ->
                    endedReason e `shouldSatisfy` T.isInfixOf said
            keeps e hash [(a, "submission-refused"), (b, "found")]
            map (textOf "ledgerAnswer") (take 1 (objects "submissions" e))
                `shouldBe` ["the ledger said no"]
    it "says an earlier copy of the refused one found, journal or not" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef
                (wAnswers w)
                [
                    ( identity a
                    , Refuse (\w' tx -> lands w' tx >> writable w' False)
                    )
                ]
            e <- goOn w hash
            writable w True
            stops e 15 "the journal could not be written"
            keeps e hash [(a, "found"), (b, "not-sent")]

-- ---------------------------------------------------------
-- A read that fails once, after the send
-- ---------------------------------------------------------

aReadThatFailsOnce :: Spec
aReadThatFailsOnce = describe "a read that fails once after the send" $ do
    let unreadAfter w hook = do
            (a, b, hash) <- twoSaved w
            writeIORef (wOnConfirm w) [(identity a, hook a)]
            e <- goOn w hash
            handed w `shouldReturn` [identity a]
            pure (a, b, hash, e)
        once w reading = writeIORef (wFailOnce w) [reading]
        firstOutput tx = TxIn (txIdTx tx) (TxIx 0)
        unreadPlace = "accepted, and its place on the chain could not be read"
        unreadResult =
            "accepted and on the chain, but its script result could not be \
            \read"
        noMayLand e =
            endedReason e `shouldSatisfy` (not . T.isInfixOf "may land")
    it "in the confirmation is not taken for a timeout" $
        withWorld $ \w -> do
            (a, b, hash, e) <-
                unreadAfter w . const . throwIO $
                    ConfirmationReadFailure
                        (BackendReadFailure "the provider is down")
            stops e 12 unreadPlace
            stops e 12 "It may land"
            keeps e hash [(a, "sent-unknown"), (b, "not-sent")]
    it "in the look after the confirmation says the wait had seen it" $
        withWorld $ \w -> do
            (a, b, hash, e) <-
                unreadAfter w (const (once w PlaceRead))
            stops
                e
                12
                "accepted and seen on the chain, and its place could not be \
                \read again"
            noMayLand e
            keeps e hash [(a, "sent"), (b, "not-sent")]
    it "that ends with the window closed stays partial and says so" $
        withWorld $ \w -> do
            (a, b, hash, e) <-
                unreadAfter w $ \a ->
                    throwIO
                        ( WaitFailure
                            UndecidedConfirmationWait
                            (txIdTx a)
                            1
                            1
                            Nothing
                        )
            stops
                e
                15
                "accepted, and its window closed: it is not known whether it \
                \landed"
            keeps e hash [(a, "sent-unknown"), (b, "not-sent")]
    it "of an input, the transaction gone again, says that much" $
        withWorld $ \w -> do
            (a, b, hash, e) <-
                unreadAfter w $ \a -> do
                    rolledBack w a
                    once w OutputRead
            stops e 12 "not on the chain at the last look, and not every read was"
            noMayLand e
            keeps e hash [(a, "sent"), (b, "not-sent")]
    it "of the history is not 'no script result'" $
        withWorld $ \w -> do
            (a, b, hash, e) <-
                unreadAfter w $ \a -> do
                    spentElsewhere w (firstOutput a)
                    once w HistoryRead
            stops e 12 unreadResult
            noMayLand e
            keeps e hash [(a, "sent"), (b, "not-sent")]
            blocks e [("unread", a)]
    it "of the first output, the history not holding it, is not either" $
        withWorld $ \w -> do
            (a, b, hash, e) <-
                unreadAfter w $ \a -> do
                    hidden w a
                    once w OutputRead
            stops e 12 unreadResult
            noMayLand e
            keeps e hash [(a, "sent"), (b, "not-sent")]
            blocks e [("unread", a)]
    it
        "is the control: the history shows what the unread output would have"
        $ withWorld
        $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef
                (wOnConfirm w)
                [(identity a, once w OutputRead)]
            e <- goOn w hash
            succeeds e
            keeps e hash [(a, "sent"), (b, "sent")]

-- ---------------------------------------------------------
-- Every obstacle, and the way on
-- ---------------------------------------------------------

everyObstacle :: Spec
everyObstacle = describe "every obstacle, and the way on" $ do
    it "lists a gone input when another input cannot be read" $
        withWorld $ \w -> do
            funds <- wallet w
            (one, two) <- case funds of
                one : two : _ -> pure (one, two)
                _ -> fail "two outputs"
            let a =
                    paying w one 400_000 (Just late)
                        & bodyTxL . collateralInputsTxBodyL
                            .~ Set.singleton (fst two)
            hash <- saved w [a]
            spentElsewhere w (fst one)
            writeIORef (wDownRefs w) [fst two]
            e <- goOn w hash
            stops e 12 "nothing is known"
            quiet w
            blocks e [("input-gone", a), ("unread", a)]
    it "lists a dead bundle when its dead member has landed since" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            givenUp w a "the node refused it: no"
            lands w a
            e <- goOn w hash
            stops e 15 "can no longer be finished"
            quiet w
            keeps e hash [(a, "found"), (b, "not-sent")]
            blocks e [("dead", a)]
    it "says to look for another run's work before a new one is paid for" $
        withWorld $ \w -> do
            (a, _, hash) <- twoSaved w
            givenUp w a "the node refused it: no"
            _ <- goOn w hash
            said <- screenText w
            said
                `shouldSatisfy` T.isInfixOf
                    "look whether the work is already done; only if it is not, \
                    \run the original command, \"probe\", again"

-- ---------------------------------------------------------
-- A provider of another network
-- ---------------------------------------------------------

anotherNetwork :: Spec
anotherNetwork = describe "a hand-over answered for another network" $ do
    it "is the control: nothing of the run is out, so refused" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef (wAnswers w) [(identity a, OtherNetwork)]
            e <- goOn w hash
            stops e 10 "another network"
            keeps e hash [(a, "not-sent"), (b, "not-sent")]
    it "is partial once one was handed over" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            writeIORef (wAnswers w) [(identity b, OtherNetwork)]
            e <- goOn w hash
            stops e 15 "another network"
            keeps e hash [(a, "sent"), (b, "not-sent")]
    it "is partial once one is on the chain" $
        withWorld $ \w -> do
            (a, b, hash) <- twoSaved w
            handedBefore w b True
            writeIORef (wAnswers w) [(identity a, OtherNetwork)]
            e <- goOn w hash
            stops e 15 "another network"
            keeps e hash [(a, "not-sent"), (b, "found")]

-- ---------------------------------------------------------
-- What the command says of itself
-- ---------------------------------------------------------

theWords :: Spec
theWords = describe "what the command says of itself" $ do
    let page =
            unwords . words $
                singularHelp
                    singularVersion
                    []
                    ["registry", "continue"]
        says phrase = page `shouldSatisfy` isInfixOf phrase
        silent phrase = page `shouldSatisfy` (not . isInfixOf phrase)
    it "says when the list is printed" $ do
        says "on a terminal and without a trace option"
        says "when it can be read, the time the first of them expires"
    it "asks for a vault with the key of the run" $
        says "a vault with the payment key of that run, on the same network"
    it "says what the time limit does" $ do
        silent "never resubmits"
        says "looks for it first and may hand over the same transaction again"
    it "says where the receipt goes, at a terminal and redirected" $ do
        silent "Prints one JSON receipt on standard output"
        says "a short summary and the path of the receipt"
        says "with standard output redirected it prints the receipt as JSON"
        says "--receipt FILE writes it to that file"
    it "says only the one whose turn it is waits for its start" $ do
        says
            "Only the transaction whose turn it is waits for its time to begin"
        silent "or has not begun, something"
    it "says the order to follow after a run that cannot go on" $
        says
            "wait until the chain has passed the last window of what is \
            \missing, then look whether the work is already done, and only if \
            \it is not run the original command again, for a creation only \
            \with --seed and the first creation's seed, or a second registry \
            \can be made: continue builds nothing"
    it "speaks of the time of one still missing" $
        says "When the time of one still missing is over, it only reports"
    it "says a journal that cannot be written ends partial" $
        says "everything on the chain and a journal that could not be written"
    it "names the vault as the signer, not one of several routes" $
        silent "recommended"
    it "names the exits it has and no other" $ do
        mapM_ says ["10 ", "11 ", "12 ", "15 ", "16 "]
        mapM_
            silent
            [ "13 timeout"
            , "14 stale"
            , "17 proof"
            , "18 proof"
            , "19 waiting"
            ]

-- ---------------------------------------------------------
-- What the first run says when it stops
-- ---------------------------------------------------------

-- | The command the stopped run names, as the person reads it.
goingOnLine :: Text -> FilePath -> Text -> Text
goingOnLine url root hash =
    "  singular registry continue "
        <> hash
        <> " --signing-key-vault <vault> --koios-url '"
        <> url
        <> "' --network-magic 42 --state-dir '"
        <> T.pack root
        <> "'"

{- | A first run of these transactions at a plain terminal: what it left
saved, if anything, and the address it spoke to. What it asked of the
provider is its own.
-}
firstRun
    :: World
    -> (ProviderSettings -> IO a)
    -> IO (Text, a)
firstRun w run =
    withAddress w 42 $ \provider -> do
        done <- run provider
        writeIORef (wHttp w) []
        pure (T.pack (shownAddress (providerUrl provider)), done)

stoppedAtSending :: World -> [ConwayTx] -> IO (Text, Text)
stoppedAtSending w txs = do
    (url, ran) <- firstRun w $ \provider ->
        vaultRun w (continuing w) provider (Just (wRoot w)) txs
    case ran of
        Left _ -> pure ()
        Right done -> fail ("the first run did not stop: " <> show done)
    bundlesIn (folderOf w) >>= \case
        [hash] -> pure (url, hash)
        other -> fail ("saved bundles: " <> show other)

-- | Whether a line names the command that goes on with a saved run.
namesGoingOn :: Text -> Bool
namesGoingOn = T.isInfixOf " registry continue "

-- | The words of a printed line, as a shell takes them.
shellWords :: String -> [String]
shellWords = go . dropWhile (== ' ')
  where
    go "" = []
    go ('\'' : rest) =
        let (word, after) = break (== '\'') rest
        in  word : shellWords (drop 1 after)
    go text =
        let (word, after) = break (== ' ') text
        in  word : shellWords after

theFirstStop :: Spec
theFirstStop = describe "the first run's stop" $ do
    it "names continue with the whole hash, after what it already says" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just late)
            (url, hash) <- stoppedAtSending w [a, b]
            said <- screen w
            let named = goingOnLine url (wRoot w) hash
            T.length hash `shouldBe` 64
            said `shouldSatisfy` elem named
            takeWhile (/= named) said
                `shouldSatisfy` elem "Not sent by this run:"
            take 2 (reverse (takeWhile (/= named) said))
                `shouldBe` [ "Put your own value where there are < >:"
                           , "To check what the chain still lacks of this saved \
                             \run and send it if it can still go through, use \
                             \the vault that signed it (add --vault-identity if \
                             \you chose one)."
                           ]
    it "prints a line that, typed as it stands, finishes the run" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just late)
            (url, hash) <- stoppedAtSending w [a, b]
            said <- screen w
            typed <- case filter namesGoingOn said of
                [line] -> pure (shellWords (T.unpack line))
                other -> fail ("lines naming continue: " <> show other)
            take 1 typed `shouldBe` ["singular"]
            args <- case parseCommand (drop 1 typed) of
                Right (RegistryContinue parsed) -> pure parsed
                other -> fail ("the printed line reads as " <> show other)
            continueBundleHash args `shouldBe` hash
            continueStateDir args `shouldBe` Just (wRoot w)
            let provider = writeProvider (continueWrite args)
            T.pack (shownAddress (providerUrl provider)) `shouldBe` url
            providerMagic provider `shouldBe` 42
            e <-
                goWith
                    w
                    (usual w){goingRoot = continueStateDir args}
                    (continueBundleHash args)
            endedStatus e `shouldBe` 0
            handed w `shouldReturn` map identity [a, b]
    it "names it when a signature fails, with nothing sent" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just late)
            writeIORef (wSignFails w) (Just 1)
            (url, ran) <- firstRun w $ \provider ->
                vaultRunAs
                    (counted w (rigWallet (wRig w)))
                    w
                    (continuing w)
                    provider
                    (Just (wRoot w))
                    [a, b]
            either (const (pure ())) (fail . show) ran
            hash <-
                bundlesIn (folderOf w) >>= \case
                    [hash] -> pure hash
                    other -> fail ("saved bundles: " <> show other)
            said <- screen w
            said `shouldSatisfy` elem (goingOnLine url (wRoot w) hash)
    it "names nothing after a refusal, which ends the saved run" $
        withWorld $ \w -> do
            (funding, a, b) <- funded w
            ran <- withRefusing w funding $ \provider ->
                vaultRun w (continuing w) provider (Just (wRoot w)) [a, b]
            either (const (pure ())) (fail . show) ran
            said <- screen w
            said
                `shouldSatisfy` any (T.isPrefixOf "Refused by the ledger: ")
            said `shouldSatisfy` (not . any namesGoingOn)
            events (folderOf w)
                >>= (`shouldSatisfy` any ((== "dead") . snd))
    it "names nothing for a run that is signed elsewhere" $
        withWorld $ \w -> do
            (a, _) <- twoApart w (Just late) (Just late)
            let address =
                    T.pack (bech32Address (walletAddr (rigWallet (wRig w))))
                bundle = wRoot w </> "elsewhere.bundle"
            (_, ran) <- firstRun w $ \provider ->
                try @SomeException
                    $ stateWrite
                        (continuing w)
                        (Just (wRoot w))
                        (fixedPolicy, AssetName mempty)
                        "probe"
                        (vaultSettings provider (rigWallet (wRig w)))
                            { writeSigner = SignerExternal address bundle
                            }
                    $ \wc _ -> do
                        let absent =
                                HoldsToken fixedPolicy (AssetName "absent")
                        void . sendStep wc "probe" ["wallet"] (const absent) $
                            \_ -> pure (a, ())
                        pure
                            ( Aeson.object
                                ["command" Aeson..= ("probe" :: Text)]
                            )
            either (fail . show) (const (pure ())) ran
            doesFileExist bundle `shouldReturn` True
            said <- screen w
            said `shouldSatisfy` (not . null)
            said `shouldSatisfy` (not . any namesGoingOn)
    it "names nothing when nothing was saved" $
        withWorld $ \w -> do
            (_, ran) <- firstRun w $ \provider ->
                vaultRun w (continuing w) provider (Just (wRoot w)) []
            either (const (pure ())) (fail . show) ran
            bundlesIn (folderOf w) `shouldReturn` []
            said <- screen w
            said `shouldSatisfy` (not . any namesGoingOn)
    it "does not print an address it had to cut as one that works" $ do
        let lineFor address =
                filter
                    namesGoingOn
                    ( goingOnLines
                        "singular registry"
                        "hash"
                        ( ProviderSettings
                            (fromJust (providerAddress address))
                            1
                            Nothing
                            Nothing
                        )
                        "/state"
                    )
        forM_
            [ "https://carol:secret@example.org/api/v1"
            , "https://example.org/api/v1?key=secret"
            , "https://example.org/api/v1#secret"
            ]
            $ \address -> case lineFor address of
                [line] -> do
                    line
                        `shouldSatisfy` T.isInfixOf " --koios-url <address> "
                    line `shouldSatisfy` (not . T.isInfixOf "secret")
                    line `shouldSatisfy` (not . T.isInfixOf "example.org")
                other -> expectationFailure (show other)
        lineFor "https://example.org/api/v1"
            `shouldSatisfy` all
                (T.isInfixOf "--koios-url 'https://example.org/api/v1'")
    it "keeps the run's own failure when the line cannot be said" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just late)
            let gone =
                    (continuing w)
                        { envSigningNotice = \make -> do
                            said <- make
                            when (any namesGoingOn said) $
                                throwIO (userError "the screen is gone")
                        }
            (_, ran) <- firstRun w $ \provider ->
                vaultRun w gone provider (Just (wRoot w)) [a, b]
            case ran of
                Left failure ->
                    show failure
                        `shouldSatisfy` (not . isInfixOf "the screen is gone")
                Right done -> expectationFailure (show done)
    it "is named under singular's own words by its packaged environment" $
        envProgram (serviceEnv nullTracer) `shouldBe` "singular registry"

{- | Two payments spending two outputs of a transaction the chain holds, so
that a provider can show what made their inputs.
-}
funded :: World -> IO (ConwayTx, ConwayTx, ConwayTx)
funded w = do
    first@(_, held) : _ <- wallet w
    let spent = paying w first 200_000 (Just late)
        funding =
            gifting (walletAddr (rigWallet (wRig w))) 5_000_000 spent
        output ix out = (TxIn (txIdTx funding) (TxIx ix), out ^. coinTxOutL)
    (one, two) <-
        case toList (funding ^. bodyTxL . outputsTxBodyL) of
            [x, y] -> pure (output 0 x, output 1 y)
            _ -> fail ("two outputs of " <> show held)
    lands w funding
    pure
        ( funding
        , paying w one 400_000 (Just late)
        , paying w two 500_000 (Just late)
        )

cborOf :: ConwayTx -> Text
cborOf =
    TE.decodeUtf8
        . B16.encode
        . BL.toStrict
        . serialize (eraProtVerHigh @ConwayEra)

{- | A provider at which every output asked for is unspent, no transaction
is found and whatever is submitted is refused by the ledger.
-}
withRefusing
    :: World -> ConwayTx -> (ProviderSettings -> IO a) -> IO a
withRefusing w funding use =
    testWithApplication (pure endpoint) $ \port ->
        use
            ( ProviderSettings
                ( fromJust
                    (providerAddress ("http://127.0.0.1:" <> show port))
                )
                42
                Nothing
                Nothing
            )
  where
    endpoint request answer = do
        atomicModifyIORef' (wHttp w) $ \seen ->
            (seen <> [rawPathInfo request], ())
        sent <- strictRequestBody request
        let asked name =
                [ text
                | Just (Aeson.Object o) <- [Aeson.decode sent]
                , Just (Aeson.Array values) <- [KeyMap.lookup name o]
                , Aeson.String text <- toList values
                ]
            json code value =
                answer $
                    responseLBS
                        code
                        [("content-type", "application/json")]
                        (Aeson.encode (value :: Aeson.Value))
            rows = json status200 . Aeson.toJSON
        case rawPathInfo request of
            "/genesis" ->
                rows [Aeson.object ["networkmagic" Aeson..= (42 :: Int)]]
            "/tip" ->
                rows
                    [ Aeson.object
                        [ "hash" Aeson..= T.replicate 64 "1"
                        , "abs_slot" Aeson..= (1000 :: Int)
                        , "block_height" Aeson..= (10 :: Int)
                        , "block_time" Aeson..= (1796431400 :: Int)
                        ]
                    ]
            "/tx_status" ->
                rows
                    [ Aeson.object
                        [ "tx_hash" Aeson..= txid
                        , "num_confirmations" Aeson..= Aeson.Null
                        ]
                    | txid <- asked "_tx_hashes"
                    ]
            "/utxo_info" ->
                rows
                    [ Aeson.object
                        [ "tx_hash" Aeson..= txid
                        , "tx_index"
                            Aeson..= (read (T.unpack (T.drop 1 index)) :: Int)
                        , "is_spent" Aeson..= False
                        ]
                    | ref <- asked "_utxo_refs"
                    , let (txid, index) = T.breakOn "#" ref
                    ]
            "/tx_cbor" ->
                rows
                    [ Aeson.object
                        [ "tx_hash" Aeson..= txid
                        , "block_hash" Aeson..= T.replicate 64 "2"
                        , "absolute_slot" Aeson..= (900 :: Int)
                        , "cbor" Aeson..= cborOf funding
                        ]
                    | txid <- asked "_tx_hashes"
                    , txid == identity funding
                    ]
            "/submittx" ->
                answer $
                    responseLBS
                        status400
                        [("content-type", "application/json")]
                        "{\"contents\":{\"contents\":{\"contents\":{\"era\":\"ShelleyBasedEraConway\",\"error\":[\"ConwayMempoolFailure \\\"fee too small\\\"\"],\"kind\":\"ShelleyTxValidationError\"},\"tag\":\"TxValidationErrorInCardanoMode\"},\"tag\":\"TxCmdTxSubmitValidationError\"},\"tag\":\"TxSubmitFail\"}"
            _ -> answer (responseLBS status500 [] "")

-- ---------------------------------------------------------
-- A creation that can no longer be finished
-- ---------------------------------------------------------

{- | A payment from this output that also creates a registry from each of
these seeds: it spends them and mints the state token of each under its own
policy, by the genesis redeemer that names it.
-}
creating :: World -> Funds -> [TxIn] -> Word64 -> ConwayTx
creating w funds seeds end =
    base
        & bodyTxL . inputsTxBodyL %~ (<> Set.fromList seeds)
        & bodyTxL . mintTxBodyL
            .~ MultiAsset
                ( Map.fromList
                    [ (policy, Map.singleton (stateTokenName seed application) 1)
                    | (policy, seed) <- zip policies seeds
                    ]
                )
        & witsTxL . rdmrsTxWitsL
            .~ Redeemers
                ( Map.fromList
                    [ ( ConwayMinting (AsIx position)
                      , (Data (genesisRedeemer seed application), ExUnits 0 0)
                      )
                    | (position, seed) <- zip [0 ..] seeds
                    ]
                )
  where
    base = paying w funds 500_000 (Just end)
    application = BS.replicate 28 4
    -- in the order the ledger numbers them
    policies =
        [ PolicyID
            (ScriptHash (fromJust (hashFromBytes (BS.replicate 28 byte))))
        | byte <- [1 ..]
        ]

-- | Two outputs of the wallet, the one the ledger orders first first.
twoOutputs :: World -> IO (Funds, Funds)
twoOutputs w =
    wallet w >>= \case
        first : second : _
            | fst first < fst second -> pure (first, second)
            | otherwise -> pure (second, first)
        _ -> fail "two outputs"

{- | A publication of the run that pays the wallet at its second output, and
that output.
-}
publishing :: World -> Funds -> Word64 -> (ConwayTx, Funds)
publishing w funds end = (made, (TxIn (txIdTx made) (TxIx 1), Coin gift))
  where
    gift = 1_000_000
    made =
        gifting
            (walletAddr (rigWallet (wRig w)))
            gift
            (paying w funds 400_000 (Just end))

{- | Go on with a run past the end of what is missing, as this program's
@continue@, and give the last line said. No line before it says anything of a
seed, of the original command or of a registry.
-}
advised :: Text -> World -> Text -> IO Text
advised program w hash = do
    tipAt w soon
    e <- goAs program w (usual w) hash
    endedReason e `shouldSatisfy` T.isInfixOf "can no longer be finished"
    quiet w
    said <- screen w
    case reverse said of
        line : before -> do
            forM_ before $ \earlier ->
                forM_ ["--seed", "original command", "registry", "again"] $
                    \word -> earlier `shouldSatisfy` not . T.isInfixOf word
            pure line
        [] -> fail "nothing was said"

itBuilds :: Text
itBuilds = " It builds anew and says its own cost before it sends."

-- | How the advice for a creation begins, up to the command to run.
creationOpening :: Text -> Text
creationOpening opening =
    opening
        <> " whether the registry was made; only if it was not, run the \
           \original command, \"probe\", again, only with --seed"

withSeedOf :: Text -> TxIn -> Text
withSeedOf opening seed =
    creationOpening opening
        <> " "
        <> renderOutRef seed
        <> ": without it a second registry can be made."
        <> itBuilds
        <> " If the seed is refused, do not take another for that alone: look \
           \again later."

-- | The advice for a seed made by a transaction the chain does not show.
unshownSeed :: Text -> ConwayTx -> TxIn -> Text
unshownSeed opening made seed =
    withSeedOf opening seed
        <> " This seed is an output of transaction "
        <> identity made
        <> " (probe), which the chain did not show. If it never landed the \
           \seed is refused, and nothing is spent. Run \"probe\" without \
           \--seed only when you are sure that this transaction and the \
           \registry are not on the chain."

aCreationThatCannotGoOn :: Spec
aCreationThatCannotGoOn =
    describe "a creation that can no longer be finished" $
        forM_ ["registry continue", "continue"] $
            \program -> describe (T.unpack program) $ do
                it "names the seed its redeemer names, not the first input" $
                    withWorld $ \w -> do
                        (low, high) <- twoOutputs w
                        let create = creating w low [fst high] soon
                        Set.lookupMin (create ^. bodyTxL . inputsTxBodyL)
                            `shouldBe` Just (fst low)
                        creationSeeds [create] `shouldBe` [fst high]
                        hash <- saved w [create]
                        advised program w hash
                            `shouldReturn` withSeedOf "look" (fst high)
                it "names a seed that a landed transaction of the run made" $
                    withWorld $ \w -> do
                        (one, _) <- twoOutputs w
                        let (published, made) = publishing w one late
                            create = creating w made [fst made] soon
                        creationSeeds [create] `shouldBe` [fst made]
                        hash <- saved w [published, create]
                        lands w published
                        advised program w hash
                            `shouldReturn` withSeedOf "look" (fst made)
                it "keeps the seed while the chain does not show what made it" $
                    withWorld $ \w -> do
                        (one, _) <- twoOutputs w
                        let (published, made) = publishing w one soon
                            create = creating w made [fst made] soon
                        creationSeeds [create] `shouldBe` [fst made]
                        hash <- saved w [published, create]
                        advised program w hash
                            `shouldReturn` unshownSeed "look" published (fst made)
                it "says the wait first while that transaction can still land" $
                    withWorld $ \w -> do
                        (one, _) <- twoOutputs w
                        let (published, made) = publishing w one late
                            create = creating w made [fst made] soon
                        creationSeeds [create] `shouldBe` [fst made]
                        hash <- saved w [published, create]
                        advised program w hash
                            `shouldReturn` unshownSeed "then look" published (fst made)
                        said <- screen w
                        take 1 (drop 1 (reverse said))
                            `shouldSatisfy` any
                                (T.isPrefixOf "wait until the chain has passed ")
                it "keeps the seed where both landed and the provider lags" $
                    withWorld $ \w -> do
                        (one, _) <- twoOutputs w
                        let (published, made) = publishing w one soon
                            create = creating w made [fst made] soon
                        hash <- saved w [published, create]
                        -- the provider shows the input spent and neither of them
                        spentElsewhere w (fst one)
                        advised program w hash
                            `shouldReturn` unshownSeed "look" published (fst made)
                        lands w published
                        lands w create
                        e <- goAs program w (usual w) hash
                        succeeds e
                        quiet w
                it "gives no seed where the saved body names two" $
                    withWorld $ \w -> do
                        (one, two) <- twoOutputs w
                        let create = creating w one [fst one, fst two] soon
                        creationSeeds [create] `shouldBe` [fst one, fst two]
                        hash <- saved w [create]
                        line <- advised program w hash
                        said <- screenText w
                        forM_ [fst one, fst two] $ \seed ->
                            said `shouldSatisfy` not . T.isInfixOf (renderOutRef seed)
                        line
                            `shouldBe` creationOpening "look"
                                <> " and the first creation's seed: without it a \
                                   \second registry can be made."
                                <> itBuilds
                                <> " The seed is expected.seed in the receipt of \
                                   \the original \"probe\"; without that receipt, \
                                   \do not run it again: it can create a second \
                                   \registry."
                it "says not to create again where the creation is on the chain" $
                    withWorld $ \w -> do
                        (one, two) <- twoOutputs w
                        let other = paying w one 400_000 (Just soon)
                            create = creating w two [fst two] late
                        creationSeeds [create] `shouldBe` [fst two]
                        hash <- saved w [other, create]
                        lands w create
                        advised program w hash
                            `shouldReturn` "its creation is on the chain, so the \
                                           \registry is made: do not run \
                                           \\"probe\" again."
                forM_
                    [ ("failed", landsFailing, "the scripts failed on the chain for ")
                    , ("is unknown", landsUnshown, "the script result is not shown for ")
                    ]
                    $ \(how, arrives, stop') ->
                        it ("gives no advice where its script result " <> how) $
                            withWorld $ \w -> do
                                (one, two) <- twoOutputs w
                                let other = paying w one 400_000 (Just soon)
                                    create = creating w two [fst two] late
                                creationSeeds [create] `shouldBe` [fst two]
                                hash <- saved w [other, create]
                                arrives w create
                                tipAt w soon
                                e <- goAs program w (usual w) hash
                                stops e 15 stop'
                                quiet w
                                said <- screenText w
                                forM_ ["registry is made", "--seed", "original command"] $
                                    \phrase ->
                                        said `shouldSatisfy` not . T.isInfixOf phrase
                it "says what it said before of a run that creates nothing" $
                    withWorld $ \w -> do
                        (one, two) <- twoOutputs w
                        let paid = paying w one 400_000 (Just late)
                            other = paying w two 500_000 (Just soon)
                        hash <- saved w [paid, other]
                        lands w paid
                        advised program w hash
                            `shouldReturn` "look whether the work is already done; \
                                           \only if it is not, run the original \
                                           \command, \"probe\", again: it builds \
                                           \anew and says its own cost before it \
                                           \sends."
