{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE TypeApplications #-}

{- | Reading one transaction by its exact id through the provider session:
the bytes as served, the decoded transaction, its script-validity flag, or
a named refusal. The Koios provider answers from the recorded preprod
service and from synthetic services; the synthetic raw chain answers from
the transactions it recorded; the provider trace names the read.
-}
module Singular.Registry.TransactionReadSpec (spec) where

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.PParams (emptyPParams)
import Cardano.Ledger.Api.Tx (isValidTxL, mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body (feeTxBodyL, mkBasicTxBody)
import Cardano.Ledger.Binary
    ( DecoderError
    , decCBOR
    , decodeFullAnnotator
    , serialize'
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Hashes (unsafeMakeSafeHash)
import Cardano.Ledger.TxIn (TxId (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (forM_, guard)
import Control.Monad.State.Strict (State, runState)
import Control.Tracer (Tracer (..))
import Data.Aeson
    ( Value (..)
    , decodeStrict'
    , encode
    , object
    , (.=)
    )
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Lazy qualified as LBS
import Data.Either (isRight)
import Data.Foldable (toList)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List (partition)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Lens.Micro ((&), (.~), (^.))
import Singular.Provider.Koios.Client qualified as Client
import Singular.Provider.Koios.Provider (koiosProvider)
import Singular.Provider.Koios.Recorded
    ( Fixture (..)
    , FixtureRequest (..)
    , FixtureSet (..)
    , loadFixtureSet
    , recordedTransport
    )
import Singular.Provider.Koios.Scripted (okJson)
import Singular.Provider.Koios.State
    ( ProviderState
    , initialProviderState
    , stateRuntime
    )
import Singular.Provider.Koios.Wire qualified as Wire
import Singular.Registry.Evidence (value)
import Singular.Registry.LedgerProvider
    ( Acquisition (..)
    , ChainTransaction (..)
    , LedgerProvider (..)
    , Network (..)
    , ReadFailure (..)
    , Session (..)
    )
import Singular.Registry.NetworkTimeSpec (loadNetworkFixture)
import Singular.Registry.ProviderTrace (tracedLedgerProvider)
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , RawChain
    , advanceChain
    , newRawChain
    , rawChainProvider
    , recordTransaction
    )
import Singular.Registry.SessionIO qualified as Services
import Singular.Registry.SyntheticTime (syntheticTime)
import Singular.Registry.TimeSource (TimeSource (..))
import Singular.Registry.Trace
    ( ErrorClass (..)
    , Query (..)
    , QueryEnd (..)
    , ReadEvent (..)
    )
import Test.Hspec

spec :: Spec
spec = describe "reading a transaction by its exact id" $ do
    recordedService
    syntheticService
    rawChain
    traced

-- ---------------------------------------------------------------------------
-- The Koios provider over the recorded preprod service
-- ---------------------------------------------------------------------------

{- | One recorded single-transaction @tx_cbor@ answer: the id asked, the
bytes the service served for it, and the validity flag it stated, if any.
Every field is read out of the recording, none is typed here.
-}
data Recording = Recording
    { recordedId :: TxId
    , recordedBytes :: ByteString
    , recordedStated :: Maybe Bool
    }

recordedService :: Spec
recordedService =
    describe "the Koios provider, from the recorded preprod service" $ do
        it
            "serves every recorded transaction the ledger decodes, and refuses by name each it does not"
            $ do
                set <- recordedSet
                source <- timeSource
                let (decodable, undecodable) =
                        partition (ledgerDecodes . recordedBytes) (recordings set)
                -- n > 1: a count of one cannot tell serving the transaction
                -- asked from serving the only transaction there is
                putStrLn
                    ( "recorded single-transaction answers: "
                        <> show (length (recordings set))
                        <> "; served: "
                        <> show (length decodable)
                        <> "; refused as undecodable: "
                        <> show (length undecodable)
                    )
                length decodable `shouldSatisfy` (> 1)
                mapM_ (servesRecording source set) decodable
                mapM_ (refusesRecording source set) undecodable
        it "refuses an id the recorded service does not know, by name" $ do
            set <- recordedSet
            source <- timeSource
            let unknown = txIdOfHex (Text.replicate 64 "0")
            readWith source (recordedClient set) unknown
                `shouldBe` Left (MissingTransaction unknown)

servesRecording :: TimeSource -> FixtureSet -> Recording -> IO ()
servesRecording source set recorded =
    case readWith source (recordedClient set) asked of
        Right served -> do
            chainTransactionId served `shouldBe` asked
            chainTransactionCbor served `shouldBe` recordedBytes recorded
            -- the transaction returned is exactly those bytes decoded: it
            -- encodes back to them, and its body hashes to the asked id
            bytesOf (chainTransactionTx served) `shouldBe` recordedBytes recorded
            txIdTx (chainTransactionTx served) `shouldBe` asked
            chainTransactionValid served
                `shouldBe` (chainTransactionTx served ^. isValidTxL == IsValid True)
            case recordedStated recorded of
                Just stated -> chainTransactionValid served `shouldBe` stated
                Nothing -> pure ()
        Left failure ->
            expectationFailure
                ( "the recorded transaction "
                    <> show asked
                    <> " was not served: "
                    <> show failure
                )
  where
    asked = recordedId recorded

-- | The ledger's own decoding of the recorded bytes, without the provider.
ledgerDecodes :: ByteString -> Bool
ledgerDecodes bytes =
    isRight
        ( decodeFullAnnotator
            (eraProtVerHigh @ConwayEra)
            "ConwayTx"
            decCBOR
            (LBS.fromStrict bytes)
            :: Either DecoderError ConwayTx
        )

-- | A recorded transaction the ledger cannot decode is refused by name.
refusesRecording :: TimeSource -> FixtureSet -> Recording -> IO ()
refusesRecording source set recorded =
    case readWith source (recordedClient set) (recordedId recorded) of
        Left (BackendReadFailure reason) ->
            reason
                `shouldSatisfy` Text.isInfixOf (Wire.txIdHex (recordedId recorded))
        other ->
            expectationFailure
                ( "the undecodable recorded transaction was not refused by name: "
                    <> show other
                )

-- | Every recorded @tx_cbor@ answer that names exactly one transaction.
recordings :: FixtureSet -> [Recording]
recordings set = mapMaybe recording (setFixtures set)
  where
    recording fixture = do
        let request = fixtureRequest fixture
        guard (fixtureCall request == Wire.CallTxCbor)
        [asked] <- askedIn (fixtureBody request)
        Array rows <-
            decodeStrict' (Client.answerBody (fixtureAnswer fixture))
        [Object row] <- Just (toList rows)
        String cborHex <- KM.lookup "cbor" row
        bytes <-
            either (const Nothing) Just (B16.decode (TE.encodeUtf8 cborHex))
        Just
            Recording
                { recordedId = txIdOfHex asked
                , recordedBytes = bytes
                , recordedStated = case KM.lookup "valid_contract" row of
                    Just (Bool stated) -> Just stated
                    _ -> Nothing
                }
    askedIn = \case
        Wire.JsonBody (Object body) -> case KM.lookup "_tx_hashes" body of
            Just (Array keys) -> Just [key | String key <- toList keys]
            _ -> Nothing
        _ -> Nothing

-- ---------------------------------------------------------------------------
-- The Koios provider over synthetic services
-- ---------------------------------------------------------------------------

syntheticService :: Spec
syntheticService =
    describe "the Koios provider, over a service serving chosen answers" $ do
        it "serves the transaction asked when the service serves it" $ do
            source <- timeSource
            mapM_
                ( \tx ->
                    fmap
                        chainTransactionId
                        (readWith source (serving [honestRow tx]) (txIdTx tx))
                        `shouldBe` Right (txIdTx tx)
                )
                [transactionWithFee fee | fee <- [1 .. 3]]
        it "never returns another transaction for the id asked" $ do
            source <- timeSource
            let asked = txIdTx (transactionWithFee 1)
                other = transactionWithFee 2
            -- the service answers with a different transaction, honestly
            -- described by its own id
            readWith source (serving [honestRow other]) asked
                `shouldBe` Left (MissingTransaction asked)
        it "never succeeds empty for an id the service does not list" $ do
            source <- timeSource
            let asked = txIdTx (transactionWithFee 1)
            readWith source (serving []) asked
                `shouldBe` Left (MissingTransaction asked)
        it
            "reports a failing service as a backend failure, never as an unknown id"
            $ do
                source <- timeSource
                let asked = txIdTx (transactionWithFee 1)
                    -- the control: the same client over a service that serves
                    -- the transaction is not failing
                    healthy = readWith source (serving [honestRow (transactionWithFee 1)]) asked
                fmap chainTransactionId healthy `shouldBe` Right asked
                forM_ [500, 502, 503, 429, 401, 404] $ \status ->
                    case readWith source (answering status) asked of
                        Left (BackendReadFailure _) -> pure ()
                        other ->
                            expectationFailure
                                ( "an HTTP "
                                    <> show status
                                    <> " was not a backend failure: "
                                    <> show other
                                )
                forM_ [Client.NoConnection "refused", Client.NoAnswerInTime] $ \silent ->
                    case readWith source (silentWith silent) asked of
                        Left (BackendReadFailure _) -> pure ()
                        other ->
                            expectationFailure
                                ("no answer was not a backend failure: " <> show other)
        it
            "refuses bytes whose body hashes to a different id, naming both ids"
            $ do
                source <- timeSource
                let asked = txIdTx (transactionWithFee 1)
                    wrong = transactionWithFee 2
                    lying = cborRow (Wire.txIdHex asked) (bytesOf wrong) Nothing
                case readWith source (serving [lying]) asked of
                    Left (BackendReadFailure reason) -> do
                        reason `shouldSatisfy` Text.isInfixOf (Wire.txIdHex asked)
                        reason `shouldSatisfy` Text.isInfixOf (Wire.txIdHex (txIdTx wrong))
                    other ->
                        expectationFailure
                            ("the mismatched body was not refused by name: " <> show other)
        it "refuses bytes that do not decode, naming the asked id" $ do
            source <- timeSource
            let asked = txIdTx (transactionWithFee 1)
                garbage =
                    cborRow
                        (Wire.txIdHex asked)
                        (BS.pack [0xde, 0xad, 0xbe, 0xef])
                        Nothing
            case readWith source (serving [garbage]) asked of
                Left (BackendReadFailure reason) ->
                    reason `shouldSatisfy` Text.isInfixOf (Wire.txIdHex asked)
                other ->
                    expectationFailure
                        ("the undecodable bytes were not refused by name: " <> show other)
        it
            "carries the backend's validity flag for that transaction, not a default"
            $ do
                source <- timeSource
                let valid = transactionWithFee 1
                    invalid = transactionWithFee 2 & isValidTxL .~ IsValid False
                    flagOf tx =
                        fmap
                            chainTransactionValid
                            (readWith source (serving [honestRow tx]) (txIdTx tx))
                flagOf valid `shouldBe` Right True
                flagOf invalid `shouldBe` Right False
        it "refuses a stated validity flag that contradicts the transaction" $ do
            source <- timeSource
            let invalid = transactionWithFee 2 & isValidTxL .~ IsValid False
                asked = txIdTx invalid
                contradicting =
                    cborRow (Wire.txIdHex asked) (bytesOf invalid) (Just True)
            -- the control: the same bytes with the honest flag are served
            fmap
                chainTransactionValid
                (readWith source (serving [honestRow invalid]) asked)
                `shouldBe` Right False
            case readWith source (serving [contradicting]) asked of
                Left (BackendReadFailure reason) ->
                    reason `shouldSatisfy` Text.isInfixOf (Wire.txIdHex asked)
                other ->
                    expectationFailure
                        ("the contradicting flag was not refused by name: " <> show other)
        it "refuses a read through a released session, as the other reads do" $ do
            source <- timeSource
            let tx = transactionWithFee 1
                provider =
                    koiosProvider
                        stateRuntime
                        (Network 1)
                        (pure (Right source))
                        (serving [honestRow tx])
                (escaped, afterRelease) =
                    runState
                        (acquire provider (Latest (Network 1)) pure)
                        initialProviderState
            case escaped of
                Right session -> do
                    let read' = fst (runState (transaction session (txIdTx tx)) afterRelease)
                        neighbour = fst (runState (inclusion session [txIdTx tx]) afterRelease)
                    fmap value read' `shouldBe` Left (ReleasedSession (sessionId session))
                    fmap value neighbour
                        `shouldBe` Left (ReleasedSession (sessionId session))
                Left failure -> expectationFailure ("acquisition failed: " <> show failure)

-- ---------------------------------------------------------------------------
-- The synthetic raw chain
-- ---------------------------------------------------------------------------

rawChain :: Spec
rawChain =
    describe "the synthetic raw chain" $ do
        it
            "serves each recorded transaction by its id, its bytes decoding to it"
            $ do
                let recorded = [transactionWithFee fee | fee <- [1 .. 3]]
                chain <- chainRecording recorded
                mapM_
                    ( \tx -> do
                        served <-
                            Services.withLatest (rawChainProvider chain) $ \session ->
                                transaction session (txIdTx tx)
                        case fmap value served of
                            Right found -> do
                                chainTransactionId found `shouldBe` txIdTx tx
                                chainTransactionTx found `shouldBe` tx
                                chainTransactionCbor found `shouldBe` bytesOf tx
                                txIdTx (chainTransactionTx found) `shouldBe` chainTransactionId found
                            Left failure -> expectationFailure ("not served: " <> show failure)
                    )
                    recorded
        it "refuses an id it never recorded, by name" $ do
            chain <- chainRecording [transactionWithFee 1]
            let unknown = txIdTx (transactionWithFee 9)
            served <-
                Services.withLatest (rawChainProvider chain) $ \session ->
                    transaction session unknown
            fmap value served `shouldBe` Left (MissingTransaction unknown)
        it "carries the recorded transaction's validity flag, not a default" $ do
            let valid = transactionWithFee 1
                invalid = transactionWithFee 2 & isValidTxL .~ IsValid False
            chain <- chainRecording [valid, invalid]
            flags <-
                Services.withLatest (rawChainProvider chain) $ \session ->
                    traverse
                        ( fmap (fmap (chainTransactionValid . value))
                            . transaction session
                            . txIdTx
                        )
                        [valid, invalid]
            flags `shouldBe` [Right True, Right False]
        it "refuses a read through a released session" $ do
            chain <- chainRecording [transactionWithFee 1]
            escaped <- Services.withLatest (rawChainProvider chain) pure
            released <- transaction escaped (txIdTx (transactionWithFee 1))
            fmap value released
                `shouldBe` Left (ReleasedSession (sessionId escaped))

chainRecording :: [ConwayTx] -> IO RawChain
chainRecording transactions = do
    chain <- newRawChain genesis
    advanceChain chain id
    mapM_ (recordTransaction chain) transactions
    pure chain

-- ---------------------------------------------------------------------------
-- The provider trace
-- ---------------------------------------------------------------------------

traced :: Spec
traced =
    describe "the provider trace" $ do
        it "records each read under the name transaction, answered or refused" $ do
            chain <- chainRecording [transactionWithFee 1]
            events <- newIORef ([] :: [ReadEvent])
            let known = txIdTx (transactionWithFee 1)
                unknown = txIdTx (transactionWithFee 9)
                tracer = Tracer (\event -> modifyIORef' events (<> [event]))
                (network, inner) = rawChainProvider chain
                provider = tracedLedgerProvider "test" tracer inner
            Services.withLatest (network, provider) $ \session -> do
                _ <- servedNetwork session
                _ <- transaction session known
                _ <- transaction session unknown
                pure ()
            observed <- readIORef events
            let reads' = [q | Queried q <- observed]
            -- the control: the tracer does see the other reads by name
            map queryName reads'
                `shouldBe` ["servedNetwork", "transaction", "transaction"]
            map querySource reads' `shouldBe` ["test", "test", "test"]
            map queryEnd (drop 1 reads')
                `shouldSatisfy` \case
                    [Answered _, QueryFailed (ErrorClass "MissingTransaction")] -> True
                    _ -> False

-- ---------------------------------------------------------------------------
-- Material
-- ---------------------------------------------------------------------------

-- | A distinct, real ledger transaction for each fee; no claim of admission.
transactionWithFee :: Integer -> ConwayTx
transactionWithFee fee = mkBasicTx (mkBasicTxBody & feeTxBodyL .~ Coin fee)

bytesOf :: ConwayTx -> ByteString
bytesOf = serialize' (eraProtVerHigh @ConwayEra)

-- | The row an honest service serves for a transaction.
honestRow :: ConwayTx -> Value
honestRow tx =
    cborRow
        (Wire.txIdHex (txIdTx tx))
        (bytesOf tx)
        (Just (tx ^. isValidTxL == IsValid True))

cborRow :: Text -> ByteString -> Maybe Bool -> Value
cborRow hash bytes stated =
    object $
        [ "tx_hash" .= hash
        , "cbor" .= TE.decodeUtf8 (B16.encode bytes)
        ]
            <> ["valid_contract" .= flag | Just flag <- [stated]]

{- | A client whose service answers every @tx_cbor@ request with these rows,
whatever was asked, and every other request with an empty answer.
-}
serving :: [Value] -> Client.Koios (State ProviderState)
serving rows =
    Client.Koios (Client.ClientConfig 20 10) $
        Client.Transport $ \request ->
            pure $ case Client.rawCall request of
                Wire.CallTxCbor -> okJson [] (LBS.toStrict (encode rows))
                _ -> okJson [] "[]"

-- | A client whose service answers every request with this failing status.
answering :: Int -> Client.Koios (State ProviderState)
answering status =
    Client.Koios (Client.ClientConfig 20 10) $
        Client.Transport $ \_ ->
            pure . Client.singleExchange $
                Right
                    Client.Answer
                        { Client.answerStatus = status
                        , Client.answerHeaders = []
                        , Client.answerBody = "the service is failing"
                        }

-- | A client whose service never answers.
silentWith :: Client.NoAnswer -> Client.Koios (State ProviderState)
silentWith silence =
    Client.Koios (Client.ClientConfig 20 10) $
        Client.Transport $
            \_ -> pure (Client.singleExchange (Left silence))

recordedClient :: FixtureSet -> Client.Koios (State ProviderState)
recordedClient set =
    Client.Koios (Client.ClientConfig 20 10) (recordedTransport set)

-- | One @transaction@ read in a fresh session over this client.
readWith
    :: TimeSource
    -> Client.Koios (State ProviderState)
    -> TxId
    -> Either ReadFailure ChainTransaction
readWith source client asked =
    either (error . show) (fmap value) . fst $
        runState
            ( acquire
                (koiosProvider stateRuntime (Network 1) (pure (Right source)) client)
                (Latest (Network 1))
                (\session -> transaction session asked)
            )
            initialProviderState

recordedSet :: IO FixtureSet
recordedSet =
    loadFixtureSet "test/fixtures/koios/preprod"
        >>= either (fail . show) pure

timeSource :: IO TimeSource
timeSource = do
    (manifest, genesisTime, history, _) <- loadNetworkFixture "preprod"
    pure (TimeSource manifest genesisTime history)

txIdOfHex :: Text -> TxId
txIdOfHex spelling =
    TxId . unsafeMakeSafeHash . fromMaybe (error "txIdOfHex") $
        hashFromBytes
            ( either
                (error "txIdOfHex is not hex")
                id
                (B16.decode (TE.encodeUtf8 spelling))
            )

genesis :: ChainFacts
genesis =
    ChainFacts
        { csNetwork = 42
        , csTip = Nothing
        , csPParams = emptyPParams
        , csUTxO = Map.empty
        , csRegistered = Set.empty
        , csNetworkTime = syntheticTime
        }
