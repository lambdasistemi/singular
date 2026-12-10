{-# LANGUAGE LambdaCase #-}

module Singular.Provider.Koios.ProviderSpec (spec) where

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Address
    ( AccountAddress (..)
    , AccountId (..)
    , Addr (..)
    )
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.PParams (emptyPParams)
import Cardano.Ledger.Api.Scripts.Data (Datum (..), binaryDataToData)
import Cardano.Ledger.Api.Tx (bodyTxL, isValidTxL, vldtTxBodyL)
import Cardano.Ledger.Api.Tx.Body
    ( feeTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    , referenceInputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out (TxOut, mkBasicTxOut, valueTxOutL)
import Cardano.Ledger.Api.Tx.Out qualified as Out
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.BaseTypes qualified as Ledger
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core
    ( eraProtVerHigh
    , mkBasicTx
    , mkBasicTxBody
    , txIdTxBody
    )
import Cardano.Ledger.Credential
    ( Credential (ScriptHashObj)
    , StakeReference (StakeRefNull)
    )
import Cardano.Ledger.Hashes (unsafeMakeSafeHash)
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Concurrent
    ( forkIO
    , newEmptyMVar
    , putMVar
    , readMVar
    , takeMVar
    , threadDelay
    , tryPutMVar
    )
import Control.Exception
    ( IOException
    , SomeException
    , finally
    , throwIO
    , try
    )
import Control.Monad (forM_, void, when)
import Control.Monad.State.Strict
    ( State
    , execState
    , gets
    , modify'
    , runState
    )
import Control.Tracer (Tracer (..), nullTracer, traceWith)
import Data.Aeson
    ( Value (..)
    , decodeStrict'
    , eitherDecode'
    , encode
    , object
    , toJSON
    , (.=)
    )
import Data.Aeson.Key qualified as AesonKey
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BS8
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (fold, toList)
import Data.Functor.Identity (runIdentity)
import Data.IORef
    ( atomicModifyIORef'
    , modifyIORef'
    , newIORef
    , readIORef
    , writeIORef
    )
import Data.List (isInfixOf, permutations, sort, sortOn, subsequences)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isNothing)
import Data.Maybe qualified
import Data.Sequence.Strict qualified as Seq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Data.Time (UTCTime (..), fromGregorian)
import Data.Word (Word64)
import GHC.Clock (getMonotonicTime)
import Lens.Micro ((%~), (&), (.~), (^.))
import PlutusTx.Builtins.Internal (BuiltinByteString (..))
import Singular.Provider.Koios.Client qualified as Client
import Singular.Provider.Koios.Evidence (publicEvidence)
import Singular.Provider.Koios.FakeServer
    ( Seen (..)
    , countAt
    , replayFixtures
    , respond
    , withFakeKoios
    )
import Singular.Provider.Koios.Http
    ( defaultHttpConfig
    , newHttpTransport
    )
import Singular.Provider.Koios.Provider
import Singular.Provider.Koios.Recorded
    ( Fixture (..)
    , FixtureRequest (..)
    , FixtureSet (..)
    , bodySha256
    , encodeFixture
    , fixtureRequestOf
    , loadFixtureSet
    , recordedTransport
    )
import Singular.Provider.Koios.Runtime (newIORuntime)
import Singular.Provider.Koios.Scripted
    ( assetTxRow
    , okJson
    , pageAnswer
    , queryParam
    , scriptHashOfByte
    , signedTransaction
    , txIdOfByte
    )
import Singular.Provider.Koios.State
import Singular.Provider.Koios.Wire qualified as Wire
import Singular.Reader qualified as Reader
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.ChainedView
    ( StagedTransaction (..)
    , chainedAnswer
    )
import Singular.Registry.Confirmation qualified as Confirmation
import Singular.Registry.ContractTable (parseContractTable)
import Singular.Registry.Evidence
    ( Evidenced (..)
    , SessionBinding (..)
    , SessionId (..)
    , unverifiedVerifier
    )
import Singular.Registry.LedgerProvider
import Singular.Registry.NetworkTime
    ( NetworkTimeFailure (..)
    , NetworkTimeManifest (..)
    , networkMagic
    )
import Singular.Registry.NetworkTimeSpec (loadNetworkFixture)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , advanceChain
    , newRawChain
    , rawChainProvider
    )
import Singular.Registry.ReaderSpec (readerRows)
import Singular.Registry.SessionEvidence
    ( FactRecord (..)
    , observeProvider
    )
import Singular.Registry.SessionIO qualified as Services
import Singular.Registry.Signing (signedTx)
import Singular.Registry.StateToken
    ( IdentityRefusal (..)
    , findStateOutput
    )
import Singular.Registry.SyntheticTime (syntheticTime)
import Singular.Registry.Terminal (newCapabilities)
import Singular.Registry.TimeSource (loadPinnedSource)
import Singular.Registry.Trace
    ( BackendEvent (..)
    , Query (..)
    , QueryEnd (..)
    , QuerySummary (..)
    , QueryWork (..)
    , sessionQueryWork
    )
import Singular.Registry.TraceRender (backendPhaseLog)
import Singular.Registry.TxBuilder.BookingFixture (payer)
import Singular.Registry.TxBuilder.Internal (mkInlineDatum, toPlcData)
import Singular.Registry.Types
    ( CageDatum (..)
    , OnChainRoot (..)
    , OnChainTokenState (..)
    )
import Singular.Registry.Wait (WaitFailure (..), WaitStage (..))
import Singular.State.Lineage (registryAsset)
import Singular.State.Preimage (activeTokenName)
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.Environment (lookupEnv)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import System.Timeout (timeout)
import Test.Hspec

