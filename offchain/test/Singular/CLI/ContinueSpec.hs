{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.CLI.ContinueSpec
Description : Going on with a run that was saved as a bundle
License     : Apache-2.0

A run signed from a vault is made here as a program makes one: built,
saved as a bundle and stopped before anything is sent. Each row then brings
the chain to a state, goes on with the run and says what may be sent, what
is signed, what the journal holds and what the receipt says.

One recorder stands at the provider's submission boundary for every row: it
counts the transactions handed over, the transactions the chain takes and
the signatures asked of the wallet.
-}
module Singular.CLI.ContinueSpec (spec) where

import Cardano.Crypto.Hash.Class (hashFromStringAsHex)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx
    ( bodyTxL
    , isValidTxL
    , mkBasicTx
    , txIdTx
    )
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , feeTxBodyL
    , inputsTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    , referenceInputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out (mkBasicTxOut, valueTxOutL)
import Cardano.Ledger.BaseTypes
    ( StrictMaybe (..)
    , TxIx (..)
    )
import Cardano.Ledger.Binary (serialize)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (eraProtVerHigh, hashScript)
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (KeyHash (..))
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Ledger.Val (inject, (<->))
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Exception
    ( SomeException
    , bracket
    , evaluate
    , throwIO
    , try
    )
import Control.Monad (forM, forM_, unless, void, when)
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
import Data.List (isPrefixOf, isSuffixOf)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromJust)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word32, Word64)
import Lens.Micro ((&), (.~), (^.))
import Network.HTTP.Types (status500)
import Network.Wai (responseLBS)
import Network.Wai.Handler.Warp (testWithApplication)
import System.Directory
    ( copyFile
    , createDirectoryIfMissing
    , getPermissions
    , listDirectory
    , removeFile
    , setOwnerWritable
    , setPermissions
    )
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (IOMode (ReadWriteMode), withFile)
import System.IO.Unsafe (unsafePerformIO)
import Test.Hspec
    ( Spec
    , describe
    , expectationFailure
    , it
    , shouldBe
    , shouldReturn
    , shouldSatisfy
    )

import GHC.IO.Handle.Lock (LockMode (ExclusiveLock), hTryLock)

import Singular.CLI.Command (WriteSettings (..))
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
import Singular.CLI.ManagedState (managedDir, walletPartition)
import Singular.CLI.Promise (Promise (..))
import Singular.CLI.Receipt
    ( JournalEntry (..)
    , appendJournal
    , bodiesDir
    , exitCodeOf
    , journalPath
    , readJournal
    )
import Singular.CLI.Session (txIdHex, withWrite)
import Singular.CLI.Steps (sendStep)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Deployment (renderOutRef)
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider
    ( HistoryFailure (..)
    , LedgerProvider (..)
    , ReadFailure (..)
    , Session (..)
    , SubmitResult (..)
    )
import Singular.Registry.ProviderAddress (providerAddress)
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
import Singular.Registry.Signing (SignedTx, signedTx)
import Singular.Registry.WaitTypes (WaitFailure (..), WaitStage (..))
import Singular.Registry.Wallet
    ( Wallet (..)
    , parseSignKey
    , walletFromSignKey
    )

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
    | -- | accepted, and not seen on the chain
      AcceptUnseen
    | -- | refused
      Refuse
    | -- | refused because the chain has it by now
      RefuseAndShow
    | -- | taken with failed scripts
      TakeFailing
    | -- | taken, with no script result to be had
      TakeUnshown

-- | A read of the provider that a row can make fail.
data Reading = TipRead | PlaceRead | OutputRead | HistoryRead | TimeRead
    deriving stock (Eq, Show)

data World = World
    { wRig :: Rig
    , wRoot :: FilePath
    -- ^ the state root given to the command
    , wToken :: FilePath -> FilePath
    -- ^ the wallet's folder under a state root
    , wHanded :: IORef [Text]
    , wIncluded :: IORef [Text]
    , wSigned :: IORef Int
    , wScreen :: IORef [Text]
    , wAnswers :: IORef [(Text, Answer)]
    , wOnShown :: IORef (IO ())
    , wOnConfirm :: IORef [(Text, IO ())]
    , wFailing :: IORef [Reading]
    , wSignFails :: IORef (Maybe Int)
    -- ^ the signature, counted from one, that fails
    }

withWorld :: (World -> IO a) -> IO a
withWorld use = withRig $ \rig -> do
    handedRef <- newIORef []
    included <- newIORef []
    signed <- newIORef 0
    screen <- newIORef []
    answers <- newIORef []
    onShown <- newIORef (pure ())
    onConfirm <- newIORef []
    failing <- newIORef []
    signFails <- newIORef Nothing
    let root = rigDir rig </> "state"
        folder under =
            managedDir
                under
                42
                (fixedPolicy, AssetName mempty)
                (walletPartition (rigWallet rig))
    use
        ( World
            rig
            root
            folder
            handedRef
            included
            signed
            screen
            answers
            onShown
            onConfirm
            failing
            signFails
        )

-- | The application the folders of these rows are named after.
fixedPolicy :: PolicyID
fixedPolicy = PolicyID (hashScript standInScript)

