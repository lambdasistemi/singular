{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

{- | Retained generic raw-source and common time obligations. Original
atomic node/indexer requirements are published uncovered by ContractSuite;
their removed mechanics are not renamed into this fixture.
-}
module Singular.Registry.ProviderSpec (spec) where

import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Ledger.Api.PParams (emptyPParams)
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value (AssetName (..), PolicyID (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Control.Exception (ErrorCall (..), throwIO, try)
import Control.Monad (void)
import Control.Tracer (Tracer (..))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromJust, mapMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Singular.CLI.Trace
    ( Event (..)
    , How (..)
    , Trace (..)
    , renderJsonLine
    )
import Singular.Registry.ContractMemory (memoryHarness)
import Singular.Registry.ContractSuite (contractSuite)
import Singular.Registry.Evidence (unverifiedVerifier, value)
import Singular.Registry.LedgerProvider
    ( Acquisition (..)
    , Asset
    , HistoryFailure (..)
    , LedgerProvider (..)
    , Network (..)
    , PathEnd (..)
    , ReadFailure (..)
    , Session (..)
    , SubmitResult (..)
    , TipObservation (..)
    , TokenPath (..)
    )
import Singular.Registry.NetworkTime (NetworkTimeFailure (..))
import Singular.Registry.ProviderTrace (tracedLedgerProvider)
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , advanceChain
    , loseConnection
    , newRawChain
    , rawChainProvider
    )
import Singular.Registry.SessionEvidence
    ( FactRecord (..)
    , observeProvider
    )
import Singular.Registry.SessionIO qualified as Services
import Singular.Registry.SessionServices qualified as Common
import Singular.Registry.StubSession (stubSession)
import Singular.Registry.SyntheticTime (syntheticTime)
import Test.Hspec

spec :: Spec
spec = describe
    "generic raw sessions and original uncovered node requirements"
    $ do
        contractSuite memoryHarness
        it
            "the raw network read retains source loss and released-session failures"
            $ do
                chain <- newRawChain genesis
                advanceChain chain id
                escaped <- Services.withLatest (rawChainProvider chain) $ \session -> do
                    fmap (fmap value) (servedNetwork session)
                        `shouldReturn` Right (Network (csNetwork genesis))
                    pure session
                fmap (fmap value) (servedNetwork escaped)
                    `shouldReturn` Left (ReleasedSession (sessionId escaped))
                Services.withLatest (rawChainProvider chain) $ \session -> do
                    loseConnection chain
                    fmap (fmap value) (servedNetwork session)
                        `shouldReturn` Left (BackendReadFailure "ViewConnectionLost")
        it
            "each raw fixture mutation advances its observed tip without establishing binding"
            $ do
                chain <- newRawChain genesis
                advanceChain chain id
                first <- Services.withLatest (rawChainProvider chain) Services.tip
                advanceChain chain id
                second <- Services.withLatest (rawChainProvider chain) Services.tip
                observedSlot second `shouldBe` succ (observedSlot first)
                observedHash second `shouldNotBe` observedHash first
        it
            "common time keeps original rounding and extends the pinned final era"
            $ do
                chain <- newRawChain genesis
                advanceChain chain id
                Services.withLatest (rawChainProvider chain) $ \session -> do
                    Common.floorSlot session 5_010 `shouldReturn` Right (SlotNo 5)
                    Common.ceilingSlot session 5_010 `shouldReturn` Right (SlotNo 6)
                    Common.slotStart session (SlotNo 6) `shouldReturn` Right 6_000
                    Common.floorSlot session 4_320_000_000_000
                        `shouldReturn` Right (SlotNo 4_320_000_000)
        it
            "common time preserves actual source loss and wrong time network as distinct refusals"
            $ do
                chain <- newRawChain genesis
                advanceChain chain id
                Services.withLatest (rawChainProvider chain) $ \session -> do
                    loseConnection chain
                    Common.floorSlot session 5_000
                        `shouldReturn` Left
                            (Common.ServiceReadFailure (BackendReadFailure "ViewConnectionLost"))
                wrong <- newRawChain genesis{csNetwork = 1}
                advanceChain wrong id
                Services.withLatest (rawChainProvider wrong) $ \session ->
                    Common.floorSlot session 5_000
                        `shouldReturn` Left (Common.ServiceTimeFailure (WrongTimeNetwork 1 42))
        it "common time refuses released raw scope with its actual identity" $ do
            chain <- newRawChain genesis
            advanceChain chain id
            escaped <- Services.withLatest (rawChainProvider chain) pure
            Common.floorSlot escaped 5_000
                `shouldReturn` Left (Common.ServiceReadFailure (ReleasedSession (sessionId escaped)))
        it
            "the narrated trace names the refusal a provider returns as a value beside its class, and names none for an answered read or a thrown exception"
            $ do
                recorded <- newIORef []
                let refusal = BackendReadFailure "fixture refuses the served network"
                    session =
                        stubSession
                            { servedNetwork = pure (Left refusal)
                            , networkTime = throwIO (ErrorCall "producer CRED-7f3a9")
                            }
                    provider =
                        tracedLedgerProvider
                            "fixture"
                            (Tracer (\event -> modifyIORef' recorded (event :)))
                            LedgerProvider
                                { acquire = \_ action -> Right <$> action session
                                , submitTx = \_ _ -> pure (SubmitFailed "unused")
                                }
                result <-
                    acquire provider (Latest (Network 42)) $ \s -> do
                        void (servedNetwork s)
                        void (tipObservation s)
                        try (networkTime s)
                case result of
                    Right (Left (failure :: ErrorCall)) ->
                        show failure `shouldBe` "producer CRED-7f3a9"
                    _ ->
                        expectationFailure "the thrown read was not rethrown to its caller"
                rendered <-
                    map (renderJsonLine . Trace [] . How . Read)
                        . reverse
                        <$> readIORef recorded
                let queries = mapMaybe Aeson.decodeStrict rendered :: [Aeson.Object]
                    text key row = case KeyMap.lookup key row of
                        Just (Aeson.String t) -> Just t
                        _ -> Nothing
                    lineOf name = [row | row <- queries, text "name" row == Just (name :: Text)]
                map (text "refusal") (lineOf "servedNetwork")
                    `shouldBe` [Just (T.pack (show refusal))]
                map (text "errorClass") (lineOf "servedNetwork")
                    `shouldBe` [Just "BackendReadFailure"]
                map (text "outcome") (lineOf "tip") `shouldBe` [Just "answered"]
                map (text "refusal") (lineOf "tip") `shouldBe` [Nothing]
                map (text "errorClass") (lineOf "networkTime")
                    `shouldBe` [Just "ErrorCall"]
                map (text "refusal") (lineOf "networkTime") `shouldBe` [Nothing]
                BS.concat rendered `shouldNotSatisfy` BS.isInfixOf "CRED-7f3a9"
        it "the trace and the recorded facts name the token path read" $ do
            traced <- newIORef []
            recorded <- newIORef []
            let refusal = HistoryWalkRefused "fixture refuses the path"
                answering found =
                    stubSession{tokenPath = \_ _ -> pure found}
                providerOf session =
                    observeProvider
                        unverifiedVerifier
                        (\fact -> modifyIORef' recorded (fact :))
                        $ tracedLedgerProvider
                            "fixture"
                            (Tracer (\event -> modifyIORef' traced (event :)))
                            LedgerProvider
                                { acquire = \_ action ->
                                    Right <$> action session
                                , submitTx = \_ _ ->
                                    pure (SubmitFailed "unused")
                                }
                reading found =
                    acquire
                        (providerOf (answering found))
                        (Latest (Network 42))
                        (\s -> tokenPath s pathAsset [])
                        >>= either (fail . show) pure
            answered <- reading (Right (TokenPath MintReached []))
            fmap pathEnd answered `shouldBe` Right MintReached
            refused <- reading (Left refusal)
            void refused `shouldBe` Left refusal
            facts <- reverse <$> readIORef recorded
            map (T.isPrefixOf "Token path" . factQuery) facts
                `shouldBe` [True, True]
            map factVerdict facts `shouldBe` ["Unverified", "Refused"]
            rendered <-
                map (renderJsonLine . Trace [] . How . Read) . reverse
                    <$> readIORef traced
            [ KeyMap.lookup "name" row
              | Just row <- map Aeson.decodeStrict rendered
              ]
                `shouldBe` replicate 2 (Just (Aeson.String "tokenPath"))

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

pathAsset :: Asset
pathAsset =
    ( PolicyID (ScriptHash (fromJust (hashFromBytes (BS.replicate 28 7))))
    , AssetName "t"
    )