spec :: Spec
spec = describe "Koios ledger provider constructor" $ do
    it
        "reader refuses a failed later asset page beside a complete live control"
        $ do
            corpus <- readerRows
            (readerRequest, observed, pair@(_, output)) <- case [ (request, obs, held) | (_, request, obs, Reader.Active held) <- corpus
                                                                ] of
                first : _ -> pure first
                [] -> fail "no native active observation"
            table <-
                either (fail . Text.unpack) pure $
                    parseContractTable $
                        LBS.toStrict $
                            encode $
                                object
                                    [ "rows" .= ([] :: [Value])
                                    , "applications" .= maybe [] pure (Reader.observedRelease observed)
                                    ]
            let row = case outputRow pair of
                    Object fields ->
                        Object
                            ( KM.insert
                                "address"
                                (String (Wire.renderAddress (output ^. Out.addrTxOutL)))
                                fields
                            )
                    _ -> error "output row is not an object"
                firstPage = pageAnswer [row, row] 0 1
                genesis =
                    okJson
                        []
                        ( jsonBytes
                            [ object
                                [ "networkmagic" .= case Reader.requestedNetwork readerRequest of Network n -> n
                                ]
                            ]
                        )
            forM_
                [ Nothing
                , Just Client.NoAnswerInTime
                , Just (Client.NoConnection "offline after the first page")
                ]
                $ \fault -> do
                    seen <- newIORef []
                    runtime <- newIORuntime nullTracer (const (pure ()))
                    let transport = Client.Transport $ \rawRequest -> do
                            modifyIORef' seen (<> [rawRequest])
                            pure $ case Client.rawCall rawRequest of
                                Wire.CallGenesis -> genesis
                                Wire.CallAssetUtxos | isNothing fault -> pageAnswer [row] 0 1
                                Wire.CallAssetUtxos | queryParam "offset" rawRequest == Just "0" -> firstPage
                                Wire.CallAssetUtxos -> maybe (okJson [] "[]") (Client.singleExchange . Left) fault
                                _ ->
                                    Client.singleExchange
                                        (Left (Client.NoRecording "unexpected read after partial answer"))
                        provider =
                            koiosProvider
                                runtime
                                (Reader.requestedNetwork readerRequest)
                                (pure (Left (BackendReadFailure "no time read")))
                                (Client.Koios (Client.ClientConfig 1 10) transport)
                    answer <-
                        acquire
                            provider
                            (Latest (Reader.requestedNetwork readerRequest))
                            ( \session -> Reader.readNeutralKeyFromSession session table readerRequest
                            )
                            >>= either (fail . show) pure
                    case fault of
                        Nothing ->
                            answer
                                `shouldBe` Reader.Active (fst pair, output & Out.datumTxOutL .~ NoDatum)
                        Just _ ->
                            answer `shouldSatisfy` \case
                                Reader.Unavailable Reader.ActiveOutputsRead (Reader.Failed why) -> Text.isInfixOf "CallAssetUtxos" why
                                _ -> False
                    map Client.rawCall <$> readIORef seen
                        `shouldReturn` ( if isNothing fault
                                            then [Wire.CallGenesis, Wire.CallAssetUtxos]
                                            else [Wire.CallGenesis, Wire.CallAssetUtxos, Wire.CallAssetUtxos]
                                       )
    it
        "reader live custody uses only the served network and the exact active asset, with measured work"
        $ do
            corpus <- readerRows
            let live =
                    [ (request, observed, expected)
                    | (_, request, observed, expected@Reader.Active{}) <- corpus
                    ]
            length live `shouldSatisfy` (> 1)
            forM_ live $ \(request, observed, expected) -> do
                table <-
                    either (fail . Text.unpack) pure $
                        parseContractTable $
                            LBS.toStrict $
                                encode $
                                    object
                                        [ "rows" .= ([] :: [Value])
                                        , "applications" .= maybe [] pure (Reader.observedRelease observed)
                                        ]
                pair@(_, output) <- case expected of
                    Reader.Active held -> pure held
                    _ -> fail "not an active corpus answer"
                let row = case outputRow pair of
                        Object fields -> Object
                            $ KM.insert
                                "address"
                                (String (Wire.renderAddress (output ^. Out.addrTxOutL)))
                            $ case output ^. Out.datumTxOutL of
                                Datum binary ->
                                    KM.insert
                                        "inline_datum"
                                        ( object
                                            [ "bytes"
                                                .= TE.decodeUtf8
                                                    ( B16.encode
                                                        (serialize' (eraProtVerHigh @ConwayEra) (binaryDataToData binary))
                                                    )
                                            ]
                                        )
                                        fields
                                _ -> fields
                        _ -> error "output row is not an object"
                    genesis =
                        okJson
                            []
                            ( jsonBytes
                                [ object
                                    [ "networkmagic" .= case Reader.requestedNetwork request of Network n -> n
                                    ]
                                ]
                            )
                    assetAnswer = pageAnswer [row] 0 20
                seen <- newIORef []
                events <- newIORef []
                runtime <-
                    newIORuntime
                        (Tracer (\event -> modifyIORef' events (<> [event])))
                        (const (pure ()))
                let transport = Client.Transport $ \raw -> do
                        modifyIORef' seen (<> [raw])
                        pure $ case Client.rawCall raw of
                            Wire.CallGenesis -> genesis
                            Wire.CallAssetUtxos -> assetAnswer
                            _ ->
                                Client.singleExchange
                                    (Left (Client.NoRecording "reader made an unnecessary read"))
                    client = Client.Koios (Client.ClientConfig 20 10) transport
                    provider =
                        koiosProvider
                            runtime
                            (Reader.requestedNetwork request)
                            (pure (Left (BackendReadFailure "reader needs no time source")))
                            client
                result <- acquire provider (Latest (Reader.requestedNetwork request)) $ \session -> do
                    answer <- Reader.readNeutralKeyFromSession session table request
                    pure (sessionId session, answer)
                (SessionId identity, answer) <- either (fail . show) pure result
                answer `shouldBe` expected
                calls <- readIORef seen
                map Client.rawCall calls
                    `shouldBe` [Wire.CallGenesis, Wire.CallAssetUtxos]
                (policy, _) <-
                    maybe
                        (fail "invalid corpus policy")
                        pure
                        (registryAsset (Reader.readerRegistry request))
                map Client.rawBody (drop 1 calls)
                    `shouldBe` [ Client.rawBody
                                    ( Client.rawRequest
                                        ( Wire.assetUtxosRequest
                                            [
                                                ( policy
                                                , activeTokenName
                                                    (Reader.readerRegistry request)
                                                    (Reader.readerKey request)
                                                )
                                            ]
                                        )
                                    )
                               ]
                summary <- sessionQueryWork identity <$> readIORef events
                totalWork summary
                    `shouldBe` Client.exchangeWork genesis <> Client.exchangeWork assetAnswer
                workCalls (totalWork summary) `shouldBe` 2
                workRows (totalWork summary) `shouldBe` 2
                Map.keys (perReadWork summary) `shouldBe` ["asset_utxos", "genesis"]
    policyHoldingsSpec
    it "keeps final answer size separate from all retry work" $ do
        source <- timeSource
        set <- recordedSet
        final <-
            Client.exchange
                (recordedTransport set)
                (Client.rawRequest Wire.tipRequest)
        let earlier = okJson [] "[{},{}]"
            combined =
                final
                    { Client.exchangeAttempts = 2
                    , Client.exchangeWork =
                        Client.exchangeWork earlier <> Client.exchangeWork final
                    }
            finalRows = case Client.exchangeResult final of
                Right response -> case decodeStrict' (Client.answerBody response) of
                    Just (Array rows) -> length rows
                    _ -> error "recorded tip is not an array"
                Left _ -> error "recorded tip has no answer"
            client =
                Client.Koios recordedConfig (Client.Transport (const (pure combined)))
        events <- newIORef []
        runtime <-
            newIORuntime
                (Tracer (\event -> modifyIORef' events (<> [event])))
                (const (pure ()))
        let provider = koiosProvider runtime (Network 1) (pure (Right source)) client
        result <- acquire provider (Latest (Network 1)) tipObservation
        case result of
            Right (Right _) -> pure ()
            Right (Left failure) -> expectationFailure (show failure)
            Left failure -> expectationFailure (show failure)
        observed <- readIORef events
        let queries = [q | Exchanged q <- observed, queryName q == "tip"]
        finalRows `shouldSatisfy` (> 0)
        map queryEnd queries `shouldBe` [Answered (Just finalRows)]
        map (fmap workRows . queryWork) queries
            `shouldBe` [Just (toInteger finalRows + 2)]
    it
        "publishes the bytes of an answer a read took and the status and size alone of one it refused"
        $ do
            source <- timeSource
            let published body =
                    exchangeResults . publicEvidence . providerEvents $
                        execState
                            ( acquire
                                ( koiosProvider
                                    stateRuntime
                                    (Network 1)
                                    (pure (Right source))
                                    ( Client.Koios
                                        recordedConfig
                                        (Client.Transport (const (pure (okJson [] body))))
                                    )
                                )
                                (Latest (Network 1))
                                servedNetwork
                            )
                            initialProviderState
            map (KM.member "bodyHex") (published "[{\"networkmagic\":\"42\"}]")
                `shouldBe` [True]
            let refused = published "[{\"networkmagic\":\"not a number\"}]"
            map (KM.member "bodyHex") refused `shouldBe` [False]
            map (KM.lookup "bodyOmitted") refused `shouldBe` [Just (Bool True)]
    it
        "publishes nothing of a read that never ended, whatever answers it took, and keeps the answers of the next read that did"
        $ do
            source <- timeSource
            let (parent, _, _) = dependentPair True
                statuses =
                    TE.encodeUtf8
                        ( "[{\"tx_hash\":\""
                            <> Wire.txIdHex (keyOf parent)
                            <> "\",\"num_confirmations\":3}]"
                        )
                transport raw = case Client.rawCall raw of
                    Wire.CallTxStatus -> pure (okJson [] statuses)
                    Wire.CallTxInfo -> throwIO (userError "the connection broke")
                    _ -> pure (okJson [] "[{\"networkmagic\":\"42\"}]")
            events <- newIORef []
            runtime <-
                newIORuntime
                    (Tracer (const (pure ())))
                    (\event -> modifyIORef' events (event :))
            let provider =
                    koiosProvider
                        runtime
                        (Network 1)
                        (pure (Right source))
                        (Client.Koios recordedConfig (Client.Transport transport))
            result <- acquire provider (Latest (Network 1)) $ \session -> do
                aborted <- raises (inclusion session [keyOf parent])
                served <- servedNetwork session
                pure (aborted, fmap value served)
            result `shouldBe` Right (True, Right (Network 42))
            published <-
                exchangeResults . publicEvidence . reverse <$> readIORef events
            map (KM.member "bodyHex") published `shouldBe` [False, True]
    it
        "reads the network even when local time material is unavailable, and refuses after release"
        $ do
            let client =
                    Client.Koios
                        recordedConfig
                        ( Client.Transport
                            (const (pure (okJson [] "[{\"networkmagic\":\"42\"}]")))
                        )
                provider =
                    koiosProvider
                        stateRuntime
                        (Network 1)
                        (pure (Left (BackendReadFailure "time source unavailable")))
                        client
                (result, closed) =
                    runState
                        ( acquire provider (Latest (Network 1)) $ \session -> do
                            actual <- servedNetwork session
                            pure (actual, servedNetwork session)
                        )
                        initialProviderState
            case result of
                Right (actual, afterRelease) -> do
                    fmap value actual `shouldBe` Right (Network 42)
                    let (released, final) = runState afterRelease closed
                    case released of
                        Left (ReleasedSession _) -> pure ()
                        _ -> expectationFailure "a released network read was not refused"
                    length [() | RawExchange{} <- providerEvents final] `shouldBe` 1
                Left failure -> expectationFailure (show failure)
    it
        "reads the served network from genesis rather than its configured network"
        $ do
            source <- timeSource
            let client =
                    Client.Koios
                        recordedConfig
                        ( Client.Transport
                            (const (pure (okJson [] "[{\"networkmagic\":\"42\"}]")))
                        )
                provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                (result, state) =
                    runState
                        ( acquire
                            provider
                            (Latest (Network 1))
                            (fmap (fmap value) . servedNetwork)
                        )
                        initialProviderState
            result `shouldBe` Right (Right (Network 42))
            [ Wire.callName (Client.rawCall request)
              | RawExchange _ request _ <- providerEvents state
              ]
                `shouldBe` ["genesis"]
    it
        "keeps failed, timed-out and malformed network answers as named read failures"
        $ do
            source <- timeSource
            forM_
                [ Client.singleExchange (Left Client.NoAnswerInTime)
                , Client.singleExchange (Left (Client.NoConnection "offline"))
                , okJson [] "[]"
                , okJson [] "[{}]"
                , okJson [] "[{\"networkmagic\":\"-1\"}]"
                , okJson [] "[{\"networkmagic\":\"4294967296\"}]"
                , okJson [] "[{\"networkmagic\":1.5}]"
                , okJson [] "[{\"networkmagic\":1},{\"networkmagic\":42}]"
                , okJson [] "[{"
                ]
                $ \response -> do
                    let client =
                            Client.Koios recordedConfig (Client.Transport (const (pure response)))
                        provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                        (result, _) =
                            runState
                                ( acquire
                                    provider
                                    (Latest (Network 1))
                                    (fmap (fmap value) . servedNetwork)
                                )
                                initialProviderState
                    case result of
                        Right (Left (BackendReadFailure reason)) -> reason `shouldSatisfy` Text.isInfixOf "CallGenesis"
                        _ ->
                            expectationFailure
                                ("network answer was not a named failure: " <> show result)
    it "counts every page of a provider read from its actual answers" $
        withSystemTempDirectory "provider-query-work" $ \directory -> do
            source <- timeSource
            events <- newIORef []
            let path = directory </> "phase.log"
                tracer = Tracer $ \event -> do
                    modifyIORef' events (<> [event])
                    traceWith (backendPhaseLog path) event
                (parent, _, output) = dependentPair True
                rows =
                    [ case outputRow (TxIn (keyOf parent) (TxIx index), output) of
                        Object fields ->
                            Object
                                (KM.insert "address" (String (Wire.renderAddress payer)) fields)
                        _ -> error "output row is not an object"
                    | index <- [0, 1, 2]
                    ]
                answer request =
                    pageAnswer
                        rows
                        (maybe 0 (read . Text.unpack) (queryParam "offset" request))
                        2
                client =
                    Client.Koios
                        (Client.ClientConfig 2 10)
                        (Client.Transport (pure . answer))
            runtime <- newIORuntime tracer (const (pure ()))
            let provider = koiosProvider runtime (Network 1) (pure (Right source)) client
            result <- acquire provider (Latest (Network 1)) $ \session ->
                fmap (fmap (length . value)) (outputs session (AtAddress payer))
            result `shouldBe` Right (Right 3)
            observed <- readIORef events
            let pages = [q | Exchanged q <- observed, queryName q == "address_utxos"]
            map queryEnd pages `shouldBe` [Answered (Just 2), Answered (Just 1)]
            logged <-
                mapM (either fail pure . eitherDecode' . LBS.fromStrict) . BS8.lines
                    =<< BS.readFile path
            let measured =
                    [ fields
                    | Object fields <- logged
                    , KM.lookup "query" fields == Just (String "address_utxos")
                    ]
                bodySize offset = case Client.exchangeResult (pageAnswer rows offset 2) of
                    Right response -> BS.length (Client.answerBody response)
                    Left _ -> error "page fixture has no answer"
            map (KM.lookup "bytes") measured
                `shouldBe` map (Just . toJSON . bodySize) [0, 2]
            map (KM.lookup "calls") measured
                `shouldBe` replicate 2 (Just (toJSON (1 :: Int)))
            let identities = [identity | q <- pages, Just identity <- [querySession q]]
            case identities of
                identity : _ -> do
                    let unrelated = [Exchanged q{querySession = Just "another-session"} | q <- pages]
                        summary = sessionQueryWork identity (observed <> unrelated)
                    workCalls (totalWork summary) `shouldBe` 2
                    workRows (totalWork summary) `shouldBe` 3
                    workBytes (totalWork summary)
                        `shouldBe` toInteger (sum (map bodySize [0, 2]))
                    Map.keys (perReadWork summary) `shouldBe` ["address_utxos"]
                    totalWork summary `shouldBe` fold (perReadWork summary)
                [] -> expectationFailure "paged exchanges have no session identity"
    it "names an unknown transaction as the missing requested output" $ do
        source <- timeSource
        let (target, _, _) = dependentPair True
            reference = TxIn (keyOf target) (TxIx 0)
            client =
                Client.Koios
                    recordedConfig
                    (Client.Transport (const (pure (okJson [] "[]"))))
            provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
            (result, state) =
                runState
                    ( acquire
                        provider
                        (Latest (Network 1))
                        (\session -> fmap (fmap value) (outputs session (AtTxIn reference)))
                    )
                    initialProviderState
        persist
            "unknown-transaction-output"
            ( object
                [ "result" .= show result
                , "requested" .= show reference
                , "events" .= map eventJson (providerEvents state)
                ]
            )
        result `shouldBe` Right (Left (MissingOutput reference))
        Set.null (openSessions state) `shouldBe` True
        [ Client.rawCall request
          | RawExchange _ request _ <- providerEvents state
          ]
            `shouldBe` [Wire.CallTxInfo]
    it
        "reads where each named transaction sits on the chain, from the recorded service"
        $ do
            source <- timeSource
            set <- recordedSet
            (foundHash, absentHash, expected) <- recordedInclusionExpectation set
            let provider =
                    koiosProvider
                        stateRuntime
                        (Network 1)
                        (pure (Right source))
                        (Client.Koios recordedConfig (recordedTransport set))
                inclusionAsked = [txIdOfHex foundHash, txIdOfHex absentHash]
                (result, state) =
                    runState
                        ( acquire
                            provider
                            (Latest (Network 1))
                            (\session -> fmap (fmap value) (inclusion session inclusionAsked))
                        )
                        initialProviderState
            persist
                "recorded-inclusion"
                ( object
                    [ "result" .= show result
                    , "events" .= map eventJson (providerEvents state)
                    ]
                )
            result `shouldBe` Right (Right expected)
            Set.null (openSessions state) `shouldBe` True
            [ Client.rawCall request
              | RawExchange _ request _ <- providerEvents state
              ]
                `shouldSatisfy` ( \calls -> Wire.CallTxStatus `elem` calls && Wire.CallTxInfo `elem` calls
                                )

    it
        "publishes the bytes of every answer a complete history read took, page by page"
        $ do
            source <- timeSource
            let (parent, child, output) = dependentPair True
                p = keyOf parent
                r = keyOf child
                client =
                    synthetic [(parent, []), (child, [(TxIn p (TxIx 0), output)])] [r, p]
                (result, state) = runHistory source client
                published = exchangeResults (publicEvidence (providerEvents state))
            result `shouldSatisfy` either (const False) (not . null)
            length published
                `shouldBe` length [() | RawExchange{} <- providerEvents state]
            published `shouldSatisfy` (not . null)
            published `shouldSatisfy` all (KM.member "bodyHex")

    it
        "orders a complete block by asset spends across a page despite opposite hash order"
        $ do
            source <- timeSource
            let (parent, child, output) = dependentPair True
                p = keyOf parent
                r = keyOf child
                client =
                    synthetic [(parent, []), (child, [(TxIn p (TxIx 0), output)])] [r, p]
                (result, state) = runHistory source client
            persist
                "cross-page-spend-order"
                ( object
                    [ "result" .= show result
                    , "producer_order" .= map Wire.txIdHex [p, r]
                    , "events" .= map eventJson (providerEvents state)
                    ]
                )
            Wire.txIdHex r `shouldSatisfy` (< Wire.txIdHex p)
            result `shouldBe` Right [p, r]
            length
                [ ()
                | RawExchange _ request _ <- providerEvents state
                , Client.rawCall request == Wire.CallAssetTxs
                ]
                `shouldBe` 2
            Set.null (openSessions state) `shouldBe` True

    it
        "keeps same-block non-asset funding outside the dependency listing and never fetches its creator"
        $ do
            source <- timeSource
            let (funding, child, output) = dependentPair False
                f = keyOf funding
                r = keyOf child
                client = synthetic [(funding, []), (child, [(TxIn f (TxIx 0), output)])] [r]
                (result, state) = runHistory source client
                infoRequests =
                    [ asked request
                    | RawExchange _ request _ <- providerEvents state
                    , Client.rawCall request == Wire.CallTxInfo
                    ]
            persist
                "unrelated-funding"
                ( object
                    [ "result" .= show result
                    , "funding_creator" .= Wire.txIdHex f
                    , "listed_transaction" .= Wire.txIdHex r
                    , "events" .= map eventJson (providerEvents state)
                    ]
                )
            result `shouldBe` Right [r]
            infoRequests `shouldBe` [[Wire.txIdHex r]]

    it
        "refuses a same-block asset-carrying parent omitted from the complete listing by name"
        $ do
            source <- timeSource
            let (parent, child, output) = dependentPair True
                p = keyOf parent
                r = keyOf child
                client = synthetic [(parent, []), (child, [(TxIn p (TxIx 0), output)])] [r]
                (result, state) = runHistory source client
            persist
                "missing-asset-parent"
                ( object
                    [ "result" .= show result
                    , "omitted_parent" .= Wire.txIdHex p
                    , "events" .= map eventJson (providerEvents state)
                    ]
                )
            result `shouldBe` Left (MissingInBlockParent r p)

    describe "complete history reconstruction refusals" $ do
        it
            "retains full CBOR, resolved normal and reference inputs, outputs and validity"
            $ do
                source <- timeSource
                let (parent, child, output) = dependentPair True
                    (funding, _, referenceOutput) = dependentPair False
                    normal = (TxIn (keyOf parent) (TxIx 0), output)
                    reference = (TxIn (keyOf funding) (TxIx 0), referenceOutput)
                    readingChild =
                        child
                            & bodyTxL . referenceInputsTxBodyL .~ Set.singleton (fst reference)
                    r = keyOf readingChild
                    client =
                        amendHistory
                            Wire.CallTxInfo
                            (map (amendRow r "reference_inputs" (toJSON [outputRow reference])))
                            (synthetic [(parent, []), (readingChild, [normal])] [keyOf parent, r])
                    provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                    action = acquire provider (Latest (Network 1)) $ \session ->
                        history session asset (HistoryRange Nothing Nothing) >>= \case
                            Left failure -> pure (Left failure)
                            Right stream -> fmap (fmap (fmap fst)) (nextBlock stream)
                    (result, state) = runState action initialProviderState
                persist "complete-history-material" $
                    object
                        ["events" .= map eventJson (providerEvents state)]
                block <- case result of
                    Right (Right (Just block)) -> pure block
                    _ -> fail "complete history block did not reach the consumer"
                let material = NE.last (blockTransactions block)
                    expectedBytes = serialize' (eraProtVerHigh @ConwayEra) readingChild
                    expectedOutputs =
                        zipWith
                            (\index out -> (TxIn r (TxIx index), out))
                            [0 ..]
                            (toList (readingChild ^. bodyTxL . outputsTxBodyL))
                historicalId material `shouldBe` r
                historicalCbor material `shouldBe` expectedBytes
                historicalTx material `shouldBe` readingChild
                spentOutputs material `shouldBe` [normal]
                referenceOutputs material `shouldBe` [reference]
                createdOutputs material `shouldBe` expectedOutputs
                scriptValid material `shouldBe` True

        it
            "retains script-invalid material while excluding its attempted inputs from double-spend accounting"
            $ do
                source <- timeSource
                let (parent, child, output) = dependentPair True
                    failed =
                        (child & bodyTxL . feeTxBodyL .~ Coin 17)
                            & isValidTxL .~ IsValid False
                    reference = TxIn (keyOf parent) (TxIx 0)
                    (result, state) =
                        runHistory source $
                            synthetic
                                [ (parent, [])
                                , (child, [(reference, output)])
                                , (failed, [(reference, output)])
                                ]
                                [keyOf parent, keyOf child, keyOf failed]
                retainHistory "script-invalid-spend-exclusion" result state
                fmap Set.fromList result
                    `shouldBe` Right (Set.fromList [keyOf parent, keyOf child, keyOf failed])

        it "names a selected-asset dependency cycle before fetching bodies" $ do
            source <- timeSource
            let (parent, child, output) = dependentPair True
                p = keyOf parent
                r = keyOf child
                client =
                    amendHistory
                        Wire.CallTxInfo
                        ( map
                            (amendRow p "inputs" (toJSON [outputRow (TxIn r (TxIx 0), output)]))
                        )
                        (synthetic [(parent, []), (child, [(TxIn p (TxIx 0), output)])] [p, r])
                (result, state) = runHistory source client
            retainHistory "dependency-cycle" result state
            case result of
                Left (HistoryDependencyCycle members) ->
                    Set.fromList (NE.toList members) `shouldBe` Set.fromList [p, r]
                _ ->
                    expectationFailure
                        "cyclic raw dependency graph did not refuse by name"
            [ ()
              | RawExchange _ request _ <- providerEvents state
              , Client.rawCall request == Wire.CallTxCbor
              ]
                `shouldBe` []

        it
            "names a double spend within a complete block and across block continuations"
            $ do
                source <- timeSource
                let (parent, child, output) = dependentPair True
                    other = child & bodyTxL . feeTxBodyL .~ Coin 17
                    reference = TxIn (keyOf parent) (TxIx 0)
                    run heights =
                        runHistory source $
                            syntheticAt
                                heights
                                [ (parent, [])
                                , (child, [(reference, output)])
                                , (other, [(reference, output)])
                                ]
                                [keyOf parent, keyOf child, keyOf other]
                forM_ [("in-block", [20, 20, 20]), ("across-blocks", [20, 21, 22])] $ \(name, heights) -> do
                    let (result, state) = run heights
                    retainHistory ("duplicate-spend-" <> name) result state
                    result `shouldBe` Left (DuplicateSpend reference)

        it
            "validates an earlier asset parent without adding it to a requested block"
            $ do
                source <- timeSource
                let (parent, child, output) = dependentPair True
                    p = keyOf parent
                    r = keyOf child
                    client =
                        syntheticAt
                            [19, 20]
                            [(parent, []), (child, [(TxIn p (TxIx 0), output)])]
                            [r]
                    (result, state) = runHistory source client
                retainHistory "earlier-asset-parent" result state
                result `shouldBe` Right [r]
                [ asked request
                  | RawExchange _ request _ <- providerEvents state
                  , Client.rawCall request == Wire.CallTxCbor
                  ]
                    `shouldBe` [[Wire.txIdHex p], [Wire.txIdHex r]]

        it
            "refuses an earlier parent whose resolved asset bytes differ from its body"
            $ do
                source <- timeSource
                let (parent, child, output) = dependentPair True
                    changed =
                        output
                            & valueTxOutL
                                .~ MaryValue
                                    (Coin 1)
                                    (MultiAsset (Map.singleton (fst asset) (Map.singleton (snd asset) 1)))
                    p = keyOf parent
                    r = keyOf child
                    (result, state) =
                        runHistory source $
                            syntheticAt
                                [19, 20]
                                [(parent, []), (child, [(TxIn p (TxIx 0), changed)])]
                                [r]
                retainHistory "earlier-parent-bytes" result state
                result
                    `shouldBe` Left (HistoryMaterialMismatch r "resolved earlier asset output")

        it
            "refuses conflicting resolved in-block bytes after validating both bodies"
            $ do
                source <- timeSource
                let (parent, child, output) = dependentPair True
                    changed =
                        output
                            & valueTxOutL
                                .~ MaryValue
                                    (Coin 1)
                                    (MultiAsset (Map.singleton (fst asset) (Map.singleton (snd asset) 1)))
                    p = keyOf parent
                    r = keyOf child
                    (result, state) =
                        runHistory source $
                            synthetic [(parent, []), (child, [(TxIn p (TxIx 0), changed)])] [p, r]
                retainHistory "in-block-resolved-bytes" result state
                result
                    `shouldBe` Left (HistoryMaterialMismatch r "resolved in-block output")

        it
            "refuses each inconsistent transaction material field by its identity"
            $ do
                source <- timeSource
                let (parent, child, output) = dependentPair True
                    p = keyOf parent
                    r = keyOf child
                    original =
                        synthetic [(parent, []), (child, [(TxIn p (TxIx 0), output)])] [p, r]
                    corruptions =
                        [ ("script-validity", "valid_contract", Bool False, "script validity")
                        ,
                            ( "spent-references"
                            , "inputs"
                            , toJSON ([] :: [Value])
                            , "spent input references"
                            )
                        ,
                            ( "reference-references"
                            , "reference_inputs"
                            , toJSON [outputRow (TxIn p (TxIx 0), output)]
                            , "reference input references"
                            )
                        ,
                            ( "produced-outputs"
                            , "outputs"
                            , toJSON ([] :: [Value])
                            , "produced outputs"
                            )
                        ,
                            ( "height"
                            , "block_height"
                            , toJSON (21 :: Int)
                            , "listing and transaction heights disagree"
                            )
                        ]
                forM_ corruptions $ \(name, field, changed, message) -> do
                    let client =
                            amendHistory Wire.CallTxInfo (map (amendRow r field changed)) original
                        (result, state) = runHistory source client
                    retainHistory ("material-" <> name) result state
                    result `shouldBe` Left (HistoryMaterialMismatch r message)

        it
            "requires the requested complete CBOR rather than accepting missing material"
            $ do
                source <- timeSource
                let (parent, _, _) = dependentPair True
                    p = keyOf parent
                    client =
                        amendHistory Wire.CallTxCbor (const []) (synthetic [(parent, [])] [p])
                    (result, state) = runHistory source client
                retainHistory "missing-cbor" result state
                case result of
                    Left (HistoryReadFailure (BackendReadFailure reason)) -> do
                        reason `shouldSatisfy` Text.isInfixOf "UnknownTransaction"
                        reason `shouldSatisfy` Text.isInfixOf (Text.pack (show p))
                    _ ->
                        expectationFailure
                            "absent complete CBOR did not preserve the named client refusal"

        it
            "keeps later block material deferred and applies inclusive height bounds"
            $ do
                source <- timeSource
                let (parent, child, output) = dependentPair True
                    p = keyOf parent
                    r = keyOf child
                    client =
                        syntheticAt
                            [19, 20]
                            [(parent, []), (child, [(TxIn p (TxIx 0), output)])]
                            [p, r]
                    provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                    firstOnly = acquire provider (Latest (Network 1)) $ \session ->
                        history session asset (HistoryRange Nothing Nothing) >>= \case
                            Left failure -> pure (Left failure)
                            Right stream ->
                                nextBlock stream >>= \case
                                    Left failure -> pure (Left failure)
                                    Right Nothing -> pure (Right [])
                                    Right (Just (block, _)) ->
                                        pure (Right (map historicalId (NE.toList (blockTransactions block))))
                    (first, state) = runState firstOnly initialProviderState
                    (ranged, rangeState) = runHistoryRange source client (HistoryRange (Just 20) (Just 20))
                persist "deferred-block-material" $
                    object
                        [ "result" .= show first
                        , "events" .= map eventJson (providerEvents state)
                        ]
                retainHistory "inclusive-history-range" ranged rangeState
                first `shouldBe` Right (Right [p])
                [ asked request
                  | RawExchange _ request _ <- providerEvents state
                  , Client.rawCall request == Wire.CallTxCbor
                  ]
                    `shouldBe` [[Wire.txIdHex p]]
                ranged `shouldBe` Right [r]

    it
        "discovers actual consumed facts and their verdicts through one generic pure acquisition"
        $ do
            source <- timeSource
            set <- recordedSet
            let (parent, child, output) = dependentPair True
                p = keyOf parent
                r = keyOf child
                fixtureClient =
                    synthetic [(parent, []), (child, [(TxIn p (TxIx 0), output)])] [p, r]
                scripted = Client.Transport $ \request -> case Client.rawCall request of
                    Wire.CallTip -> Client.exchange (recordedTransport set) request
                    Wire.CallCliProtocolParams -> Client.exchange (recordedTransport set) request
                    Wire.CallAddressUtxos ->
                        pure $
                            pageAnswer [addressRow (TxIn p (TxIx 0), output)] (offsetOf request) 1
                    Wire.CallAssetUtxos ->
                        pure $
                            pageAnswer [addressRow (TxIn p (TxIx 0), output)] (offsetOf request) 1
                    Wire.CallAccountInfo ->
                        pure $
                            okJson [] $
                                jsonBytes
                                    [ object
                                        [ "stake_address"
                                            .= Wire.renderRewardAccount
                                                ( AccountAddress
                                                    Ledger.Testnet
                                                    (AccountId (ScriptHashObj (scriptHashOfByte 11)))
                                                )
                                        , "status" .= ("registered" :: Text)
                                        ]
                                    ]
                    _ -> Client.exchange (Client.koiosTransport fixtureClient) request
                addressRow pair = case outputRow pair of
                    Object fields ->
                        Object
                            (KM.insert "address" (String (Wire.renderAddress payer)) fields)
                    _ -> error "synthetic output is not a JSON row"
                offsetOf request = maybe 0 (read . Text.unpack) (queryParam "offset" request)
                runtime =
                    stateRuntimeIn
                        fst
                        (\providerState (_, observations) -> (providerState, observations))
                sink fact =
                    modify'
                        ( \(providerState, observations) -> (providerState, observations <> [fact])
                        )
                provider =
                    observeProvider unverifiedVerifier sink $
                        koiosProvider
                            runtime
                            (Network 1)
                            (pure (Right source))
                            (Client.Koios (Client.ClientConfig 1 20) scripted)
                action = acquire provider (Latest (Network 1)) $ \session -> do
                    queries <-
                        traverse
                            (fmap (fmap value) . outputs session)
                            [ AtAddress payer
                            , HoldingAsset asset
                            , AtTxIn (TxIn p (TxIx 0))
                            , AnyOf (AtAddress payer NE.:| [HoldingAsset asset])
                            , AllOf (AtAddress payer NE.:| [AtTxIn (TxIn p (TxIx 0))])
                            ]
                    pp <- fmap void (protocolParameters session)
                    observedTip <- fmap void (tipObservation session)
                    time <- fmap void (networkTime session)
                    registration <-
                        fmap (fmap value) (scriptRegistered session (scriptHashOfByte 11))
                    historyResult <-
                        history session asset (HistoryRange Nothing Nothing) >>= \case
                            Left failure -> pure (Left failure)
                            Right stream ->
                                nextBlock stream >>= \case
                                    Left failure -> pure (Left failure)
                                    Right Nothing -> pure (Right [])
                                    Right (Just (block, rest)) -> do
                                        end <- nextBlock rest
                                        pure $ case end of
                                            Left failure -> Left failure
                                            Right Nothing -> Right (map historicalId (NE.toList (blockTransactions block)))
                                            Right (Just _) -> error "unexpected second block"
                    pure (queries, pp, observedTip, time, registration, historyResult)
                (result, (state, facts)) = runState action (initialProviderState, [])
            persist "consumed-facts-pure" $
                object
                    [ "result" .= show result
                    , "raw_events" .= map eventJson (providerEvents state)
                    , "facts" .= facts
                    ]
            result
                `shouldBe` Right
                    ( replicate 5 (Right [(TxIn p (TxIx 0), output)])
                    , Right ()
                    , Right ()
                    , Right ()
                    , Right True
                    , Right [p, r]
                    )
            length facts `shouldBe` 11
            map factVerdict facts `shouldBe` replicate 11 "Unverified"
            map factReason facts
                `shouldBe` replicate 11 (Just "NoVerifierConfigured")
            map factWitnessPresent facts `shouldBe` replicate 11 False
            map factBinding facts `shouldBe` replicate 11 Unbound
            Set.size (Set.fromList (map factSession facts)) `shouldBe` 1
            nextSessionNumber state `shouldBe` 1
            Set.null (openSessions state) `shouldBe` True

    it
        "pins one explicit source per acquisition and keeps later sources out of an earlier session"
        $ do
            TimeSource manifest genesis eras <- timeSource
            set <- recordedSet
            let runtime =
                    stateRuntimeIn
                        fst
                        (\providerState (_, sourceCount) -> (providerState, sourceCount))
                loader = do
                    number <- gets snd
                    modify'
                        (\(providerState, sourceCount) -> (providerState, sourceCount + 1))
                    pure
                        ( Right
                            ( TimeSource
                                manifest{timeSourceIdentity = Text.pack (show number)}
                                genesis
                                eras
                            )
                        )
                provider =
                    koiosProvider
                        runtime
                        (Network 1)
                        loader
                        (Client.Koios recordedConfig (recordedTransport set))
                readTimes session =
                    traverse
                        (const (fmap (fmap (networkMagic . value)) (networkTime session)))
                        [1 .. 3 :: Int]
                action = do
                    wrong <- acquire provider (Latest (Network 42)) (const (pure ()))
                    point <-
                        acquire provider (AtPoint (Network 1) Genesis) (const (pure ()))
                    first <- acquire provider (Latest (Network 1)) readTimes
                    second <- acquire provider (Latest (Network 1)) readTimes
                    pure (wrong, point, first, second)
                (result, (state, count)) = runState action (initialProviderState, 0 :: Int)
            persist "per-acquisition-pinned-time" $
                object
                    [ "result" .= show result
                    , "source_loads" .= count
                    , "events" .= map eventJson (providerEvents state)
                    ]
            result
                `shouldBe` ( Left (WrongNetwork (Network 1) (Network 42))
                           , Left (PointNotSupported Genesis)
                           , Right (replicate 3 (Right 1))
                           , Right (replicate 3 (Right 1))
                           )
            count `shouldBe` 2
            [ timeSourceIdentity actual
              | RawTime _ (TimeSource actual _ _) <- providerEvents state
              ]
                `shouldBe` ["0", "1"]
            Set.null (openSessions state) `shouldBe` True

    it
        "preserves an unreadable pinned source as a named time refusal and guards it after release"
        $ do
            let failure = BackendReadFailure "public pinned source is unreadable"
                client =
                    Client.Koios
                        recordedConfig
                        ( Client.Transport
                            ( const
                                (pure (Client.singleExchange (Left (Client.NoRecording "unused"))))
                            )
                        )
                provider = koiosProvider stateRuntime (Network 1) (pure (Left failure)) client
                action = do
                    acquired <- acquire provider (Latest (Network 1)) $ \session -> do
                        during <- fmap void (networkTime session)
                        pure (session, during)
                    case acquired of
                        Left refused -> pure (Left refused)
                        Right (session, during) -> do
                            releasedResult <- fmap void (networkTime session)
                            pure (Right (sessionId session, during, releasedResult))
                (result, state) = runState action initialProviderState
            persist "pinned-source-refusal" $
                object
                    [ "result" .= show result
                    , "events" .= map eventJson (providerEvents state)
                    ]
            case result of
                Right (identity, during, releasedResult) -> do
                    during `shouldBe` Left failure
                    releasedResult `shouldBe` Left (ReleasedSession identity)
                _ ->
                    expectationFailure
                        "source failure changed the acquisition or read refusal"
            [f | RawTimeFailure _ f <- providerEvents state] `shouldBe` [failure]
            [() | RawExchange{} <- providerEvents state] `shouldBe` []

    it
        "loads the reviewed packaged time bytes and requires an explicit private network source"
        $ do
            TimeSource expectedManifest expectedGenesis expectedEras <- timeSource
            actual <- loadPinnedSource 1 Nothing >>= requireRight
            let TimeSource manifest genesis eras = actual
            manifest `shouldBe` expectedManifest
            genesis `shouldBe` expectedGenesis
            eras `shouldBe` expectedEras
            absent <- loadPinnedSource 42 Nothing
            void absent
                `shouldBe` Left (NetworkTimeRefusal (UnknownTimeNetwork 42))

    it
        "names a pinned source that cannot be read by the class of its failure, never by a path or a file's content"
        $ withSystemTempDirectory "time-source"
        $ \directory -> do
            missing <- loadPinnedSource 42 (Just (directory </> "absent"))
            void missing
                `shouldBe` Left (BackendReadFailure "time source unreadable: does not exist")
            let garbled = directory </> "garbled"
            createDirectoryIfMissing True garbled
            forM_
                ["time-manifest.json", "shelley-genesis.json", "era-history.cbor"]
                $ \name ->
                    BS.writeFile
                        (garbled </> name)
                        "SYNTHETIC-MANIFEST-d57a30 is no document"
            unreadable <- loadPinnedSource 42 (Just garbled)
            void unreadable
                `shouldBe` Left (NetworkTimeRefusal (TimeSourceMismatch "time manifest"))

    it
        "leaves the facts, the trace and the refusal of a time source that cannot be read no path of the machine"
        $ withSystemTempDirectory "time-source"
        $ \directory -> do
            let marker = "SYNTHETIC-PATH-MARKER-5b21e0"
                missing = directory </> marker
            caps <-
                newCapabilities
                    nullTracer
                    ProviderSettings
                        { providerUrl = "http://127.0.0.1:1/api/v1"
                        , providerMagic = 1
                        , providerTokenFile = Nothing
                        , providerTimeDirectory = Just missing
                        }
            let (network, provider) = capReads caps
            result <-
                acquire provider (Latest network) (fmap void . networkTime)
            facts <- capFacts caps
            trace <- capTrace caps
            case result of
                Right (Left (BackendReadFailure reason)) ->
                    reason `shouldBe` "time source unreadable: does not exist"
                _ -> expectationFailure "the unreadable source was not refused by name"
            facts `shouldSatisfy` (not . null)
            forM_
                [show result, show facts, show (encode trace), show (encode facts)]
                $ \public ->
                    public `shouldNotSatisfy` isInfixOf marker
    it
        "uses the same constructor in pure State, refuses released reads and binds raw time and parameters"
        $ do
            source <- timeSource
            set <- recordedSet
            let provider =
                    koiosProvider
                        stateRuntime
                        (Network 1)
                        (pure (Right source))
                        (Client.Koios recordedConfig (recordedTransport set))
                action = do
                    escaped <- acquire provider (Latest (Network 1)) $ \session -> do
                        sessionBinding session `seq` pure ()
                        void (protocolParameters session)
                        void (tipObservation session)
                        void (networkTime session)
                        pure session
                    case escaped of
                        Left failure -> pure (Left failure, Nothing)
                        Right session -> do
                            readAfter <- tipObservation session
                            pure (Right (), Just (void readAfter))
                (result, state) = runState action initialProviderState
            persist
                "pure-state-lifecycle"
                ( object
                    [ "result" .= show result
                    , "open_sessions" .= Set.size (openSessions state)
                    , "events" .= map eventJson (providerEvents state)
                    ]
                )
            fst result `shouldBe` Right ()
            case snd result of
                Just (Left (ReleasedSession _)) -> pure ()
                _ -> expectationFailure "released read did not refuse"
            length [() | RawExchange{} <- providerEvents state] `shouldBe` 2
            length [() | RawTime _ _ <- providerEvents state] `shouldBe` 1
            Set.null (openSessions state) `shouldBe` True

    it "preserves exact output identity in every pure query form" $ do
        source <- timeSource
        let (parent, _, tokenOutput) = dependentPair True
            (funding, _, plainOutput) = dependentPair False
            token = (TxIn (keyOf parent) (TxIx 0), tokenOutput)
            plain = (TxIn (keyOf funding) (TxIx 0), plainOutput)
            client = outputClient [token, plain] [token] [parent, funding]
            provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
            address = AtAddress payer
            holding = HoldingAsset asset
            reference = AtTxIn (fst token)
            queries =
                [ address
                , holding
                , reference
                , AnyOf (address NE.:| [holding, reference])
                , AllOf (address NE.:| [holding, reference])
                ]
            (result, state) =
                runState
                    ( acquire provider (Latest (Network 1)) $ \session -> traverse (fmap (fmap value) . outputs session) queries
                    )
                    initialProviderState
        persist
            "pure-exact-queries"
            ( object
                [ "result" .= show result
                , "events" .= map eventJson (providerEvents state)
                ]
            )
        result
            `shouldBe` Right
                ( map
                    Right
                    [ sortOn fst [token, plain]
                    , [token]
                    , [token]
                    , sortOn fst [token, plain]
                    , [token]
                    ]
                )
        Set.null (openSessions state) `shouldBe` True

    it
        "refuses an asset_utxos row that does not hold the asked asset, naming the call and the output"
        $ do
            source <- timeSource
            let (parent, _, tokenOutput) = dependentPair True
                (funding, _, plainOutput) = dependentPair False
                token = (TxIn (keyOf parent) (TxIx 0), tokenOutput)
                plain = (TxIn (keyOf funding) (TxIx 0), plainOutput)
                client = outputClient [token] [token, plain] [parent, funding]
                provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                plainReference = Wire.txIdHex (keyOf funding) <> "#0"
                (result, state) =
                    runState
                        ( acquire provider (Latest (Network 1)) $ \session ->
                            traverse
                                (fmap (fmap value) . outputs session)
                                [ HoldingAsset asset
                                , AnyOf (HoldingAsset asset NE.:| [AtAddress payer])
                                ]
                        )
                        initialProviderState
            case result of
                Right
                    [Left (BackendReadFailure direct), Left (BackendReadFailure composed)] ->
                        forM_ [direct, composed] $ \reason -> do
                            reason `shouldSatisfy` Text.isInfixOf "asset_utxos"
                            reason `shouldSatisfy` Text.isInfixOf plainReference
                other -> expectationFailure ("not refused by name: " <> show other)
            Set.null (openSessions state) `shouldBe` True

    it
        "returns rows that hold the asked asset unchanged, whatever else of its policy they hold"
        $ do
            source <- timeSource
            let (parent, _, tokenOutput) = dependentPair True
                sibling = AssetName "sibling"
                both =
                    tokenOutput
                        & valueTxOutL
                            .~ MaryValue
                                (Coin 2_000_000)
                                ( MultiAsset
                                    ( Map.singleton
                                        (fst asset)
                                        (Map.fromList [(snd asset, 1), (sibling, 7)])
                                    )
                                )
                held = (TxIn (keyOf parent) (TxIx 0), both)
                client = outputClient [held] [held] [parent]
                provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                (result, _) =
                    runState
                        ( acquire provider (Latest (Network 1)) $ \session ->
                            fmap (fmap value) (outputs session (HoldingAsset asset))
                        )
                        initialProviderState
            result `shouldBe` Right (Right [held])

    it
        "a refusal of the asset read reaches the state read as a provider failure, not an empty registry"
        $ do
            source <- timeSource
            let (parent, _, tokenOutput) = dependentPair True
                (funding, _, plainOutput) = dependentPair False
                token = (TxIn (keyOf parent) (TxIx 0), tokenOutput)
                plain = (TxIn (keyOf funding) (TxIx 0), plainOutput)
                client = outputClient [token] [token, plain] [parent, funding]
                provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                (result, _) =
                    runState
                        (acquire provider (Latest (Network 1)) (findStateOutput asset))
                        initialProviderState
            case result of
                Right (Left (IdentityUnreadable (BackendReadFailure _))) -> pure ()
                other -> expectationFailure ("not a provider read failure: " <> show other)

    forM_
        [
            ( "a sibling asset name under the asked policy"
            , [(fst asset, [(AssetName "sibling", 1)])]
            )
        , ("the asked name at quantity zero", [(fst asset, [(snd asset, 0)])])
        ,
            ( "the asked name under another policy"
            , [(PolicyID (scriptHashOfByte 12), [(snd asset, 1)])]
            )
        ,
            ( "another asset beside none of the asked one"
            , [(PolicyID (scriptHashOfByte 13), [(AssetName "other", 5)])]
            )
        ]
        $ \(what, held) -> it ("refuses a row holding " <> what) $ do
            source <- timeSource
            let (parent, _, tokenOutput) = dependentPair True
                (funding, _, plainOutput) = dependentPair False
                offender =
                    plainOutput
                        & valueTxOutL
                            .~ MaryValue
                                (Coin 2_000_000)
                                (MultiAsset (Map.fromList [(p, Map.fromList ns) | (p, ns) <- held]))
                token = (TxIn (keyOf parent) (TxIx 0), tokenOutput)
                bad = (TxIn (keyOf funding) (TxIx 0), offender)
                client = outputClient [token] [token, bad] [parent, funding]
                provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                (result, _) =
                    runState
                        ( acquire
                            provider
                            (Latest (Network 1))
                            (\session -> fmap (fmap value) (outputs session (HoldingAsset asset)))
                        )
                        initialProviderState
            case result of
                Right (Left (BackendReadFailure reason)) -> do
                    reason `shouldSatisfy` Text.isInfixOf "asset_utxos"
                    reason
                        `shouldSatisfy` Text.isInfixOf (Wire.txIdHex (keyOf funding) <> "#0")
                other -> expectationFailure ("not refused by name: " <> show other)

    describe "the state read over the loopback Koios server" $ do
        let genuineState =
                OnChainTokenState
                    { stateRoot = OnChainRoot "state-root-32-bytes"
                    , stateMaxFee = 2000000
                    , stateProcessTime = 300000
                    , stateRetractTime = 600000
                    , stateAppPolicy = BuiltinByteString "app-policy-bytes"
                    , stateActivePolicy = BuiltinByteString "active-policy-bytes"
                    }
            stateAddress =
                Addr
                    Ledger.Testnet
                    (ScriptHashObj (let PolicyID hash = fst asset in hash))
                    StakeRefNull
            heldToken =
                MaryValue
                    (Coin 2_000_000)
                    (MultiAsset (Map.singleton (fst asset) (Map.singleton (snd asset) 1)))
            stateOutput =
                mkBasicTxOut stateAddress heldToken
                    & Out.datumTxOutL .~ mkInlineDatum (toPlcData (StateDatum genuineState))
            stateReference =
                TxIn
                    (keyOf (let (parent, _, _) = dependentPair True in parent))
                    (TxIx 0)
            servedRow pair@(_, output) = case outputRow pair of
                Object fields ->
                    Object
                        $ KM.insert
                            "address"
                            (String (Wire.renderAddress (output ^. Out.addrTxOutL)))
                        $ case output ^. Out.datumTxOutL of
                            Datum binary ->
                                KM.insert
                                    "inline_datum"
                                    ( object
                                        [ "bytes"
                                            .= TE.decodeUtf8
                                                ( B16.encode
                                                    (serialize' (eraProtVerHigh @ConwayEra) (binaryDataToData binary))
                                                )
                                        ]
                                    )
                                    fields
                            _ -> fields
                _ -> error "output row is not an object"
            withQuantity quantity = \case
                Object fields ->
                    Object
                        ( KM.insert
                            "asset_list"
                            ( toJSON
                                [ object
                                    [ "policy_id" .= Wire.policyHex (fst asset)
                                    , "asset_name" .= Wire.assetNameHex (snd asset)
                                    , "quantity" .= (quantity :: Text)
                                    ]
                                ]
                            )
                            fields
                        )
                other -> other
            readOver rows = do
                source <- timeSource
                let scene seen _ = case seenPath seen of
                        "/genesis" -> respond 200 [] (jsonBytes [object ["networkmagic" .= (1 :: Int)]])
                        "/asset_utxos" -> case pageAnswer rows 0 20 of
                            Client.Exchange _ (Right a) _ -> respond 200 (Client.answerHeaders a) (Client.answerBody a)
                            _ -> respond 500 [] "no answer"
                        _ -> respond 404 [] "none"
                withFakeKoios scene $ \url _ -> do
                    transport <- newHttpTransport (defaultHttpConfig url) >>= requireRight
                    runtime <- newIORuntime nullTracer (const (pure ()))
                    facts <- newIORef []
                    let provider =
                            observeProvider
                                unverifiedVerifier
                                (\fact -> modifyIORef' facts (<> [fact]))
                                $ koiosProvider
                                    runtime
                                    (Network 1)
                                    (pure (Right source))
                                    (Client.Koios recordedConfig transport)
                    answer <-
                        acquire provider (Latest (Network 1)) (findStateOutput asset)
                    (,) answer <$> readIORef facts
        it
            "identifies a genuine state output by its address, token and datum, with Unverified and Unbound evidence"
            $ do
                (answer, facts) <- readOver [servedRow (stateReference, stateOutput)]
                case answer of
                    Right (Right (found, output, state)) -> do
                        found `shouldBe` stateReference
                        output ^. Out.addrTxOutL `shouldBe` stateAddress
                        output ^. valueTxOutL `shouldBe` heldToken
                        state `shouldBe` genuineState
                    other ->
                        expectationFailure
                            ( "the state output was not identified: "
                                <> either show (const "a refusal") other
                            )
                facts `shouldSatisfy` (not . null)
                map factVerdict facts `shouldBe` replicate (length facts) "Unverified"
                map factBinding facts `shouldBe` replicate (length facts) Unbound
        it
            "does not identify the token held at another address without a state datum, so the control above can fail"
            $ do
                let (parent, _, plainToken) = dependentPair True
                (answer, _) <-
                    readOver [servedRow (TxIn (keyOf parent) (TxIx 0), plainToken)]
                case answer of
                    Right (Left StateOutputMissing) -> pure ()
                    other ->
                        expectationFailure
                            ( "not the missing-state refusal: "
                                <> either show (const "another outcome") other
                            )
        forM_
            [ ("-1", "a negative quantity")
            , (Text.pack (show (2 ^ (64 :: Int) :: Integer)), "a quantity of 2^64")
            ]
            $ \(quantity, what) ->
                it
                    ( "ends the state read as an unreadable identity naming the call and the output when the row carries "
                        <> what
                    )
                    $ do
                        (answer, _) <-
                            readOver
                                [withQuantity quantity (servedRow (stateReference, stateOutput))]
                        case answer of
                            Right (Left (IdentityUnreadable (BackendReadFailure reason))) -> do
                                reason `shouldSatisfy` Text.isInfixOf "CallAssetUtxos"
                                reason
                                    `shouldSatisfy` Text.isInfixOf "Undecodable at $[0]['asset_list'][0].quantity"
                            other ->
                                expectationFailure
                                    ( "not an unreadable identity naming the call: "
                                        <> either show (const "another outcome") other
                                    )

    it "keeps policy identity when asset names are equal" $ do
        source <- timeSource
        let (parent, _, output) = dependentPair True
            token = (TxIn (keyOf parent) (TxIx 0), output)
            client = outputClient [token] [token] [parent]
            provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
            otherAsset = (PolicyID (scriptHashOfByte 12), snd asset)
            wanted = HoldingAsset asset
            other = HoldingAsset otherAsset
            (result, state) =
                runState
                    ( acquire provider (Latest (Network 1)) $ \session ->
                        traverse
                            (fmap (fmap value) . outputs session)
                            [ other
                            , AnyOf (other NE.:| [wanted])
                            , AllOf (AtAddress payer NE.:| [other])
                            ]
                    )
                    initialProviderState
        result `shouldBe` Right [Right [], Right [token], Right []]
        Set.null (openSessions state) `shouldBe` True

    it
        "refuses conflicting references in direct and composed pure queries"
        $ do
            source <- timeSource
            let (parent, _, output) = dependentPair True
                reference = TxIn (keyOf parent) (TxIx 0)
                conflicting =
                    output
                        & valueTxOutL
                            %~ (\(MaryValue _ held) -> MaryValue (Coin 123) held)
                client =
                    outputClient
                        [(reference, output), (reference, conflicting)]
                        [(reference, output), (reference, conflicting)]
                        [parent]
                provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
                queries =
                    [ AtAddress payer
                    , HoldingAsset asset
                    , AtTxIn reference
                    , AnyOf (AtAddress payer NE.:| [HoldingAsset asset])
                    , AllOf (AtAddress payer NE.:| [AtTxIn reference])
                    ]
                (result, state) =
                    runState
                        ( acquire provider (Latest (Network 1)) $ \session -> traverse (fmap (fmap value) . outputs session) queries
                        )
                        initialProviderState
            persist
                "pure-conflicting-queries"
                ( object
                    [ "result" .= show result
                    , "events" .= map eventJson (providerEvents state)
                    ]
                )
            result
                `shouldBe` Right
                    (replicate (length queries) (Left (ConflictingOutput reference)))

    it
        "refuses wrong networks and unsupported points before acquisition effects"
        $ do
            source <- timeSource
            set <- recordedSet
            let provider =
                    koiosProvider
                        stateRuntime
                        (Network 1)
                        (pure (Right source))
                        (Client.Koios recordedConfig (recordedTransport set))
                requests =
                    [ Latest (Network 42)
                    , AtPoint (Network 42) Genesis
                    , AtPoint (Network 1) Genesis
                    ]
                (result, state) =
                    runState
                        ( traverse
                            (\request -> acquire provider request (const (pure ())))
                            requests
                        )
                        initialProviderState
            result
                `shouldBe` [ Left (WrongNetwork (Network 1) (Network 42))
                           , Left (WrongNetwork (Network 1) (Network 42))
                           , Left (PointNotSupported Genesis)
                           ]
            nextSessionNumber state `shouldBe` 0
            length (providerEvents state) `shouldBe` 0

    it "refuses every released read and deferred history continuation" $ do
        source <- timeSource
        let (parent, child, output) = dependentPair True
            reference = TxIn (keyOf parent) (TxIx 0)
            client =
                synthetic
                    [(parent, []), (child, [(reference, output)])]
                    [keyOf child, keyOf parent]
            provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
            action = do
                acquired <- acquire provider (Latest (Network 1)) $ \session -> do
                    stream <- history session asset (HistoryRange Nothing Nothing)
                    pure (session, stream)
                case acquired of
                    Right (session, Right stream) -> do
                        let voidFact :: (Functor m, Functor f) => m (f a) -> m (f ())
                            voidFact = fmap void
                        releasedAnswers <-
                            sequence
                                [ voidFact (outputs session (AtAddress payer))
                                , voidFact (outputs session (HoldingAsset asset))
                                , voidFact (outputs session (AtTxIn reference))
                                , voidFact
                                    (outputs session (AnyOf (AtAddress payer NE.:| [HoldingAsset asset])))
                                , voidFact
                                    (outputs session (AllOf (AtAddress payer NE.:| [AtTxIn reference])))
                                , voidFact (protocolParameters session)
                                , voidFact (tipObservation session)
                                , voidFact (networkTime session)
                                , voidFact (scriptRegistered session (scriptHashOfByte 11))
                                ]
                        newStream <-
                            voidFact (history session asset (HistoryRange Nothing Nothing))
                        continued <- voidFact (nextBlock stream)
                        pure (Just (sessionId session, releasedAnswers, newStream, continued))
                    _ -> pure Nothing
            (result, state) = runState action initialProviderState
        case result of
            Just (identity, releasedAnswers, newStream, continued) -> do
                releasedAnswers
                    `shouldBe` replicate 9 (Left (ReleasedSession identity))
                newStream
                    `shouldBe` Left (HistoryReadFailure (ReleasedSession identity))
                continued
                    `shouldBe` Left (HistoryReadFailure (ReleasedSession identity))
            Nothing ->
                expectationFailure
                    "could not acquire history for the released-read control"
        Set.null (openSessions state) `shouldBe` True
        -- Acquiring the cursor fetches its first page. Released continuation
        -- refuses before fetching another page or reconstruction material.
        length [() | RawExchange{} <- providerEvents state] `shouldBe` 1

    it
        "polls exact output visibility past the finite horizon in pure State"
        $ do
            (manifest, genesis, eras, _) <- loadNetworkFixture "devnet"
            let source = TimeSource manifest genesis eras
                base = timeSystemStartMs manifest + 1000
                (target, _, _) = dependentPair True
                makeProvider visibleAt =
                    koiosProvider
                        ( stateRuntimeIn
                            (\(state, _, _) -> state)
                            (\state (_, now, bounds) -> (state, now, bounds))
                        )
                        (Network 42)
                        (pure (Right source))
                        ( pollingClientTip
                            id
                            (Just (base + 312000))
                            target
                            visibleAt
                            (timeSystemStartMs manifest)
                        )
            forM_ [Just (base + 300), Just (base + 10000), Nothing] $ \visibleAt -> do
                let action =
                        Confirmation.confirmTransaction
                            (pollingRuntime base)
                            (makeProvider visibleAt)
                            (Network 42)
                            target
                    (result, (state, now, bounds)) = runState action (initialProviderState, base, [])
                persist
                    ( if isNothing visibleAt
                        then "pure-poll-expired"
                        else
                            if visibleAt == Just (base + 300)
                                then "pure-poll-fast"
                                else "pure-poll-visible"
                    )
                    ( object
                        [ "result" .= show result
                        , "clock_ms" .= now
                        , "bounds_seconds" .= bounds
                        , "events" .= map eventJson (providerEvents state)
                        ]
                    )
                bounds `shouldBe` [30, 310]
                Set.null (openSessions state) `shouldBe` True
                case (visibleAt, result) of
                    (Just wantedAt, Right ()) -> do
                        now `shouldSatisfy` (>= wantedAt)
                        if wantedAt == base + 300
                            then now `shouldBe` base + 1000
                            else now `shouldSatisfy` (< wantedAt + 5000)
                    (Nothing, Left (Confirmation.ConfirmationWaitFailure failure)) -> do
                        waitStage failure `shouldBe` SessionConfirmationWait
                        waitTxId failure `shouldBe` keyOf target
                        -- a window made of the clock alone, with no upper slot, is never called closed: the transaction may still land
                        waitClosedAt failure `shouldBe` Nothing
                        waitBound failure `shouldBe` 310
                        -- the wait runs to its 310 s bound, polling every 5 s after the first seconds: about 66 reads, not one more per second
                        length
                            [ ()
                            | RawExchange _ request _ <- providerEvents state
                            , Client.rawCall request == Wire.CallTxInfo
                            ]
                            `shouldSatisfy` (<= readsBound)
                    _ ->
                        expectationFailure
                            "bounded output visibility produced another outcome"
                nextSessionNumber state `shouldSatisfy` (> 2)
                [ Client.rawCall request
                  | RawExchange _ request _ <- providerEvents state
                  ]
                    `shouldSatisfy` notElem Wire.CallTxStatus

    it
        "preserves confirmation read failures without polling them as missing outputs"
        $ do
            (manifest, genesis, eras, _) <- loadNetworkFixture "devnet"
            let source = TimeSource manifest genesis eras
                base = timeSystemStartMs manifest + 1000
                (target, _, _) = dependentPair True
                reference = TxIn (keyOf target) (TxIx 0)
                original =
                    koiosProvider
                        pollProviderRuntime
                        (Network 42)
                        (pure (Right source))
                        (pollingClient target Nothing (timeSystemStartMs manifest))
            forM_
                [ BackendReadFailure "provider unavailable"
                , ConflictingOutput reference
                , MissingOutput (TxIn (keyOf target) (TxIx 1))
                , ReleasedSession (SessionId "released")
                ]
                $ \failure -> do
                    let provider =
                            original
                                { acquire = \point action ->
                                    acquire original point $ \session ->
                                        action session{outputs = const (pure (Left failure))}
                                }
                        (result, (_, now, _)) =
                            runState
                                ( Confirmation.confirmTransaction
                                    (pollingRuntime base)
                                    provider
                                    (Network 42)
                                    target
                                )
                                (initialProviderState, base, [])
                    case result of
                        Left (Confirmation.ConfirmationReadFailure actual) -> actual `shouldBe` failure
                        _ ->
                            expectationFailure
                                "confirmation changed a provider failure into another outcome"
                    now `shouldBe` base

    forM_
        [
            ( "a chain that stopped just after the window"
            , (+ 3000)
            , True
            )
        ,
            ( "a chain that stopped before the window ended"
            , \upperStart -> upperStart - 1000
            , False
            )
        ]
        $ \(label, stoppedAt, closes) ->
            it
                ( "ends a transaction that was not included as window closed when the chain passed its window and the margin has elapsed, and does not when the chain did not: "
                    <> label
                )
                $ do
                    (manifest, genesis, eras, _) <- loadNetworkFixture "devnet"
                    let source = TimeSource manifest genesis eras
                        genesisMs = timeSystemStartMs manifest
                        upperStart = genesisMs + 40000
                        deadline = upperStart + 120000
                        -- the clock starts after the window, before the margin has elapsed
                        base = upperStart + 5000
                        (original, _, _) = dependentPair True
                        target =
                            original
                                & bodyTxL . vldtTxBodyL
                                    .~ ValidityInterval SNothing (SJust (SlotNo 400))
                        provider =
                            koiosProvider
                                pollProviderRuntime
                                (Network 42)
                                (pure (Right source))
                                ( pollingClientTip
                                    (min (stoppedAt upperStart))
                                    (Just (deadline + 20000))
                                    target
                                    Nothing
                                    genesisMs
                                )
                        (result, (state, now, _)) =
                            runState
                                ( Confirmation.confirmTransaction
                                    (pollingRuntime base)
                                    provider
                                    (Network 42)
                                    target
                                )
                                (initialProviderState, base, [])
                    case (closes, result) of
                        (True, Left (Confirmation.ConfirmationWaitFailure failure)) -> do
                            waitClosedAt failure `shouldBe` Just deadline
                            now `shouldSatisfy` (>= deadline)
                            now `shouldSatisfy` (< deadline + 5000)
                        (False, Left (Confirmation.ConfirmationWaitFailure failure)) -> do
                            -- the poll went on through the margin and gave up by its bound: it never claimed a closed window
                            waitClosedAt failure `shouldBe` Nothing
                            now `shouldSatisfy` (> deadline + 15000)
                        _ ->
                            expectationFailure
                                ( "a transaction that was not included ended some other way: "
                                    <> show result
                                )
                    Set.null (openSessions state) `shouldBe` True

    it
        "does not call a window closed when its upper slot could not be resolved: the transaction may still land"
        $ do
            (manifest, genesis, eras, _) <- loadNetworkFixture "devnet"
            let source = TimeSource manifest genesis eras
                genesisMs = timeSystemStartMs manifest
                base = genesisMs + 1000
                (original, _, _) = dependentPair True
                target =
                    original
                        & bodyTxL . vldtTxBodyL
                            .~ ValidityInterval SNothing (SJust (SlotNo 400))
                provider =
                    koiosProvider
                        pollProviderRuntime
                        (Network 42)
                        (pure (Right source))
                        (pollingClientTip id (Just (base + 312000)) target Nothing genesisMs)
                -- the read of the window fails: the upper slot is not resolved, and the wait falls back on the clock
                runtime =
                    (pollingRuntime base)
                        { Confirmation.attemptWindowRead = \_ ->
                            pure
                                ( Left
                                    ( Confirmation.ConfirmationReadFailure
                                        (BackendReadFailure "the window could not be read")
                                    )
                                )
                        }
                (result, (state, now, _)) =
                    runState
                        (Confirmation.confirmTransaction runtime provider (Network 42) target)
                        (initialProviderState, base, [])
            case result of
                Left (Confirmation.ConfirmationWaitFailure failure) -> do
                    waitClosedAt failure `shouldBe` Nothing
                    now `shouldSatisfy` (>= base + 300000)
                _ ->
                    expectationFailure
                        ("an unresolved window ended some other way: " <> show result)
            Set.null (openSessions state) `shouldBe` True

    it
        "the bound on the reads of a 310 s wait holds the schedule of the wait and not a poll every second"
        $ do
            readsOver (\delay -> min 5 (delay * 2)) 310
                `shouldSatisfy` (<= readsBound)
            readsOver (const 1) 310 `shouldSatisfy` (> readsBound)

    it "retains the validated upper-bound start and uncapped margin" $ do
        (manifest, genesis, eras, _) <- loadNetworkFixture "devnet"
        let source = TimeSource manifest genesis eras
            base = timeSystemStartMs manifest + 1000
            (original, _, _) = dependentPair True
            target =
                original
                    & bodyTxL . vldtTxBodyL
                        .~ ValidityInterval SNothing (SJust (SlotNo 400))
            provider =
                koiosProvider
                    pollProviderRuntime
                    (Network 42)
                    (pure (Right source))
                    (pollingClient target Nothing (timeSystemStartMs manifest))
            (result, (state, now, bounds)) =
                runState
                    ( Confirmation.confirmTransaction
                        (pollingRuntime base)
                        provider
                        (Network 42)
                        target
                    )
                    (initialProviderState, base, [])
        persist "pure-upper-bound-expired" $
            object
                [ "result" .= show result
                , "clock_ms" .= now
                , "bounds_seconds" .= bounds
                , "events" .= map eventJson (providerEvents state)
                ]
        bounds `shouldBe` [30, 169]
        case result of
            Left (Confirmation.ConfirmationWaitFailure failure) -> do
                waitClosedAt failure
                    `shouldBe` Just (timeSystemStartMs manifest + 160000)
                waitBound failure `shouldBe` 169
                let deadline = timeSystemStartMs manifest + 160000
                now `shouldSatisfy` (>= deadline)
                now `shouldSatisfy` (< deadline + 5000)
            _ ->
                expectationFailure
                    "the finite validity window did not end at its validated deadline"
        Set.null (openSessions state) `shouldBe` True

    it
        "confirms an exact output with an upper bound beyond the old horizon"
        $ do
            (manifest, genesis, eras, _) <- loadNetworkFixture "devnet"
            let source = TimeSource manifest genesis eras
                base = timeSystemStartMs manifest + 1000
                upper = SlotNo 501
                (original, _, _) = dependentPair True
                target =
                    original
                        & bodyTxL . vldtTxBodyL .~ ValidityInterval SNothing (SJust upper)
                provider =
                    koiosProvider
                        pollProviderRuntime
                        (Network 42)
                        (pure (Right source))
                        (pollingClient target (Just base) (timeSystemStartMs manifest))
                (result, (state, now, bounds)) =
                    runState
                        ( Confirmation.confirmTransaction
                            (pollingRuntime base)
                            provider
                            (Network 42)
                            target
                        )
                        (initialProviderState, base, [])
            persist "pure-upper-bound-extended" $
                object
                    [ "result" .= show result
                    , "events" .= map eventJson (providerEvents state)
                    ]
            either (Left . show) Right result `shouldBe` Right ()
            bounds `shouldBe` [30, 180]
            now `shouldBe` base
            length [() | RawExchange{} <- providerEvents state]
                `shouldSatisfy` (> 0)
            nextSessionNumber state `shouldBe` 2
            Set.null (openSessions state) `shouldBe` True

    it
        "uses signed-only submission in pure State with network and verdict preservation"
        $ do
            source <- timeSource
            let expectedId = keyOf (signedTx signedTransaction)
                accepted = okJson [] (LBS.toStrict (encode (Wire.txIdHex expectedId)))
                refused =
                    Client.singleExchange (Right (Client.Answer 400 [] "BadInputsUTxO"))
                unavailable =
                    Client.singleExchange (Left (Client.NoRecording "unavailable submit"))
                run response =
                    let client = Client.Koios recordedConfig $ Client.Transport $ \request -> do
                            modify' (\(state, requests) -> (state, requests <> [request]))
                            pure response
                        provider =
                            koiosProvider
                                (stateRuntimeIn fst (\state (_, requests) -> (state, requests)))
                                (Network 1)
                                (pure (Right source))
                                client
                    in  runState
                            ( do
                                wrong <- submitTx provider (Network 42) signedTransaction
                                answer <- submitTx provider (Network 1) signedTransaction
                                pure (wrong, answer)
                            )
                            (initialProviderState, [])
            forM_
                [ ("accepted", accepted)
                , ("refused", refused)
                , ("unavailable", unavailable)
                ]
                $ \(name, response) -> do
                    let ((wrong, answer), (state, requests)) = run response
                    persist ("pure-submit-" <> name) $
                        object
                            [ "result" .= show answer
                            , "wrong_network" .= show wrong
                            , "signed_cbor_hex"
                                .= TE.decodeUtf8
                                    ( B16.encode
                                        (serialize' (eraProtVerHigh @ConwayEra) (signedTx signedTransaction))
                                    )
                            , "requests" .= map (show . Client.rawBody) requests
                            ]
                    wrong `shouldBe` SubmitWrongNetwork (Network 1) (Network 42)
                    case (name, answer) of
                        ("accepted", SubmitAccepted key) -> key `shouldBe` expectedId
                        ("refused", SubmitRefused reason) -> reason `shouldBe` "BadInputsUTxO"
                        ("unavailable", SubmitFailed reason) -> do
                            -- the connection's text is no part of a public failure
                            reason `shouldSatisfy` Text.isInfixOf "call=CallSubmitTx"
                            reason `shouldSatisfy` Text.isInfixOf "NotRecorded"
                            reason `shouldNotSatisfy` Text.isInfixOf "unavailable submit"
                        _ -> expectationFailure "the actual raw submit verdict changed class"
                    map Client.rawCall requests `shouldBe` [Wire.CallSubmitTx]
                    map Client.rawBody requests
                        `shouldBe` [ Wire.requestBody
                                        ( Wire.submitTxRequest
                                            (serialize' (eraProtVerHigh @ConwayEra) (signedTx signedTransaction))
                                        )
                                   ]
                    nextSessionNumber state `shouldBe` 0

    it "reports a refusal that answered the first attempt as a refusal" $ do
        (answer, _) <- submitAnsweredAfter 1
        answer `shouldBe` SubmitRefused "BadInputsUTxO"

    it
        "reports a refusal that answered a later attempt as not known, with its text and attempts"
        $ do
            (answer, _) <- submitAnsweredAfter 2
            case answer of
                SubmitUncertain reason -> do
                    reason `shouldSatisfy` Text.isInfixOf "BadInputsUTxO"
                    reason `shouldSatisfy` Text.isInfixOf "2 attempts"
                    reason `shouldSatisfy` Text.isInfixOf "may or may not be on chain"
                other ->
                    expectationFailure
                        ("a refusal after an unanswered attempt was reported as " <> show other)

    it
        "reports an accepted answer that names another transaction as not known, naming both"
        $ do
            let submitted = keyOf (signedTx signedTransaction)
                other = txIdOfByte 0xaa
            (answer, _) <-
                submitExchanged
                    (okJson [] (LBS.toStrict (encode (Wire.txIdHex other))))
            case answer of
                SubmitUncertain reason -> do
                    reason `shouldSatisfy` Text.isInfixOf (Wire.txIdHex other)
                    reason `shouldSatisfy` Text.isInfixOf (Wire.txIdHex submitted)
                    reason `shouldSatisfy` Text.isInfixOf "may or may not be on chain"
                unexpected ->
                    expectationFailure
                        ( "an accepted answer naming another transaction was reported as "
                            <> show unexpected
                        )

    it
        "keeps the id check for a caller of the shared constructor outside the commands"
        $ do
            let submitted = keyOf (signedTx signedTransaction)
                answerNaming named = withFakeKoios
                    (\_ _ -> respond 202 [] (LBS.toStrict (encode (Wire.txIdHex named))))
                    $ \url _ -> do
                        caps <-
                            newCapabilities
                                nullTracer
                                (ProviderSettings (Text.unpack url) 1 Nothing Nothing)
                        capSubmit caps signedTransaction
            answerNaming submitted `shouldReturn` SubmitAccepted submitted
            other <- answerNaming (txIdOfByte 0xaa)
            case other of
                SubmitUncertain _ -> pure ()
                unexpected ->
                    expectationFailure
                        ( "an accepted answer naming another transaction was reported as "
                            <> show unexpected
                        )

    it "names the attempts a submission took in the provider trace" $ do
        (_, once) <- submitAnsweredAfter 1
        (_, twice) <- submitAnsweredAfter 2
        attemptsNamed once `shouldBe` [1]
        attemptsNamed twice `shouldBe` [2]

    it
        "publishes the bytes of a submission the node accepted and the status and size alone of any other answer, and none of the text of a failure"
        $ do
            let submitted = keyOf (signedTx signedTransaction)
                text = "SYNTHETIC-SUBMISSION-MARKER-3ac9d1" :: BS.ByteString
                published state =
                    [ result
                    | Object event <- publicEvidence (providerEvents state)
                    , Just (String "submission-exchange") <- [KM.lookup "kind" event]
                    , Just (Object result) <- [KM.lookup "result" event]
                    ]
            (_, accepted) <-
                submitExchanged
                    (okJson [] (LBS.toStrict (encode (Wire.txIdHex submitted))))
            map (KM.member "bodyHex") (published accepted) `shouldBe` [True]
            forM_
                [ Client.singleExchange (Right (Client.Answer 400 [] text))
                , Client.singleExchange (Right (Client.Answer 500 [] text))
                , okJson [] (LBS.toStrict (encode (Wire.txIdHex (txIdOfByte 0xaa))))
                ]
                $ \answered -> do
                    (answer, state) <- submitExchanged answered
                    map (KM.member "bodyHex") (published state) `shouldBe` [False]
                    map (KM.lookup "bodyOmitted") (published state)
                        `shouldBe` [Just (Bool True)]
                    case answer of
                        SubmitFailed reason ->
                            reason `shouldNotSatisfy` Text.isInfixOf (TE.decodeUtf8 text)
                        _ -> pure ()
                    LBS.toStrict (encode (publicEvidence (providerEvents state)))
                        `shouldNotSatisfy` BS.isInfixOf text

    it
        "publishes nothing of a submission that never ended, whatever the node answered, and keeps the answer of the next one"
        $ do
            source <- timeSource
            let submitted = keyOf (signedTx signedTransaction)
                text = "SYNTHETIC-SUBMISSION-MARKER-aborted-71f2" :: BS.ByteString
            calls <- newIORef (0 :: Int)
            events <- newIORef []
            let sink event = do
                    count <- readIORef calls
                    case event of
                        SubmissionSettled _
                            | count == 1 ->
                                throwIO (userError "cut between the answer and its end")
                        _ -> modifyIORef' events (event :)
                transport _ = do
                    modifyIORef' calls (+ 1)
                    count <- readIORef calls
                    pure $
                        if count == 1
                            then Client.singleExchange (Right (Client.Answer 400 [] text))
                            else okJson [] (LBS.toStrict (encode (Wire.txIdHex submitted)))
            runtime <- newIORuntime nullTracer sink
            let provider =
                    koiosProvider
                        runtime
                        (Network 1)
                        (pure (Right source))
                        (Client.Koios recordedConfig (Client.Transport transport))
            cut <- raises (submitTx provider (Network 1) signedTransaction)
            answer <- submitTx provider (Network 1) signedTransaction
            cut `shouldBe` True
            answer `shouldBe` SubmitAccepted submitted
            published <- publicEvidence . reverse <$> readIORef events
            let results =
                    [ result
                    | Object event <- published
                    , Just (String "submission-exchange") <- [KM.lookup "kind" event]
                    , Just (Object result) <- [KM.lookup "result" event]
                    ]
            map (KM.member "bodyHex") results `shouldBe` [False, True]
            LBS.toStrict (encode published) `shouldNotSatisfy` BS.isInfixOf text

    it
        "publishes nothing of a refused submission that overlaps an accepted one, whichever of them ends last"
        $ do
            source <- timeSource
            let submitted = keyOf (signedTx signedTransaction)
                text = "SYNTHETIC-SUBMISSION-MARKER-overlap-5e83" :: BS.ByteString
                awaiting counter wanted = do
                    reached <- timeout 10000000 (waitFor counter wanted)
                    maybe
                        (expectationFailure "the overlapping submissions never met")
                        pure
                        reached
                waitFor counter wanted = do
                    now <- readIORef counter
                    if now >= wanted
                        then pure ()
                        else threadDelay 1000 >> waitFor counter wanted
            events <- newIORef []
            entered <- newIORef (0 :: Int)
            exchanged <- newIORef (0 :: Int)
            acceptedSettled <- newEmptyMVar
            let sink event = do
                    case event of
                        SubmissionSettled _ -> do
                            -- both exchanges are recorded before either submission ends,
                            -- and the refused one is the last to end
                            awaiting exchanged 2
                            when (isRefusal event) (readMVar acceptedSettled)
                        _ -> pure ()
                    modifyIORef' events (event :)
                    case event of
                        SubmissionExchange{} -> modifyIORef' exchanged (+ 1)
                        SubmissionSettled ReadAnswered -> void (tryPutMVar acceptedSettled ())
                        _ -> pure ()
                isRefusal = \case
                    SubmissionSettled ReadRefused -> True
                    _ -> False
                transport _ = do
                    ticket <- atomicModifyIORef' entered (\n -> (n + 1, n + 1))
                    -- both submissions have begun before either node answers
                    awaiting entered 2
                    pure $
                        if ticket == 1
                            then Client.singleExchange (Right (Client.Answer 400 [] text))
                            else okJson [] (LBS.toStrict (encode (Wire.txIdHex submitted)))
            runtime <- newIORuntime nullTracer sink
            let provider =
                    koiosProvider
                        runtime
                        (Network 1)
                        (pure (Right source))
                        (Client.Koios recordedConfig (Client.Transport transport))
                submit = do
                    done <- newEmptyMVar
                    _ <-
                        forkIO
                            ( caught (submitTx provider (Network 1) signedTransaction)
                                >>= putMVar done
                            )
                    pure done
                caught :: IO a -> IO (Either SomeException a)
                caught = try
            first <- submit
            second <- submit
            answers <-
                mapM takeMVar [first, second] >>= mapM (either (fail . show) pure)
            length [() | SubmitAccepted _ <- answers] `shouldBe` 1
            published <- publicEvidence . reverse <$> readIORef events
            let results =
                    [ result
                    | Object event <- published
                    , Just (String "submission-exchange") <- [KM.lookup "kind" event]
                    , Just (Object result) <- [KM.lookup "result" event]
                    ]
            length results `shouldBe` 2
            length (filter (KM.member "bodyHex") results) `shouldBe` 1
            LBS.toStrict (encode published) `shouldNotSatisfy` BS.isInfixOf text

    it
        "cancels a stalled constructor window read under the public IO confirmation bound"
        $ do
            source <- timeSource
            events <- newIORef []
            requests <- newIORef []
            released <- newIORef False
            runtime <-
                newIORuntime nullTracer (\event -> modifyIORef' events (<> [event]))
            let client = Client.Koios recordedConfig $ Client.Transport $ \request -> do
                    modifyIORef' requests (<> [request])
                    ( threadDelay 60000000
                            >> pure (Client.singleExchange (Left (Client.NoRecording "stalled tip")))
                        )
                        `finally` writeIORef released True
                provider = koiosProvider runtime (Network 1) (pure (Right source)) client
                (target, _, _) = dependentPair True
            result <-
                try
                    ( timeout
                        35000000
                        (Confirmation.awaitTransaction provider (Network 1) target)
                    )
            observations <- readIORef events
            seen <- readIORef requests
            wasReleased <- readIORef released
            persist "io-window-cancelled" $
                object
                    [ "result" .= show (result :: Either WaitFailure (Maybe ()))
                    , "raw_read_cancelled" .= wasReleased
                    , "requests" .= map (show . Client.rawCall) seen
                    , "events" .= map eventJson observations
                    ]
            case result of
                Left failure -> do
                    waitStage failure `shouldBe` SessionConfirmationWait
                    waitTxId failure `shouldBe` keyOf target
                    waitBound failure `shouldBe` 30
                    waitClosedAt failure `shouldBe` Nothing
                    waitElapsed failure
                        `shouldSatisfy` (\seconds -> seconds >= 29.9 && seconds < 35)
                _ ->
                    expectationFailure
                        "the public IO confirmation did not preserve its cancellation failure"
            wasReleased `shouldBe` True
            map Client.rawCall seen `shouldBe` [Wire.CallTip]
            length [() | SessionOpened _ _ <- observations] `shouldBe` 1
            length [() | SessionClosed _ <- observations] `shouldBe` 1

    it
        "interrupts the shipping Koios confirmation after real HTTP entry at a positive deadline"
        $ do
            set <- recordedSet
            armed <- newIORef False
            entered <- newEmptyMVar
            released <- newEmptyMVar
            hold <- newEmptyMVar
            -- The loopback server must run concurrently with its real HTTP
            -- client to hold a read after successful setup. Warp owns its server
            -- lifetime; this finally releases and joins the held handler too.
            let scene seen number = do
                    blocking <- readIORef armed
                    if blocking && seenPath seen == "/tip"
                        then
                            ( getMonotonicTime
                                >>= putMVar entered
                                >> readMVar hold
                                >> replayFixtures set seen number
                            )
                                `finally` putMVar released ()
                        else replayFixtures set seen number
            withFakeKoios scene $ \url serverSeen -> do
                caps <-
                    newCapabilities
                        nullTracer
                        (ProviderSettings (Text.unpack url) 1 Nothing Nothing)
                let (network, provider) = capReads caps
                    (target, _, _) = dependentPair True
                    sessions kind trace =
                        sort
                            [ identity
                            | Object fields <- trace
                            , KM.lookup "kind" fields == Just (String kind)
                            , Just (String identity) <- [KM.lookup "session" fields]
                            ]
                toList (target ^. bodyTxL . outputsTxBodyL)
                    `shouldSatisfy` (not . null)
                runtime <- Confirmation.newIOConfirmationRuntime
                void $
                    Confirmation.confirmationWindow runtime provider network target
                        >>= requireRight
                setupTipCount <- countAt "/tip" <$> serverSeen
                setupTipCount `shouldBe` 1
                writeIORef armed True
                ( do
                        started <- getMonotonicTime
                        result <- timeout 300000 (capConfirm caps target)
                        finished <- getMonotonicTime
                        entry <- timeout 1000000 (readMVar entered)
                        trace <- capTrace caps
                        persist "shipping-http-forced-deadline" $
                            object
                                [ "outerDeadlineUs" .= (300000 :: Int)
                                , "result" .= result
                                , "enteredHttp" .= Data.Maybe.isJust entry
                                , "entrySeconds" .= fmap (subtract started) entry
                                , "elapsedSeconds" .= (finished - started)
                                , "transaction" .= show (keyOf target)
                                , "trace" .= trace
                                ]
                        result `shouldBe` Nothing
                        case entry of
                            Just at ->
                                (at - started)
                                    `shouldSatisfy` (\seconds -> seconds >= 0 && seconds < 0.3)
                            Nothing -> expectationFailure "shipping confirmation never entered HTTP"
                        (finished - started)
                            -- Allow one second of scheduler tolerance beyond
                            -- the 300ms deadline; eventual delayed cleanup fails.
                            `shouldSatisfy` (\seconds -> seconds >= 0.25 && seconds < 1.3)
                        countAt "/tip" <$> serverSeen `shouldReturn` setupTipCount + 1
                        sessions "acquire" trace `shouldBe` sessions "release" trace
                        length (sessions "acquire" trace) `shouldBe` 2
                    )
                    `finally` do
                        void (tryPutMVar hold ())
                        timeout 1000000 (readMVar released) `shouldReturn` Just ()

    it
        "reconciles every real constructor HTTP read, time and parameters with phase logging"
        $ do
            source <- timeSource
            set <- recordedSet
            withSystemTempDirectory "provider-log" $ \directory ->
                withFakeKoios (replayFixtures set) $ \url serverSeen -> do
                    events <- newIORef []
                    let logPath = directory </> "phases.jsonl"
                    runtime <-
                        newIORuntime
                            (backendPhaseLog logPath)
                            (\event -> modifyIORef' events (<> [event]))
                    transport <- newHttpTransport (defaultHttpConfig url) >>= requireRight
                    let provider =
                            koiosProvider
                                runtime
                                (Network 1)
                                (pure (Right source))
                                (Client.Koios recordedConfig transport)
                    acquire
                        provider
                        (Latest (Network 1))
                        ( \session -> do
                            sessionBinding session `shouldBe` Unbound
                            params <- protocolParameters session >>= requireRight
                            case witness params of
                                Nothing -> pure ()
                                Just _ -> expectationFailure "concrete witness"
                            void (tipObservation session >>= requireRight)
                            timeContext <- networkTime session >>= requireRight
                            networkMagic (value timeContext) `shouldBe` 1
                        )
                        >>= requireRight
                    requests <- serverSeen
                    observations <- readIORef events
                    phaseBytes <- BS.readFile logPath
                    phases <- mapM decodeLine (BS8.lines phaseBytes)
                    persist
                        "constructor-live-read-log"
                        ( object
                            [ "events" .= map eventJson observations
                            , "server_requests" .= map seenJson requests
                            , "phase_bytes_sha256" .= bodySha256 phaseBytes
                            , "phases" .= phases
                            ]
                        )
                    let httpFacts =
                            [ (Client.rawPath request, response)
                            | RawExchange _ request response <- observations
                            ]
                    map fst httpFacts `shouldBe` map seenPath requests
                    length [() | RawTime _ _ <- observations] `shouldBe` 1
                    let queries =
                            [ name
                            | Object line <- phases
                            , Just (String "query") <- [KM.lookup "phase" line]
                            , Just (String name) <- [KM.lookup "query" line]
                            ]
                    sort queries
                        `shouldBe` sort (map (dropSlash . seenPath) requests <> ["network-time"])
                    length
                        [ ()
                        | Object line <- phases
                        , KM.lookup "phase" line == Just (String "view")
                        ]
                        `shouldBe` 1
                    length
                        [ ()
                        | Object line <- phases
                        , KM.lookup "phase" line == Just (String "view-release")
                        ]
                        `shouldBe` 1

    it
        "disabled phase logging preserves the real constructor's named refusal"
        $ do
            source <- timeSource
            let missing =
                    TxIn
                        (keyOf (let (parent, _, _) = dependentPair True in parent))
                        (TxIx 0)
                client =
                    Client.Koios
                        recordedConfig
                        ( Client.Transport
                            ( \_ ->
                                pure
                                    (Client.singleExchange (Left (Client.NoRecording "missing-query")))
                            )
                        )
            forM_ [False, True] $ \enabled -> withSystemTempDirectory "provider-refusal" $ \directory -> do
                runtime <-
                    newIORuntime
                        ( if enabled
                            then backendPhaseLog (directory </> "phase.log")
                            else nullTracer
                        )
                        (const (pure ()))
                let provider = koiosProvider runtime (Network 1) (pure (Right source)) client
                result <-
                    acquire
                        provider
                        (Latest (Network 1))
                        (\session -> outputs session (AtTxIn missing))
                persist
                    (if enabled then "enabled-log-refusal" else "disabled-log-refusal")
                    ( object
                        [ "refusal" .= case result of
                            Right (Left failure) -> show failure
                            Left failure -> show failure
                            _ -> "unexpected success"
                        ]
                    )
                case result of
                    Right (Left (BackendReadFailure reason)) ->
                        reason
                            `shouldBe` Client.publicFailure
                                ( Client.ClientFailure
                                    Wire.CallTxInfo
                                    1
                                    (Client.NotRecorded "missing-query")
                                )
                    _ ->
                        expectationFailure "missing recorded answer became an output success"

recordedConfig :: Client.ClientConfig
recordedConfig = Client.ClientConfig 20 10

recordedSet :: IO FixtureSet
recordedSet = loadFixtureSet "test/fixtures/koios/preprod" >>= requireRight

{- | The recorded service's own answer about where the fixture's two
transactions sit: the found one's hash, the absent one's, and the
inclusion statuses the provider must report, every value read from the
recorded fixtures themselves.
-}
recordedInclusionExpectation
    :: FixtureSet -> IO (Text, Text, [InclusionStatus])
recordedInclusionExpectation set = do
    statusRows <- decodeRows "tx_status" set
    case statusRows of
        [found, absent]
            | Just (Number confirmations) <- fieldOf found "num_confirmations"
            , Just Null <- fieldOf absent "num_confirmations"
            , Just (String foundHash) <- fieldOf found "tx_hash" -> do
                infoRows <- decodeRows "tx_info" set
                case [ row
                     | row <- infoRows
                     , fieldOf row "tx_hash" == Just (String foundHash)
                     ] of
                    [] -> fail "no recorded tx_info answers the found transaction"
                    -- the recordings may repeat the transaction; any one answers
                    (info : _rest) ->
                        case ( fieldOf info "block_hash"
                             , fieldOf info "absolute_slot"
                             , fieldOf absent "tx_hash"
                             ) of
                            ( Just (String blockHash)
                                , Just (Number slot)
                                , Just (String absentHash)
                                ) ->
                                    pure
                                        ( foundHash
                                        , absentHash
                                        ,
                                            [ IncludedAt
                                                (At (SlotNo (round slot)) (hexBytes blockHash))
                                                (round confirmations)
                                            , NotOnChain
                                            ]
                                        )
                            _ -> fail "the recorded tx_info row lacks its chain point"
        _ ->
            fail
                "the recorded tx_status fixture does not hold one found and one absent transaction"
  where
    fieldOf row name = KM.lookup (AesonKey.fromText name) row
    hexBytes spelling =
        either
            (error "block hash is not hex")
            id
            (B16.decode (TE.encodeUtf8 spelling))

{- | The decoded rows of every recorded answer of a call, across all its
recordings: the fixture set may hold several.
-}
decodeRows :: Text -> FixtureSet -> IO [KM.KeyMap Value]
decodeRows call set =
    case [ fields
         | fixture <- setFixtures set
         , callNameOf fixture == call
         , Right (Array rows) <-
            [ eitherDecode'
                (LBS.fromStrict (Client.answerBody (fixtureAnswer fixture)))
            ]
         , Object fields <- toList rows
         ] of
        rows@(_ : _) -> pure rows
        [] ->
            fail
                ( "the fixture set holds no "
                    <> Text.unpack call
                    <> " recording that decodes"
                )
  where
    callNameOf fixture = Wire.callName (fixtureCall (fixtureRequest fixture))

-- | A transaction id from its recorded hex spelling.
txIdOfHex :: Text -> TxId
txIdOfHex spelling =
    TxId . unsafeMakeSafeHash . fromMaybe (error "txIdOfHex") $
        hashFromBytes
            ( either
                (error "txIdOfHex is not hex")
                id
                (B16.decode (TE.encodeUtf8 spelling))
            )

{- | The provider's answer to a submission the node refused, after the
given number of attempts, and the events it recorded.
-}
submitAnsweredAfter :: Int -> IO (SubmitResult, ProviderState)
submitAnsweredAfter attempts =
    submitExchanged
        (Client.singleExchange (Right (Client.Answer 400 [] "BadInputsUTxO")))
            { Client.exchangeAttempts = attempts
            }

-- | The provider's answer to a submission the transport answered so, and the events it recorded.
submitExchanged :: Client.Exchange -> IO (SubmitResult, ProviderState)
submitExchanged exchanged = do
    source <- timeSource
    let client =
            Client.Koios recordedConfig $ Client.Transport $ \_ -> pure exchanged
        provider =
            koiosProvider
                (stateRuntimeIn fst (\recorded (_, requests) -> (recorded, requests)))
                (Network 1)
                (pure (Right source))
                client
        (answer, (state, _)) =
            runState
                (submitTx provider (Network 1) signedTransaction)
                (initialProviderState, [] :: [Client.RawRequest])
    pure (answer, state)

-- | The attempt counts the recorded events name.
attemptsNamed :: ProviderState -> [Int]
attemptsNamed state =
    [ round n
    | Object fields <- publicEvidence (providerEvents state)
    , Just (Number n) <- [KM.lookup "attempts" fields]
    ]

timeSource :: IO TimeSource
timeSource = do
    (manifest, genesis, historyBytes, _) <- loadNetworkFixture "preprod"
    pure (TimeSource manifest genesis historyBytes)

requireRight :: (Show e) => Either e a -> IO a
requireRight = either (fail . show) pure

decodeLine :: BS.ByteString -> IO Value
decodeLine = maybe (fail "phase is not JSON") pure . decodeStrict'

-- Optional audit artifact output belongs to the test harness. It retains
-- complete raw answers and the independent server/phase observations before
-- assertions, so a reached failing mutation retains its actual inputs too.
persist :: FilePath -> Value -> IO ()
persist name evidence =
    lookupEnv "SINGULAR_PROVIDER_CONTROL_EVIDENCE" >>= \case
        Nothing -> pure ()
        Just directory -> do
            createDirectoryIfMissing True directory
            let path = directory </> name <> ".json"
            exists <- doesFileExist path
            if exists
                then fail "refusing to overwrite provider control evidence"
                else LBS.writeFile path (encode evidence)

eventJson :: ProviderEvent -> Value
eventJson = \case
    SessionOpened (SessionId identity) network ->
        object
            [ "kind" .= ("acquire" :: Text)
            , "session" .= identity
            , "network" .= show network
            , "binding" .= ("Unbound" :: Text)
            ]
    SessionClosed (SessionId identity) -> object ["kind" .= ("release" :: Text), "session" .= identity]
    RawTime
        (SessionId identity)
        (TimeSource manifest genesis historyBytes) ->
            object
                [ "kind" .= ("raw-time" :: Text)
                , "session" .= identity
                , "manifest" .= show manifest
                , "genesis_hex" .= TE.decodeUtf8 (B16.encode genesis)
                , "era_history_hex" .= TE.decodeUtf8 (B16.encode historyBytes)
                ]
    RawTimeFailure (SessionId identity) failure ->
        object
            [ "kind" .= ("raw-time-refusal" :: Text)
            , "session" .= identity
            , "refusal" .= show failure
            ]
    ReadStarted (SessionId identity) ->
        object ["kind" .= ("read-started" :: Text), "session" .= identity]
    ReadSettled (SessionId identity) end ->
        object
            [ "kind" .= ("read-settled" :: Text)
            , "session" .= identity
            , "end" .= show end
            ]
    SubmissionExchange request exchange ->
        object
            [ "kind" .= ("submission-exchange" :: Text)
            , "call" .= Wire.callName (Client.rawCall request)
            , "attempts" .= Client.exchangeAttempts exchange
            ]
    SubmissionStarted -> object ["kind" .= ("submission-started" :: Text)]
    SubmissionSettled end ->
        object ["kind" .= ("submission-settled" :: Text), "end" .= show end]
    RawExchange (SessionId identity) request exchange ->
        let response = case Client.exchangeResult exchange of
                Left failure -> object ["no_answer" .= show failure]
                Right answer ->
                    Data.Maybe.fromMaybe
                        (error "could not retain encoded raw fixture")
                        ( decodeStrict'
                            ( LBS.toStrict
                                ( encodeFixture
                                    ( Fixture
                                        (fixtureRequestOf request)
                                        "control observation"
                                        (UTCTime (fromGregorian 2026 10 5) 0)
                                        (bodySha256 (Client.answerBody answer))
                                        answer
                                    )
                                )
                            )
                        )
        in  object
                [ "kind" .= ("raw-exchange" :: Text)
                , "session" .= identity
                , "attempts" .= Client.exchangeAttempts exchange
                , "fixture" .= response
                ]

-- | Whether an action ends by an IO exception.
raises :: IO a -> IO Bool
raises action = either handled (const False) <$> try action
  where
    handled :: IOException -> Bool
    handled _ = True

-- | The result of each raw exchange of a public evidence.
exchangeResults :: [Value] -> [KM.KeyMap Value]
exchangeResults evidence =
    [ result
    | Object event <- evidence
    , Just (String "raw-exchange") <- [KM.lookup "kind" event]
    , Just (Object result) <- [KM.lookup "result" event]
    ]

seenJson :: Seen -> Value
seenJson seen =
    object
        [ "method" .= seenMethod seen
        , "path" .= seenPath seen
        , "query" .= seenQuery seen
        , "headers" .= filter ((/= "authorization") . fst) (seenHeaders seen)
        , "body_hex" .= TE.decodeUtf8 (B16.encode (seenBody seen))
        , "arrival" .= seenAt seen
        ]

dropSlash :: Text -> Text
dropSlash = TE.decodeUtf8 . BS.dropWhile (== 47) . TE.encodeUtf8

asset :: Asset
asset = (PolicyID (scriptHashOfByte 11), AssetName "state")

policyHoldingsSpec :: Spec
policyHoldingsSpec = describe "policy holdings" $ do
    it
        "agrees with the raw test provider over the same multi-policy source"
        $ do
            chain <-
                newRawChain
                    ( ChainFacts
                        42
                        Nothing
                        emptyPParams
                        (Map.fromList policyOutputs)
                        Set.empty
                        syntheticTime
                    )
            advanceChain chain id
            actual <- Services.withLatest (rawChainProvider chain) $ \session -> fmap (fmap value) (outputs session (HoldingPolicy (fst asset)))
            actual `shouldBe` Right (take 3 policyOutputs)
    it "overlays staged policy holdings and removes spent outputs" $ do
        let first = case policyOutputs of
                pair : _ -> pair
                [] -> error "policy scenario is empty"
            spent = fst first
            transaction =
                mkBasicTx
                    ( mkBasicTxBody
                        & inputsTxBodyL .~ Set.singleton spent
                        & outputsTxBodyL .~ Seq.fromList (map snd policyOutputs)
                        & feeTxBodyL .~ Coin 1
                    )
            staged = StagedTransaction transaction [first] []
            created =
                [ (TxIn (keyOf transaction) (TxIx n), output)
                | (n, (_, output)) <- zip [0 ..] (take 3 policyOutputs)
                ]
            expected = sortOn fst (drop 1 (take 3 policyOutputs) <> created)
            actual =
                runIdentity
                    ( chainedAnswer
                        [staged]
                        (HoldingPolicy (fst asset))
                        (const (pure (Right (take 3 policyOutputs))))
                    )
        actual `shouldBe` Right expected
    it
        "returns every matching full output once across names, policies and pages"
        $ do
            (result, _, requests) <-
                readPolicyHoldings (const id) (HoldingPolicy (fst asset))
            result `shouldBe` Right (Right (take 3 policyOutputs))
            let listed = filter ((== "/policy_asset_list") . Client.rawPath) requests
                fetched = filter ((== "/asset_utxos") . Client.rawPath) requests
            map (queryParam "offset") listed `shouldBe` [Just "0", Just "2"]
            length fetched `shouldBe` 3
            forM_ fetched $ \request -> case Client.rawBody request of
                Wire.JsonBody (Object fields) -> case KM.lookup "_asset_list" fields of
                    Just (Array names) -> length names `shouldSatisfy` (<= 2)
                    _ -> expectationFailure "asset query has no list"
                _ -> expectationFailure "asset query is not JSON"
    it
        "composes policy holdings with address queries without duplication"
        $ do
            let query = AllOf (HoldingPolicy (fst asset) NE.:| [AtAddress payer])
            (result, _, _) <- readPolicyHoldings (const id) query
            result `shouldBe` Right (Right (take 3 policyOutputs))
    it "answers an unknown policy with no outputs and no asset reads" $ do
        (result, _, requests) <-
            readPolicyHoldings
                (const id)
                (HoldingPolicy (PolicyID (scriptHashOfByte 99)))
        result `shouldBe` Right (Right [])
        map Client.rawPath requests `shouldBe` ["/policy_asset_list"]
    it "fails when the policy listing exceeds its page ceiling" $ do
        (result, _, requests) <-
            readPolicyHoldingsConfig
                (Client.ClientConfig 2 1)
                (const id)
                (HoldingPolicy (fst asset))
        case result of
            Right (Left (BackendReadFailure reason)) -> reason `shouldSatisfy` Text.isInfixOf "PageCeiling"
            _ ->
                expectationFailure ("page ceiling did not refuse: " <> show result)
        length requests `shouldBe` 1
    forM_
        [Nothing, Just (String "zz"), Just (String (Text.replicate 33 "00"))]
        $ \badName ->
            it
                ("refuses a malformed asset name in the policy list: " <> show badName)
                $ do
                    let amend request answer
                            | Client.rawPath request == "/policy_asset_list" =
                                pageAnswer
                                    [object (maybe [] (\name -> ["asset_name" .= name]) badName)]
                                    0
                                    2
                            | otherwise = answer
                    (result, _, _) <- readPolicyHoldings amend (HoldingPolicy (fst asset))
                    case result of
                        Right (Left (BackendReadFailure reason)) -> reason `shouldSatisfy` Text.isInfixOf "CallPolicyAssetList"
                        _ ->
                            expectationFailure ("malformed name was accepted: " <> show result)
    forM_ [False, True] $ \omitAssets ->
        it
            ( "refuses an output answer without the requested policy; missing assets="
                <> show omitAssets
            )
            $ do
                let amend request answer
                        | Client.rawPath request == "/asset_utxos" =
                            let row = case outputRow (last policyOutputs) of
                                    Object fields ->
                                        Object
                                            ( (if omitAssets then KM.delete "asset_list" else id)
                                                (KM.insert "address" (String (Wire.renderAddress payer)) fields)
                                            )
                                    _ -> error "output is not an object"
                            in  pageAnswer [row] 0 2
                        | otherwise = answer
                (result, _, _) <- readPolicyHoldings amend (HoldingPolicy (fst asset))
                case result of
                    Right (Left (BackendReadFailure _)) -> pure ()
                    _ ->
                        expectationFailure ("foreign output was accepted: " <> show result)
    it
        "refuses duplicate names rather than accepting a shortened policy extent"
        $ do
            let amend request answer
                    | Client.rawPath request == "/policy_asset_list" =
                        pageAnswer (replicate 2 (object ["asset_name" .= ("" :: Text)])) 0 2
                    | otherwise = answer
            (result, _, _) <- readPolicyHoldings amend (HoldingPolicy (fst asset))
            case result of
                Right (Left (BackendReadFailure _)) -> pure ()
                _ ->
                    expectationFailure
                        ("duplicate policy names were accepted: " <> show result)
    it "refuses conflicting full outputs repeated across asset batches" $ do
        let amend request answer
                | Client.rawPath request == "/asset_utxos"
                , Wire.JsonBody (Object fields) <- Client.rawBody request
                , Just (Array names) <- KM.lookup "_asset_list" fields
                , length names == 1 =
                    let (reference, original) = policyOutputs !! 2
                        changed =
                            ( reference
                            , original
                                & valueTxOutL
                                    .~ MaryValue
                                        (Coin 1)
                                        ( MultiAsset
                                            (Map.singleton (fst asset) (Map.singleton (AssetName "b") 1))
                                        )
                            )
                        row = case outputRow changed of
                            Object output ->
                                Object
                                    (KM.insert "address" (String (Wire.renderAddress payer)) output)
                            _ -> error "output is not an object"
                    in  pageAnswer [row] 0 2
                | otherwise = answer
        (result, _, _) <- readPolicyHoldings amend (HoldingPolicy (fst asset))
        result
            `shouldBe` Right (Left (ConflictingOutput (fst (policyOutputs !! 2))))
    it
        "counts calls, rows and bytes from every actual policy and output page"
        $ do
            (result, events, requests) <-
                readPolicyHoldings (const id) (HoldingPolicy (fst asset))
            result `shouldBe` Right (Right (take 3 policyOutputs))
            let pages = [q | Exchanged q <- events, queryName q /= "network-time"]
                answers = map policyPage requests
                sizes =
                    [ BS.length (Client.answerBody a)
                    | ex <- answers
                    , Right a <- [Client.exchangeResult ex]
                    ]
            map queryName pages
                `shouldBe` map (Wire.callName . Client.rawCall) requests
            map queryWork pages
                `shouldBe` map (Just . Client.exchangeWork) answers
            length pages `shouldBe` 5
            sizes `shouldSatisfy` all (> 0)
            map queryEnd pages `shouldBe` map (Answered . Just) [2, 1, 2, 1, 1]
    forM_ ["/policy_asset_list", "/asset_utxos"] $ \route ->
        forM_ ["malformed", "truncated", "failed", "range"] $ \fault ->
            it
                ( "fails the whole read on a later "
                    <> Text.unpack route
                    <> " page that is "
                    <> Text.unpack fault
                )
                $ do
                    let corrupt request answer
                            | Client.rawPath request == route
                            , queryParam "offset" request == Just "2" = case fault of
                                "malformed" -> okJson [("content-range", "2-2/3")] "[{}]"
                                "truncated" -> okJson [("content-range", "2-2/3")] "["
                                "failed" -> Client.singleExchange (Right (Client.Answer 500 [] "unavailable"))
                                _ -> okJson [("content-range", "0-0/3")] "[]"
                            | otherwise = answer
                    (result, _, requests) <-
                        readPolicyHoldings corrupt (HoldingPolicy (fst asset))
                    case result of
                        Right (Left (BackendReadFailure reason)) ->
                            reason
                                `shouldSatisfy` Text.isInfixOf
                                    ( if route == "/asset_utxos"
                                        then "CallAssetUtxos"
                                        else "CallPolicyAssetList"
                                    )
                        _ -> expectationFailure ("partial answer escaped: " <> show result)
                    requests
                        `shouldSatisfy` any
                            (\r -> Client.rawPath r == route && queryParam "offset" r == Just "2")

-- The producer owns the complete multi-policy UTxO, including an empty asset
-- name and one output holding two requested names. No ledger admission claim.
policyOutputs :: Outputs
policyOutputs =
    [ (TxIn (keyOf producer) (TxIx index), output)
    | (index, output) <- zip [0 ..] produced
    ]
  where
    wanted = fst asset
    other = PolicyID (scriptHashOfByte 12)
    make assets =
        mkBasicTxOut
            payer
            ( MaryValue
                (Coin 5000000)
                (MultiAsset (Map.fromList [(p, Map.fromList ns) | (p, ns) <- assets]))
            )
    produced =
        [ make [(wanted, [(AssetName "", 1)]), (other, [(AssetName "x", 2)])]
        , make [(wanted, [(AssetName "a", 2)])]
        , make [(wanted, [(AssetName "a", 1), (AssetName "b", 1)])]
        , make [(other, [(AssetName "a", 1)])]
        ]
    producer = mkBasicTx (mkBasicTxBody & outputsTxBodyL .~ Seq.fromList produced)

readPolicyHoldings
    :: (Client.RawRequest -> Client.Exchange -> Client.Exchange)
    -> OutputQuery
    -> IO
        ( Either AcquireFailure (Either ReadFailure Outputs)
        , [BackendEvent]
        , [Client.RawRequest]
        )
readPolicyHoldings = readPolicyHoldingsConfig (Client.ClientConfig 2 10)

readPolicyHoldingsConfig
    :: Client.ClientConfig
    -> (Client.RawRequest -> Client.Exchange -> Client.Exchange)
    -> OutputQuery
    -> IO
        ( Either AcquireFailure (Either ReadFailure Outputs)
        , [BackendEvent]
        , [Client.RawRequest]
        )
readPolicyHoldingsConfig config amend query = do
    source <- timeSource
    events <- newIORef []
    requests <- newIORef []
    runtime <-
        newIORuntime
            (Tracer (\event -> modifyIORef' events (<> [event])))
            (const (pure ()))
    let transport = Client.Transport $ \request -> do
            modifyIORef' requests (<> [request])
            pure (amend request (policyPage request))
        provider =
            koiosProvider
                runtime
                (Network 1)
                (pure (Right source))
                (Client.Koios config transport)
    result <-
        acquire
            provider
            (Latest (Network 1))
            (\session -> fmap (fmap value) (outputs session query))
    (,,) result <$> readIORef events <*> readIORef requests

policyPage :: Client.RawRequest -> Client.Exchange
policyPage request = pageAnswer rows offset 2
  where
    offset = maybe 0 (read . Text.unpack) (queryParam "offset" request)
    rows = case Client.rawPath request of
        "/policy_asset_list"
            | queryParam "_asset_policy" request
                == Just (Wire.policyHex (fst asset)) ->
                [ object ["asset_name" .= Wire.assetNameHex name]
                | name <- [AssetName "", AssetName "a", AssetName "b"]
                ]
            | otherwise -> []
        "/address_utxos" -> map addressRow policyOutputs
        "/asset_utxos" ->
            [ addressRow pair
            | pair@(_, output) <- policyOutputs
            , let MaryValue _ (MultiAsset assets) = output ^. valueTxOutL
            , any
                ( \(p, names) ->
                    any
                        ( \(n, _) -> [Wire.policyHex p, Wire.assetNameHex n] `elem` requestedAssets
                        )
                        (Map.toList names)
                )
                (Map.toList assets)
            ]
        _ -> error "policy fixture received an unexpected endpoint"
    requestedAssets = case Client.rawBody request of
        Wire.JsonBody (Object fields) -> case KM.lookup "_asset_list" fields of
            Just value -> fromMaybe [] (decodeStrict' (LBS.toStrict (encode value)))
            _ -> []
        _ -> []
    addressRow pair = case outputRow pair of
        Object fields ->
            Object
                (KM.insert "address" (String (Wire.renderAddress payer)) fields)
        _ -> error "output is not an object"

keyOf :: ConwayTx -> TxId
keyOf tx = txIdTxBody (tx ^. bodyTxL)

-- Synthetic raw material: real ledger CBOR and hashes, with resolved inputs
-- derived from those bodies. These do not claim ledger admission or scripts.
dependentPair :: Bool -> (ConwayTx, ConwayTx, TxOut ConwayEra)
dependentPair carrying = choose [1 .. 10000]
  where
    tokenValue =
        MultiAsset (Map.singleton (fst asset) (Map.singleton (snd asset) 1))
    parentOutput =
        mkBasicTxOut
            payer
            ( MaryValue
                (Coin 5000000)
                (if carrying then tokenValue else MultiAsset Map.empty)
            )
    childOutput = mkBasicTxOut payer (MaryValue (Coin 4000000) tokenValue)
    pair salt =
        let parent =
                mkBasicTx
                    ( mkBasicTxBody
                        & outputsTxBodyL .~ Seq.singleton parentOutput
                        & feeTxBodyL .~ Coin salt
                    )
            child =
                mkBasicTx
                    ( mkBasicTxBody
                        & inputsTxBodyL .~ Set.singleton (TxIn (keyOf parent) (TxIx 0))
                        & outputsTxBodyL .~ Seq.singleton childOutput
                    )
        in  (parent, child, parentOutput)
    choose [] = error "could not construct opposite hash order"
    choose (salt : rest) =
        let candidate@(parent, child, _) = pair salt
        in  if Wire.txIdHex (keyOf child) < Wire.txIdHex (keyOf parent)
                then candidate
                else choose rest

runHistory
    :: TimeSource
    -> Client.Koios (State ProviderState)
    -> (Either HistoryFailure [TxId], ProviderState)
runHistory source client = runHistoryRange source client (HistoryRange Nothing Nothing)

runHistoryRange
    :: TimeSource
    -> Client.Koios (State ProviderState)
    -> HistoryRange
    -> (Either HistoryFailure [TxId], ProviderState)
runHistoryRange source client range = runState action initialProviderState
  where
    provider = koiosProvider stateRuntime (Network 1) (pure (Right source)) client
    consume stream =
        nextBlock stream >>= \case
            Left failure -> pure (Left failure)
            Right Nothing -> pure (Right [])
            Right (Just (block, rest)) ->
                fmap
                    (fmap (map historicalId (NE.toList (blockTransactions block)) <>))
                    (consume rest)
    action = do
        result <- acquire provider (Latest (Network 1)) $ \session ->
            history session asset range >>= \case
                Left failure -> pure (Left failure)
                Right stream -> consume stream

        pure
            ( either
                ( Left
                    . HistoryReadFailure
                    . BackendReadFailure
                    . TE.decodeUtf8
                    . LBS.toStrict
                    . encode
                    . show
                )
                id
                result
            )

synthetic
    :: (Monad m) => [(ConwayTx, Outputs)] -> [TxId] -> Client.Koios m
synthetic = syntheticAt []

syntheticAt
    :: (Monad m)
    => [Word64]
    -> [(ConwayTx, Outputs)]
    -> [TxId]
    -> Client.Koios m
syntheticAt heights transactions listed =
    Client.Koios (Client.ClientConfig 1 20) (recordedTransport fixtures)
  where
    -- Synthetic recordings are explicit, with bytes derived independently
    -- from complete ledger bodies. They use the shipping Recorded transport
    -- and single Wire decoder, and never assert on-chain admission.
    fixtures = FixtureSet "synthetic Koios 1.4.2 control" (map recorded requests)
    requests =
        [ (Client.rawRequest (uncurry Wire.assetTxsRequest asset))
            { Client.rawQuery =
                Wire.requestQuery (uncurry Wire.assetTxsRequest asset)
                    <> [ ("order", "block_height.asc,tx_hash.asc")
                       , ("offset", Text.pack (show index))
                       , ("limit", "1")
                       ]
            }
        | index <- [0 .. max 0 (length listed - 1)]
        ]
            <> [Client.rawRequest (Wire.txInfoRequest keys) | keys <- selections]
            <> [Client.rawRequest (Wire.txCborRequest keys) | keys <- selections]
    selections =
        concatMap
            permutations
            (filter (not . null) (subsequences (map (keyOf . fst) transactions)))
    recorded request = case answer request of
        Client.Exchange _ (Right response) _ ->
            Fixture
                (fixtureRequestOf request)
                "synthetic Koios 1.4.2 control"
                (UTCTime (fromGregorian 2026 10 5) 0)
                (bodySha256 (Client.answerBody response))
                response
        _ -> error "synthetic recording generator has no answer"
    heightOf key =
        Map.findWithDefault 20 key $
            Map.fromList
                (zip (map (keyOf . fst) transactions) heights)
    ordered = sortOn (\key -> (heightOf key, Wire.txIdHex key)) listed
    answer request = case Client.rawCall request of
        Wire.CallAssetTxs ->
            pageAnswer
                [ assetTxRow (Wire.txIdHex key) 500 (toInteger (heightOf key))
                | key <- ordered
                ]
                (offset request)
                1
        Wire.CallTxInfo ->
            okJson
                []
                ( jsonBytes
                    [ amendRow
                        (keyOf tx)
                        "block_height"
                        (toJSON (heightOf (keyOf tx)))
                        (infoRow tx inputs)
                    | (tx, inputs) <- transactions
                    , Wire.txIdHex (keyOf tx) `elem` asked request
                    ]
                )
        Wire.CallTxCbor ->
            okJson
                []
                ( jsonBytes
                    [ object
                        [ "tx_hash" .= Wire.txIdHex (keyOf tx)
                        , "cbor"
                            .= TE.decodeUtf8 (B16.encode (serialize' (eraProtVerHigh @ConwayEra) tx))
                        , "valid_contract" .= let IsValid valid = tx ^. isValidTxL in valid
                        ]
                    | (tx, _) <- transactions
                    , Wire.txIdHex (keyOf tx) `elem` asked request
                    ]
                )
        _ ->
            Client.singleExchange
                ( Left
                    (Client.NoRecording "synthetic history has no unrelated endpoint")
                )
    offset request = maybe 0 (read . Text.unpack) (queryParam "offset" request)

-- Synthetic query answers retain independently constructed outputs, including
-- deliberately conflicting identities. The production decoder sees raw JSON.
outputClient
    :: Outputs -> Outputs -> [ConwayTx] -> Client.Koios (State ProviderState)
outputClient addressOutputs assetOutputs producers =
    Client.Koios
        recordedConfig
        ( recordedTransport
            (FixtureSet "synthetic exact-output control" fixtures)
        )
  where
    page request =
        let raw = Client.rawRequest request
        in  raw
                { Client.rawQuery =
                    Client.rawQuery raw
                        <> [ ("order", "tx_hash.asc,tx_index.asc")
                           , ("offset", "0")
                           , ("limit", "20")
                           ]
                }
    addressRow pair = case outputRow pair of
        Object row ->
            Object (KM.insert "address" (String (Wire.renderAddress payer)) row)
        _ -> error "output row is not an object"
    answers =
        [
            ( page (Wire.addressUtxosRequest [payer])
            , pageAnswer (map addressRow addressOutputs) 0 20
            )
        ,
            ( page (Wire.assetUtxosRequest [asset])
            , pageAnswer (map addressRow assetOutputs) 0 20
            )
        ,
            ( page
                (Wire.assetUtxosRequest [(PolicyID (scriptHashOfByte 12), snd asset)])
            , pageAnswer [] 0 20
            )
        ]
            <> [ ( Client.rawRequest (Wire.txInfoRequest [keyOf tx])
                 , okJson [] (jsonBytes [infoRow tx []])
                 )
               | tx <- producers
               ]
    fixtures =
        [ Fixture
            (fixtureRequestOf request)
            "synthetic exact-output control"
            (UTCTime (fromGregorian 2026 10 5) 0)
            (bodySha256 (Client.answerBody answer))
            answer
        | (request, Client.Exchange _ (Right answer) _) <- answers
        ]

type PollState = (ProviderState, Integer, [Int])

pollProviderRuntime :: ProviderRuntime (State PollState)
pollProviderRuntime =
    stateRuntimeIn
        (\(state, _, _) -> state)
        (\state (_, now, bounds) -> (state, now, bounds))

-- A logical clock and bounds interpreter; no real sleep or external State
-- effects. The IO cancellation boundary is checked separately.
pollingRuntime
    :: Integer -> Confirmation.ConfirmationRuntime (State PollState)
pollingRuntime origin =
    Confirmation.ConfirmationRuntime
        { Confirmation.currentPosixMs = gets (\(_, now, _) -> now)
        , Confirmation.attemptWindowRead = fmap Right
        , Confirmation.pausePolling = \seconds ->
            modify'
                ( \(state, now, bounds) -> (state, now + toInteger seconds * 1000, bounds)
                )
        , Confirmation.boundedConfirmation = \tid bound action -> do
            started <- gets (\(_, now, _) -> now)
            modify' (\(state, now, bounds) -> (state, now, bounds <> [bound]))
            outcome <- action
            ended <- gets (\(_, now, _) -> now)
            let failure =
                    WaitFailure
                        SessionConfirmationWait
                        tid
                        (fromInteger (ended - origin) / 1000)
                        bound
            pure $ case outcome of
                Left deadline -> Left (failure (Just deadline))
                Right answer
                    | ended - started >= toInteger bound * 1000 -> Left (failure Nothing)
                    | otherwise -> Right answer
        }

-- Synthetic time-dependent raw responses pass through the actual shared
-- client/Wire and shipping constructor. An unrelated output is visible first.

{- | The most reads of a transaction a wait of 310 s may make: the schedule of the wait is one second, then doubling to five, then every five seconds, about 66 reads; a poll every second
would make 311.
-}
readsBound :: Int
readsBound = 70

-- | The reads a schedule of delays (seconds, from the first) makes until the bound (seconds).
readsOver :: (Int -> Int) -> Int -> Int
readsOver next bound = go 0 1
  where
    go elapsed delay
        | elapsed > bound = 0
        | otherwise = 1 + go (elapsed + delay) (next delay)

pollingClient
    :: ConwayTx -> Maybe Integer -> Integer -> Client.Koios (State PollState)
pollingClient = pollingClientTip id Nothing

-- | The polling client whose tip shows the chain as it was at the time the function gives for the clock: a chain that has stopped, or lags. Past the clock given, the tip read fails: the pure clock cannot interrupt a poll, so a poll that never ends is made to end.
pollingClientTip
    :: (Integer -> Integer)
    -> Maybe Integer
    -> ConwayTx
    -> Maybe Integer
    -> Integer
    -> Client.Koios (State PollState)
pollingClientTip tipOf failAfter target visibleAt genesisMs = Client.Koios recordedConfig (Client.Transport answer)
  where
    reference = TxIn (keyOf target) (TxIx 0)
    output = case toList (target ^. bodyTxL . outputsTxBodyL) of
        first : _ -> first
        [] -> error "empty polling control body"
    (other, _, otherOutput) = dependentPair False
    row pair = case outputRow pair of
        Object fields ->
            Object
                (KM.insert "address" (String (Wire.renderAddress payer)) fields)
        _ -> error "output row is not an object"
    answer request = do
        now <- gets (\(_, clock, _) -> clock)
        pure $ case Client.rawCall request of
            Wire.CallTip ->
                if maybe False (now >) failAfter
                    then
                        Client.singleExchange
                            ( Left
                                ( Client.NoRecording
                                    "the tip read failed past the clock the control allows"
                                )
                            )
                    else
                        okJson
                            []
                            ( jsonBytes
                                [ object
                                    [ "abs_slot" .= ((tipOf now - genesisMs) `div` 100)
                                    , "hash" .= Text.replicate 32 "ab"
                                    , "block_height" .= (1 :: Int)
                                    , "epoch_no" .= (0 :: Int)
                                    , "block_time" .= (tipOf now `div` 1000)
                                    ]
                                ]
                            )
            Wire.CallTxInfo ->
                okJson
                    []
                    (jsonBytes [infoRow target [] | maybe False (now >=) visibleAt])
            Wire.CallAddressUtxos ->
                pageAnswer
                    [ row pair
                    | pair <-
                        (TxIn (keyOf other) (TxIx 0), otherOutput)
                            : [(reference, output) | maybe False (now >=) visibleAt]
                    ]
                    0
                    20
            _ ->
                Client.singleExchange
                    (Left (Client.NoRecording "unexpected polling endpoint"))

asked :: Client.RawRequest -> [Text]
asked request = case Client.rawBody request of
    Wire.JsonBody (Object body) -> case KM.lookup "_tx_hashes" body of
        Just (Array keys) -> [key | String key <- toList keys]
        _ -> []
    _ -> []

jsonBytes :: [Value] -> BS.ByteString
jsonBytes = LBS.toStrict . encode

infoRow :: ConwayTx -> Outputs -> Value
infoRow tx inputs =
    object
        [ "tx_hash" .= Wire.txIdHex (keyOf tx)
        , "block_height" .= (20 :: Int)
        , "inputs" .= map outputRow inputs
        , "reference_inputs" .= ([] :: [Value])
        , "outputs"
            .= zipWith
                (\index output -> outputRow (TxIn (keyOf tx) (TxIx index), output))
                [0 ..]
                (toList (tx ^. bodyTxL . outputsTxBodyL))
        , "valid_contract" .= let IsValid valid = tx ^. isValidTxL in valid
        ]

outputRow :: (TxIn, TxOut ConwayEra) -> Value
outputRow (TxIn key (TxIx index), output) =
    let MaryValue (Coin lovelace) (MultiAsset assets) = output ^. valueTxOutL
    in  object
            [ "tx_hash" .= Wire.txIdHex key
            , "tx_index" .= index
            , "payment_addr" .= object ["bech32" .= Wire.renderAddress payer]
            , "value" .= show lovelace
            , "asset_list"
                .= [ object
                        [ "policy_id" .= Wire.policyHex policy
                        , "asset_name" .= Wire.assetNameHex name
                        , "quantity" .= show quantity
                        ]
                   | (policy, names) <- Map.toList assets
                   , (name, quantity) <- Map.toList names
                   ]
            ]

-- Changes here are explicit synthetic raw-source faults, never an override
-- of decoded facts or of the constructor's invariant decision.
amendHistory
    :: Wire.Call
    -> ([Value] -> [Value])
    -> Client.Koios (State ProviderState)
    -> Client.Koios (State ProviderState)
amendHistory call amend client =
    client
        { Client.koiosTransport = Client.Transport $ \request -> do
            response <- Client.exchange (Client.koiosTransport client) request
            pure $
                if Client.rawCall request /= call
                    then response
                    else
                        response
                            { Client.exchangeResult = fmap change (Client.exchangeResult response)
                            }
        }
  where
    change answer = case decodeStrict' (Client.answerBody answer) of
        Just rows -> answer{Client.answerBody = jsonBytes (amend rows)}
        Nothing -> error "synthetic history response is not a JSON row list"

amendRow :: TxId -> AesonKey.Key -> Value -> Value -> Value
amendRow key field replacement (Object fields)
    | KM.lookup "tx_hash" fields == Just (String (Wire.txIdHex key)) =
        Object (KM.insert field replacement fields)
amendRow _ _ _ row = row

retainHistory
    :: FilePath -> Either HistoryFailure [TxId] -> ProviderState -> IO ()
retainHistory name result state =
    persist name $
        object
            [ "result" .= show result
            , "events" .= map eventJson (providerEvents state)
            ]