folderOf :: World -> FilePath
folderOf w = wToken w (wRoot w)

-- ---------------------------------------------------------
-- Transactions of a run
-- ---------------------------------------------------------

-- | The end of the window of a transaction that stays open through a row.
late :: Word64
late = 10_000

-- | A slot the tip of a fresh chain is well under.
soon :: Word64
soon = 500

fee :: Coin
fee = Coin 1_000_000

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

-- | A payment of the wallet to itself, with the end of its window.
paying :: World -> Funds -> Maybe Word64 -> ConwayTx
paying w (input, Coin held) end =
    mkBasicTx $
        mkBasicTxBody
            & inputsTxBodyL .~ Set.singleton input
            & outputsTxBodyL
                .~ StrictSeq.singleton
                    ( mkBasicTxOut
                        (walletAddr (rigWallet (wRig w)))
                        (inject (Coin held) <-> inject fee)
                    )
            & feeTxBodyL .~ fee
            & vldtTxBodyL
                .~ ValidityInterval
                    SNothing
                    (maybe SNothing (SJust . SlotNo) end)

-- | The output a payment makes, for the next one to spend.
after :: ConwayTx -> Funds -> Funds
after tx (_, Coin held) =
    (TxIn (txIdTx tx) (TxIx 0), Coin (held - 1_000_000))

-- | A run of this many payments, each spending the one before it.
chain :: World -> [Maybe Word64] -> IO [ConwayTx]
chain w ends = do
    first : _ <- wallet w
    pure (go first ends)
  where
    go _ [] = []
    go funds (end : rest) =
        let tx = paying w funds end
        in  tx : go (after tx funds) rest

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
    pure (paying w first one, paying w second two)

identity :: ConwayTx -> Text
identity = txIdHex

-- ---------------------------------------------------------
-- The first run: built, saved, stopped before a send
-- ---------------------------------------------------------

-- | A provider address that answers nothing.
withDeadProvider :: (ProviderSettings -> IO a) -> IO a
withDeadProvider = withDeadProviderOn 42

withDeadProviderOn :: Word32 -> (ProviderSettings -> IO a) -> IO a
withDeadProviderOn magic use =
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
    endpoint _ answer = answer (responseLBS status500 [] "")

{- | A vault run of these transactions in the folder of a state root: its end
is whatever it is, here a provider that takes nothing.
-}
firstRun
    :: World
    -> FilePath
    -> [ConwayTx]
    -> IO (Either SomeException Aeson.Value)
firstRun w dir txs = do
    let rig = wRig w
        absent = HoldsToken fixedPolicy (AssetName "absent")
        env =
            Env
                { envTracer = rigTracer rig
                , envSigningNotice = \_ -> pure ()
                , envSource = "fixture"
                , envReads = \_ k -> k (capabilities rig)
                , envReaderReads = \_ k -> k (capabilities rig)
                , envWrites = \_ k -> k (capabilities rig)
                }
    withDeadProvider $ \provider ->
        try
            $ withWrite
                env
                dir
                "probe"
                WriteSettings
                    { writeProvider = provider
                    , writeSigner =
                        SignerVaultOpened (OpenedVault (rigWallet rig))
                    , writeConfirmTimeout = Nothing
                    }
            $ \wc -> do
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

saved :: World -> [ConwayTx] -> IO Text
saved w = savedIn w (folderOf w)

savedIn :: World -> FilePath -> [ConwayTx] -> IO Text
savedIn w dir txs = do
    _ <- firstRun w dir txs
    bundlesIn dir >>= \case
        [hash] -> pure hash
        other -> fail ("the first run saved " <> show (length other) <> " bundles")

-- ---------------------------------------------------------
-- The chain, moved by hand
-- ---------------------------------------------------------

unspent :: World -> ConwayTx -> IO Bool
unspent w tx = do
    facts <- chainNow (rigChain (wRig w))
    pure
        ( all
            (`Map.member` csUTxO facts)
            (Set.toList (tx ^. bodyTxL . inputsTxBodyL))
        )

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
    hideFromHistory (rigChain (wRig w)) (txIdTx tx)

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

{- | A hand-over of the first run, as the recorder counts them: offered, and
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
    let tx = signedTx signed
        name = identity tx
    -- a signature is asked when it is made, so it is made before it is counted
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
        Take ->
            unspent w tx >>= \case
                True -> lands w tx >> pure accepted
                False -> pure (SubmitRefused "an input is already spent")
        DropNotTaken -> pure (SubmitFailed "no answer")
        LoseAnswer -> do
            lands w tx
            pure (SubmitUncertain "the answer was lost")
        AcceptUnseen -> pure accepted
        Refuse -> pure (SubmitRefused "the ledger said no")
        RefuseAndShow -> do
            lands w tx
            pure (SubmitRefused "an input is already spent")
        TakeFailing -> landsFailing w tx >> pure accepted
        TakeUnshown -> landsUnshown w tx >> pure accepted

confirmed :: World -> ConwayTx -> IO ()
confirmed w tx = do
    let name = identity tx
    hooks <- readIORef (wOnConfirm w)
    forM_ [act | (on, act) <- hooks, on == name] id
    included <- readIORef (wIncluded w)
    unless (name `elem` included) $
        throwIO (WaitFailure SessionConfirmationWait (txIdTx tx) 1 1 Nothing)

-- | The provider with the reads a row names failing.
breaking :: World -> LedgerProvider w IO -> LedgerProvider w IO
breaking w provider =
    provider
        { acquire = \request action ->
            acquire provider request (action . broken)
        }
  where
    down = BackendReadFailure "the provider is down"
    failing what broke otherwise' =
        readIORef (wFailing w) >>= \names ->
            if what `elem` names then pure (Left broke) else otherwise'
    broken session =
        session
            { tipObservation = failing TipRead down (tipObservation session)
            , networkTime = failing TimeRead down (networkTime session)
            , inclusion = failing PlaceRead down . inclusion session
            , outputs = failing OutputRead down . outputs session
            , transactions =
                failing HistoryRead (HistoryReadFailure down)
                    . transactions session
            }

continuing :: World -> Env
continuing w =
    Env
        { envTracer = rigTracer rig
        , envSigningNotice = \make -> do
            said <- make
            first <- null <$> readIORef (wScreen w)
            modifyIORef' (wScreen w) (<> said)
            when first $ do
                act <- readIORef (wOnShown w)
                writeIORef (wOnShown w) (pure ())
                act
        , envSource = "fixture"
        , envReads = \_ k -> k recorded
        , envReaderReads = \_ k -> k recorded
        , envWrites = \_ k -> k recorded
        }
  where
    rig = wRig w
    recorded =
        let base = capabilities rig
            (network, provider) = capReads base
        in  base
                { capReads = (network, breaking w provider)
                , capSubmit = handOver w
                , capConfirm = confirmed w
                }

-- | The wallet of the vault, its signatures counted and able to fail.
counted :: World -> Wallet -> Wallet
counted w signer =
    signer
        { walletSignBody = \body -> unsafePerformIO $ do
            n <- atomicModifyIORef' (wSigned w) (\k -> (k + 1, k + 1))
            fails <- readIORef (wSignFails w)
            when (fails == Just n) $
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
    }

usual :: World -> Going
usual w = Going (Just (wRoot w)) 42 (rigWallet (wRig w))

goWith :: World -> Going -> Text -> IO Ended
goWith w going hash =
    withDeadProviderOn (goingMagic going) $ \provider -> do
        answer <-
            try @CommandFailure $
                continueRun
                    (continuing w)
                    (goingRoot going)
                    WriteSettings
                        { writeProvider = provider
                        , writeSigner =
                            SignerVaultOpened
                                (OpenedVault (counted w (goingWallet going)))
                        , writeConfirmTimeout = Just 1
                        }
                    hash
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

{- | A creation of the registry of this seed, saved as a bundle for a signer
elsewhere: the command a person repeats, with its own admission.
-}
creationSaved :: World -> TxIn -> FilePath -> IO Run
creationSaved w seed name = do
    let rig = wRig w
    runViaHost
        standInHost
        rig
        (continuing w){envWrites = \_ k -> k (capabilities rig)}
        "bob"
        "a saved creation"
        ( ["registry", "create"]
            <> policyArgs
            <> ["--seed", T.unpack (renderOutRef seed)]
            <> externalArgs rig (rigDir rig </> name)
        )

-- | The hash of the bundle a saved creation reports, and the ends of its windows.
bundleOf :: Run -> IO (Text, [Word64])
bundleOf r =
    case Aeson.fromJSON
        <$> (fieldOf "bundle" (runReceipt r) >>= fieldOf "hash") of
        Just (Aeson.Success hash) ->
            case fieldOf "bundle" (runReceipt r) >>= fieldOf "transactions" of
                Just (Aeson.Array txs) -> do
                    ends <- forM (toList txs) $ \tx ->
                        case Aeson.fromJSON <$> fieldOf "deadline" tx of
                            Just (Aeson.Success slot) -> pure slot
                            _ -> fail ("no end: " <> show tx)
                    pure (hash, ends)
                other -> fail ("transactions: " <> show other)
        _ -> fail ("no bundle: " <> show (runReceipt r))
  where
    fieldOf name = \case
        Aeson.Object o -> KeyMap.lookup name o
        _ -> Nothing

-- ---------------------------------------------------------
-- What a row looks at
-- ---------------------------------------------------------

handed :: World -> IO [Text]
handed = readIORef . wHanded

taken :: World -> IO [Text]
taken = readIORef . wIncluded

signatures :: World -> IO Int
signatures = readIORef . wSigned

screenText :: World -> IO Text
screenText w = T.unlines <$> readIORef (wScreen w)

objects :: Text -> Ended -> [Aeson.Object]
objects field e = case KeyMap.lookup (Key.fromText field) (endedReceipt e) of
    Just (Aeson.Array xs) -> [o | Aeson.Object o <- toList xs]
    _ -> []

textOf :: Text -> Aeson.Object -> Text
textOf field o = case KeyMap.lookup (Key.fromText field) o of
    Just (Aeson.String t) -> t
    _ -> ""

-- | What the receipt says became of each transaction.
hows :: Ended -> [(Text, Text)]
hows e =
    [(textOf "identity" o, textOf "how" o) | o <- objects "submissions" e]

-- | What stands in the way, as the receipt lists it.
obstacles :: Ended -> [(Text, Text)]
obstacles e =
    [(textOf "kind" o, textOf "identity" o) | o <- objects "obstacles" e]

events :: FilePath -> IO [(Text, Text)]
events dir = map (\e -> (journalTxId e, journalEvent e)) <$> readJournal dir

landedOf, deadOf :: World -> IO [Text]
landedOf w = do
    lines' <- events (folderOf w)
    pure [tx | (tx, "landed") <- lines']
deadOf w = do
    lines' <- events (folderOf w)
    pure [tx | (tx, "dead") <- lines']

journalBytes :: World -> IO BS.ByteString
journalBytes w = BS.readFile (journalPath (folderOf w))

-- | A stop by its status, a phrase of its reason and nothing handed over.
stops :: Ended -> Int -> Text -> IO ()
stops e status phrase = do
    (endedStatus e, endedReason e) `shouldSatisfy` \(got, why) ->
        got == status && phrase `T.isInfixOf` why

succeeds :: Ended -> IO ()
succeeds e = (endedStatus e, endedReason e) `shouldBe` (0, "")

-- | Nothing was signed, sent or written.
untouched :: World -> BS.ByteString -> IO ()
untouched w before = do
    signatures w `shouldReturn` 0
    handed w `shouldReturn` []
    journalBytes w `shouldReturn` before

-- | A dead line for a member, as a run that gave it up leaves one.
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
            appendJournal
                (folderOf w)
                waiting{journalEvent = "dead", journalDetail = Just why}

holdingTheLock :: FilePath -> IO a -> IO a
holdingTheLock dir action = do
    createDirectoryIfMissing True dir
    withFile (dir </> ".lock") ReadWriteMode $ \lock -> do
        hTryLock lock ExclusiveLock `shouldReturn` True
        action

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
    normalSend
    afterAStop
    aMemberLandsAlone
    aMemberIsGone
    anInputIsGone
    theScriptResult
    moreThanOneObstacle
    deadAndExpired
    refusals
    aReadFails
    theRecord
    theWindowEnd
    theRest

normalSend :: Spec
normalSend = describe "a run stopped after signing, nothing sent" $ do
    it
        "is the control: each is handed over once, taken once and signed once"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            e <- goOn w hash
            succeeds e
            let names = map identity [a, b, c]
            handed w `shouldReturn` names
            taken w `shouldReturn` names
            signatures w `shouldReturn` 3
            hows e `shouldBe` map (,"sent") names
            landedOf w `shouldReturn` names
            deadOf w `shouldReturn` []
    it "names itself and the run it goes on with" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            e <- goOn w hash
            textOf "command" (endedReceipt e) `shouldBe` "registry continue"
            case KeyMap.lookup "continued" (endedReceipt e) of
                Just (Aeson.Object o) -> do
                    textOf "command" o `shouldBe` "probe"
                    textOf "bundleHash" o `shouldBe` hash
                other -> expectationFailure ("continued: " <> show other)
    it "shows the list and the fees before the first signature" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            atShown <- newIORef Nothing
            writeIORef (wOnShown w) $
                signatures w >>= writeIORef atShown . Just
            e <- goOn w hash
            succeeds e
            readIORef atShown `shouldReturn` Just 0
            said <- screenText w
            forM_
                [ "on the chain, not sent again"
                , "will be sent, fee"
                , "to pay now:"
                , identity a
                , identity c
                ]
                $ \part -> said `shouldSatisfy` T.isInfixOf part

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
            hows e
                `shouldBe` [ (identity a, "found")
                           , (identity b, "sent")
                           , (identity c, "sent")
                           ]
    it "does not send again one taken whose answer was lost" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            handedBefore w b True
            e <- goOn w hash
            succeeds e
            handed w `shouldReturn` map identity [a, b, c]
            hows e
                `shouldBe` [ (identity a, "found")
                           , (identity b, "found")
                           , (identity c, "sent")
                           ]
    it
        "hands over one seen late again, finds it at the second look and goes on"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            handedBefore w b False
            writeIORef (wAnswers w) [(identity b, RefuseAndShow)]
            e <- goOn w hash
            succeeds e
            handed w `shouldReturn` map identity [a, b, b, c]
            taken w `shouldReturn` map identity [a, b, c]
            lookup (identity b) (hows e) `shouldBe` Just "found"
            deadOf w `shouldReturn` []
    it
        "stops at a refusal it cannot explain, leaves the bundle waiting, and goes on later"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            handedBefore w b False
            writeIORef (wAnswers w) [(identity b, Refuse)]
            e <- goOn w hash
            stops e 11 "refused"
            endedReason e `shouldSatisfy` T.isInfixOf "the ledger said no"
            hows e
                `shouldBe` [ (identity a, "found")
                           , (identity b, "submission-refused")
                           , (identity c, "not-sent")
                           ]
            deadOf w `shouldReturn` []
            landedOf w `shouldReturn` [identity a]
            lands w b
            again <- goOn w hash
            succeeds again
            handed w `shouldReturn` map identity [a, b, b, c]
    forM_
        [ ("an answer that never came", DropNotTaken, "may have been taken")
        , ("an answer that was lost", LoseAnswer, "may have been taken")
        ,
            ( "one accepted and not seen in time"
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
                    hows e
                        `shouldBe` [ (identity a, "sent")
                                   , (identity b, "sent-unknown")
                                   , (identity c, "not-sent")
                                   ]
                    deadOf w `shouldReturn` []
    it "sends nothing when all had landed, and journals them" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            forM_ [a, b, c] $ \tx -> handedBefore w tx True
            e <- goOn w hash
            succeeds e
            signatures w `shouldReturn` 0
            handed w `shouldReturn` map identity [a, b, c]
            hows e `shouldBe` map ((,"found") . identity) [a, b, c]
            landedOf w `shouldReturn` map identity [a, b, c]
    it "completes the journal when only the first run's check had failed" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            forM_ [a, b, c] $ \tx -> handedBefore w tx True
            entries <- readJournal (folderOf w)
            forM_
                [ x
                | x <- entries
                , journalTxId x == identity a
                , journalEvent x == "waiting-for-signatures"
                ]
                $ \waiting ->
                    appendJournal (folderOf w) waiting{journalEvent = "landed"}
            e <- goOn w hash
            succeeds e
            signatures w `shouldReturn` 0
            landedOf w `shouldReturn` map identity [a, b, c]

aMemberLandsAlone :: Spec
aMemberLandsAlone = describe "one lands by itself while the one before is waited for" $ do
    it "is found and not sent" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef (wOnConfirm w) [(identity a, lands w b)]
            e <- goOn w hash
            succeeds e
            handed w `shouldReturn` map identity [a, c]
            lookup (identity b) (hows e) `shouldBe` Just "found"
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
                    handed w `shouldReturn` [identity a]
                    landedOf w `shouldReturn` [identity a]

aMemberIsGone :: Spec
aMemberIsGone = describe "one that was on the chain is gone" $ do
    it "stops at the look before the next, and does not send it again" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            handedBefore w a True
            writeIORef (wOnShown w) (rolledBack w a)
            e <- goOn w hash
            stops e 15 "is gone"
            handed w `shouldReturn` [identity a]
    it "stops when a found one goes while another is confirmed" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just late)
            hash <- saved w [a, b]
            handedBefore w b True
            writeIORef (wOnConfirm w) [(identity a, rolledBack w b)]
            e <- goOn w hash
            stops e 15 (identity b)
            handed w `shouldReturn` map identity [b, a]
    it "stops when a sent one goes while the next is confirmed" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just late)
            hash <- saved w [a, b]
            writeIORef (wOnConfirm w) [(identity b, rolledBack w a)]
            e <- goOn w hash
            stops e 15 (identity a)
            handed w `shouldReturn` map identity [a, b]
            lookup (identity a) (hows e) `shouldBe` Just "sent"

anInputIsGone :: Spec
anInputIsGone = describe "an input of one still to send is not unspent" $ do
    let needs field b other =
            b & bodyTxL . field .~ Set.singleton other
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
            obstacles e `shouldSatisfy` elem ("input-gone", identity b)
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
            handed w `shouldReturn` [identity a]
    forM_
        [ ("a collateral input", Left ())
        , ("a reference input", Right ())
        ]
        $ \(name, which) -> do
            let prepare w = do
                    first : second : third : _ <- wallet w
                    let a = paying w first (Just late)
                        b0 = paying w second (Just late)
                        b = case which of
                            Left () -> needs collateralInputsTxBodyL b0 (fst third)
                            Right () -> needs referenceInputsTxBodyL b0 (fst third)
                    pure (a, b, fst third)
            it ("stops for " <> name <> " gone at the first look") $
                withWorld $ \w -> do
                    (a, b, other) <- prepare w
                    hash <- saved w [a, b]
                    spentElsewhere w other
                    e <- goOn w hash
                    stops e 15 "not unspent"
                    signatures w `shouldReturn` 0
                    handed w `shouldReturn` []
            it ("stops for " <> name <> " gone before its turn") $
                withWorld $ \w -> do
                    (a, b, other) <- prepare w
                    hash <- saved w [a, b]
                    writeIORef (wOnConfirm w) [(identity a, spentElsewhere w other)]
                    e <- goOn w hash
                    stops e 15 "not unspent"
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
                    obstacles e `shouldSatisfy` elem (kind, identity a)
                    signatures w `shouldReturn` 0
                    handed w `shouldReturn` []
                    landedOf w `shouldReturn` []
            it ("stops after a send that ends with " <> name) $
                withWorld $ \w -> do
                    (a, b, c) <- threeOpen w
                    hash <- saved w [a, b, c]
                    writeIORef (wAnswers w) [(identity b, answer)]
                    e <- goOn w hash
                    stops e 15 phrase
                    handed w `shouldReturn` map identity [a, b]
                    lookup (identity c) (hows e) `shouldBe` Just "not-sent"
                    landedOf w `shouldReturn` [identity a]

moreThanOneObstacle :: Spec
moreThanOneObstacle = describe
    "several things in the way: the first gives the status, all are listed"
    $ do
        let run w endB endC = do
                first : second : third : _ <- wallet w
                let a = paying w first (Just late)
                    b = paying w second (Just endB)
                    c = paying w third (Just endC)
                hash <- saved w [a, b, c]
                pure (a, b, c, hash)
            spendsOf tx = Set.toList (tx ^. bodyTxL . inputsTxBodyL)
            listed e wanted =
                forM_ wanted $ \one -> obstacles e `shouldSatisfy` elem one
        it "a failed read and failed scripts" $
            withWorld $ \w -> do
                (a, _, _, hash) <- run w late late
                landsFailing w a
                writeIORef (wFailing w) [OutputRead]
                e <- goOn w hash
                stops e 12 "nothing is known"
                listed e [("scripts-failed", identity a)]
                obstacles e `shouldSatisfy` any ((== "unread") . fst)
        it "a failed read and a closed window" $
            withWorld $ \w -> do
                (_, _, c, hash) <- run w late soon
                tipAt w soon
                writeIORef (wFailing w) [OutputRead]
                e <- goOn w hash
                stops e 12 "nothing is known"
                listed e [("window-closed", identity c)]
        it "a failed read and an input gone" $
            withWorld $ \w -> do
                (a, b, _, hash) <- run w late late
                landsFailing w a
                forM_ (spendsOf b) (spentElsewhere w)
                writeIORef (wFailing w) [HistoryRead]
                e <- goOn w hash
                stops e 12 "nothing is known"
                listed e [("input-gone", identity b)]
        it "failed scripts and a closed window" $
            withWorld $ \w -> do
                (a, _, c, hash) <- run w late soon
                landsFailing w a
                tipAt w soon
                e <- goOn w hash
                stops e 15 "scripts failed"
                listed
                    e
                    [("scripts-failed", identity a), ("window-closed", identity c)]
        it "failed scripts and an input gone" $
            withWorld $ \w -> do
                (a, b, _, hash) <- run w late late
                landsFailing w a
                forM_ (spendsOf b) (spentElsewhere w)
                e <- goOn w hash
                stops e 15 "scripts failed"
                listed e [("scripts-failed", identity a), ("input-gone", identity b)]
        it "a closed window and an input gone, nothing landed" $
            withWorld $ \w -> do
                (_, b, c, hash) <- run w late soon
                forM_ (spendsOf b) (spentElsewhere w)
                tipAt w soon
                e <- goOn w hash
                stops e 10 "can no longer be finished"
                listed e [("window-closed", identity c), ("input-gone", identity b)]
                signatures w `shouldReturn` 0

deadAndExpired :: Spec
deadAndExpired = describe "a bundle given up, or with a window that is over" $ do
    it
        "is complete when all of it is on the chain, whatever an old line says"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            forM_ [a, b, c] (lands w)
            givenUp w b "expired, rebuild"
            e <- goOn w hash
            succeeds e
            signatures w `shouldReturn` 0
    it "reports what landed and sends nothing when one has expired" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just soon)
            hash <- saved w [a, b]
            lands w a
            tipAt w soon
            e <- goOn w hash
            stops e 15 "can no longer be finished"
            signatures w `shouldReturn` 0
            handed w `shouldReturn` []
            said <- screenText w
            forM_
                ["on the chain:", "not on the chain:", identity a, "(expired)"]
                $ \part -> said `shouldSatisfy` T.isInfixOf part
            said `shouldSatisfy` (not . T.isInfixOf "wait before you do:")
    it "says to wait while one of them can still land" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just soon) (Just late)
            hash <- saved w [a, b]
            tipAt w soon
            e <- goOn w hash
            stops e 10 "can no longer be finished"
            handed w `shouldReturn` []
            said <- screenText w
            said `shouldSatisfy` T.isInfixOf "wait before you do:"
    it "is complete when a refused one landed later" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            givenUp w b "the node refused it: no"
            forM_ [a, b, c] (lands w)
            e <- goOn w hash
            succeeds e
    it "shows the journal's text for a refused one that is still lacking" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            lands w a
            givenUp w b "the node refused it: no"
            e <- goOn w hash
            stops e 15 "can no longer be finished"
            said <- screenText w
            said `shouldSatisfy` T.isInfixOf "the node refused it: no"
            handed w `shouldReturn` []

refusals :: Spec
refusals = describe "continue never gives a bundle up" $
    it "writes no dead line when a window is over" $
        withWorld $ \w -> do
            (a, b) <- twoApart w (Just late) (Just soon)
            hash <- saved w [a, b]
            tipAt w soon
            e <- goOn w hash
            stops e 10 "can no longer be finished"
            deadOf w `shouldReturn` []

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
                before <- journalBytes w
                e <- goOn w hash
                stops e 12 "nothing is known"
                untouched w before
    it "signs nothing when the first look cannot make the history read" $
        withWorld $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            forM_ [a, b] (lands w)
            writeIORef (wFailing w) [HistoryRead]
            e <- goOn w hash
            stops e 12 "nothing is known"
            signatures w `shouldReturn` 0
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
                stops e 12 "nothing is known"
                handed w `shouldReturn` [identity a]
                lookup (identity a) (hows e) `shouldBe` Just "sent"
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
            lookup (identity a) (hows e) `shouldBe` Just "sent"
            lookup (identity b) (hows e) `shouldBe` Just "sent"
    it
        "keeps what was sent when the journal cannot be written after a send"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            let journal = journalPath (folderOf w)
                writable yes = do
                    held <- getPermissions journal
                    setPermissions journal (setOwnerWritable yes held)
            writeIORef (wOnConfirm w) [(identity a, writable False)]
            e <- goOn w hash
            stops e 15 "journal"
            handed w `shouldReturn` [identity a]
            lookup (identity a) (hows e) `shouldBe` Just "sent"
            landedOf w `shouldReturn` []
            writable True
            writeIORef (wOnConfirm w) []
            again <- goOn w hash
            succeeds again
            handed w `shouldReturn` map identity [a, b, c]
            lookup (identity a) (hows again) `shouldBe` Just "found"
            landedOf w `shouldReturn` map identity [a, b, c]

theRecord :: Spec
theRecord = describe "a record that does not fit: nothing is signed or written" $ do
    let prepared w = do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            pure (a, b, c, hash)
        bundleFile w hash =
            bodiesDir (folderOf w) </> ("bundle-" <> T.unpack hash <> ".bundle")
        bodyFile w tx =
            bodiesDir (folderOf w) </> (T.unpack (identity tx) <> ".cbor.hex")
        submit = "singular wallet submit"
        refused w going hash phrases = do
            before <- journalBytes w
            e <- goWith w going hash
            forM_ phrases (stops e 10)
            untouched w before
        rewrite w change = do
            held <- journalBytes w
            BS.writeFile
                (journalPath (folderOf w))
                (BC.unlines (change (BC.lines held)))
        isWaiting tx line =
            BC.pack (T.unpack (identity tx)) `BS.isInfixOf` line
                && "waiting-for-signatures" `BS.isInfixOf` line
    it "a hash of no saved bundle" $
        withWorld $ \w -> do
            _ <- prepared w
            refused w (usual w) (T.replicate 64 "0") ["no saved bundle"]
    it "a hash that is not whole" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            refused w (usual w) (T.take 12 hash) ["whole bundle hash"]
    it "another network in the settings" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            refused w (usual w){goingMagic = 1} hash ["no saved bundle"]
    it "a bundle of another network, moved into this network's folder" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            let elsewhere =
                    managedDir
                        (wRoot w)
                        1
                        (fixedPolicy, AssetName mempty)
                        (walletPartition (rigWallet (wRig w)))
            createDirectoryIfMissing True (bodiesDir elsewhere)
            copyFile (journalPath (folderOf w)) (journalPath elsewhere)
            names <- listDirectory (bodiesDir (folderOf w))
            forM_ names $ \name ->
                copyFile
                    (bodiesDir (folderOf w) </> name)
                    (bodiesDir elsewhere </> name)
            refused w (usual w){goingMagic = 1} hash ["another network"]
    it "another key, which finds no bundle" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            other <- otherWallet
            refused w (usual w){goingWallet = other} hash ["no saved bundle"]
    it "another key, with the bundle moved into its folder" $
        withWorld $ \w -> do
            (_, _, _, hash) <- prepared w
            other <- otherWallet
            let theirs =
                    managedDir
                        (wRoot w)
                        42
                        (fixedPolicy, AssetName mempty)
                        (walletPartition other)
            createDirectoryIfMissing True (bodiesDir theirs)
            copyFile (journalPath (folderOf w)) (journalPath theirs)
            names <- listDirectory (bodiesDir (folderOf w))
            forM_ names $ \name ->
                copyFile
                    (bodiesDir (folderOf w) </> name)
                    (bodiesDir theirs </> name)
            refused
                w
                (usual w){goingWallet = other}
                hash
                ["not signed by this wallet"]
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
            BS.appendFile (bundleFile w hash) "\n"
            before <- journalBytes w
            e <- goOn w hash
            stops e 10 "do not have that hash"
            endedReason e `shouldSatisfy` (not . T.isInfixOf submit)
            untouched w before
    it "a missing waiting line" $
        withWorld $ \w -> do
            (_, b, _, hash) <- prepared w
            rewrite w (filter (not . isWaiting b))
            refused w (usual w) hash ["waiting lines", submit]
    it "a doubled waiting line" $
        withWorld $ \w -> do
            (_, b, _, hash) <- prepared w
            rewrite w (concatMap (\l -> if isWaiting b l then [l, l] else [l]))
            refused w (usual w) hash ["waiting lines", submit]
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
                (usual w)
                hash
                [ T.pack (journalPath (folderOf w))
                , "line " <> T.pack (show count)
                ]
    it "a missing saved body" $
        withWorld $ \w -> do
            (_, b, _, hash) <- prepared w
            removeFile (bodyFile w b)
            refused w (usual w) hash [identity b, submit]
    it "a saved body that is another transaction" $
        withWorld $ \w -> do
            (a, b, _, hash) <- prepared w
            copyFile (bodyFile w a) (bodyFile w b)
            refused w (usual w) hash [identity b, submit]
    it "a transaction without an end, last, after one that could be sent" $
        withWorld $ \w -> do
            [a, b] <- chain w [Just late, Nothing]
            hash <- saved w [a, b]
            refused
                w
                (usual w)
                hash
                ["has no end to its window", identity b, submit]
    it "a transaction without an end, first and already on the chain" $
        withWorld $ \w -> do
            [a, b] <- chain w [Nothing, Just late]
            hash <- saved w [a, b]
            lands w a
            refused
                w
                (usual w)
                hash
                ["has no end to its window", identity a, submit]
    it "every transaction of a saved creation has an end" $
        withWorld $ \w -> do
            first : _ <- map fst <$> wallet w
            r <- creationSaved w first "create.bundle"
            runExit r `shouldBe` ExitFailure 19
            (_, ends) <- bundleOf r
            length ends `shouldSatisfy` (>= 2)

theWindowEnd :: Spec
theWindowEnd = describe
    "a window that is over by the clock while the tip stands still"
    $ do
        let prepared w = do
                (a, b) <- twoApart w (Just late) (Just soon)
                hash <- saved w [a, b]
                lands w a
                pure (b, hash)
        it
            "holds another write back until the tip reaches the end, and says why"
            $ withWorld
            $ \w -> do
                first : _ <- map fst <$> wallet w
                one <- creationSaved w first "one.bundle"
                (hash, ends) <- bundleOf one
                tipAt w (minimum ends - 1)
                held <- creationSaved w first "two.bundle"
                receiptReason held `shouldSatisfy` holdsBack hash
                tipAt w (maximum ends)
                through <- creationSaved w first "three.bundle"
                runExit through `shouldBe` ExitFailure 19
                receiptReason through `shouldBe` Nothing
        it "goes on when an end has no clock time to be read, and says that" $
            withWorld $ \w -> do
                (b, hash) <- prepared w
                writeIORef (wFailing w) [TimeRead]
                e <- goOn w hash
                succeeds e
                handed w `shouldReturn` [identity b]
                said <- screenText w
                said `shouldSatisfy` T.isInfixOf "cannot be read"
        it "still sends it with the tip one slot under the end" $
            withWorld $ \w -> do
                (b, hash) <- prepared w
                tipAt w (soon - 1)
                e <- goOn w hash
                succeeds e
                handed w `shouldReturn` [identity b]
        it "does not send it with the tip at the end" $
            withWorld $ \w -> do
                (_, hash) <- prepared w
                tipAt w soon
                e <- goOn w hash
                stops e 15 "can no longer be finished"
                handed w `shouldReturn` []

theRest :: Spec
theRest = do
    describe "another process holds the folder's lock" $
        it "stops before anything is read or signed" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                before <- journalBytes w
                e <- holdingTheLock (folderOf w) (goOn w hash)
                stops e 16 "another singular process"
                untouched w before
    describe "the first command repeated while the bundle waits" $
        it "stops as it does today and sends nothing" $
            withWorld $ \w -> do
                first : _ <- map fst <$> wallet w
                one <- creationSaved w first "one.bundle"
                (hash, _) <- bundleOf one
                again <- creationSaved w first "two.bundle"
                receiptReason again `shouldSatisfy` holdsBack hash
                handed w `shouldReturn` []
    describe "a continue after one that succeeded" $
        it "sends nothing and adds nothing to the journal" $
            withWorld $ \w -> do
                (a, b, c) <- threeOpen w
                hash <- saved w [a, b, c]
                goOn w hash >>= succeeds
                held <- journalBytes w
                goOn w hash >>= succeeds
                handed w `shouldReturn` map identity [a, b, c]
                signatures w `shouldReturn` 3
                journalBytes w `shouldReturn` held
    describe "a signer that fails"
        $ it
            "sends nothing for that one, keeps what was sent and says no secret"
        $ withWorld
        $ \w -> do
            (a, b, c) <- threeOpen w
            hash <- saved w [a, b, c]
            writeIORef (wSignFails w) (Just 2)
            e <- goOn w hash
            stops e 10 "signing failed"
            handed w `shouldReturn` [identity a]
            lookup (identity a) (hows e) `shouldBe` Just "sent"
            lookup (identity b) (hows e) `shouldBe` Just "not-sent"
            said <- screenText w
            held <- TE.decodeUtf8 <$> journalBytes w
            let receipt =
                    TE.decodeUtf8 . BL.toStrict $
                        Aeson.encode (endedReceipt e)
                secret = T.pack (take 32 secretHex)
            forM_ [said, held, receipt, endedReason e] $ \text ->
                text `shouldSatisfy` (not . T.isInfixOf secret)
    describe "the state root" $
        it "is the usual one when none is given" $
            withWorld $ \w -> do
                let home = rigDir (wRig w) </> "xdg"
                    folder = wToken w (home </> "singular")
                withVariable "XDG_STATE_HOME" home $ do
                    (a, b, c) <- threeOpen w
                    hash <- savedIn w folder [a, b, c]
                    e <- goWith w (usual w){goingRoot = Nothing} hash
                    succeeds e
                    handed w `shouldReturn` map identity [a, b, c]

-- | The refusal of a write while this bundle waits.
holdsBack :: Text -> Maybe Text -> Bool
holdsBack hash =
    maybe False (T.isInfixOf ("the journal holds bundle " <> hash))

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
