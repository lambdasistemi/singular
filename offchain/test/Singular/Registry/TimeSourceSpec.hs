{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.TimeSourceSpec
Description : Where the pinned network time comes from, and how it is refused
License     : Apache-2.0

The preprod time source ships with the program; a private network states its
own. A source that cannot be read is refused by the class of its failure:
no path and no file content reaches a refusal, the facts or the trace.
-}
module Singular.Registry.TimeSourceSpec (spec) where

import Control.Monad (forM_, void)
import Control.Tracer (nullTracer)
import Data.Aeson (Value (..), encode)
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString qualified as BS
import Data.List (isInfixOf)
import Data.Maybe (fromJust)
import Data.Text qualified as T
import System.Directory (createDirectoryIfMissing)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.LedgerProvider
import Singular.Registry.NetworkTime (NetworkTimeFailure (..))
import Singular.Registry.NetworkTimeSpec (loadNetworkFixture)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.SessionEvidence (FactRecord (..))
import Singular.Registry.Terminal (newCapabilities)
import Singular.Registry.TimeSource
    ( TimeSource (..)
    , loadPinnedSource
    )
import Singular.Testing.FakeService
import Singular.Testing.Recorded (loadFixtureSet)

spec :: Spec
spec = describe "the pinned time source" $ do
    it
        "is the reviewed packaged bytes on preprod and must be given elsewhere"
        $ do
            (manifest, genesis, eras, _) <- loadNetworkFixture "preprod"
            loaded <- loadPinnedSource 1 Nothing
            case loaded of
                Right (TimeSource actualManifest actualGenesis actualEras) -> do
                    actualManifest `shouldBe` manifest
                    actualGenesis `shouldBe` genesis
                    actualEras `shouldBe` eras
                Left failure -> expectationFailure (show failure)
            absent <- loadPinnedSource 42 Nothing
            void absent
                `shouldBe` Left (NetworkTimeRefusal (UnknownTimeNetwork 42))

    it "names an unreadable source by the class of its failure" $
        withSystemTempDirectory "time-source" $
            \directory -> do
                missing <- loadPinnedSource 42 (Just (directory </> "absent"))
                void missing
                    `shouldBe` Left
                        (BackendReadFailure "time source unreadable: does not exist")
                let garbled = directory </> "garbled"
                createDirectoryIfMissing True garbled
                forM_
                    [ "time-manifest.json"
                    , "shelley-genesis.json"
                    , "era-history.cbor"
                    ]
                    $ \name ->
                        BS.writeFile
                            (garbled </> name)
                            "SYNTHETIC-MANIFEST-d57a30 is no document"
                unreadable <- loadPinnedSource 42 (Just garbled)
                void unreadable
                    `shouldBe` Left
                        (NetworkTimeRefusal (TimeSourceMismatch "time manifest"))

    it
        "leaves no path of the machine in the refusal, the facts or the trace"
        $ withSystemTempDirectory "time-source"
        $ \directory -> do
            loaded <- loadFixtureSet "test/fixtures/exchanges/preprod"
            set <- either (fail . show) pure loaded
            let marker = "SYNTHETIC-PATH-MARKER-5b21e0"
            withFakeService (replayFixtures set) $ \url _ -> do
                capabilities <-
                    newCapabilities
                        nullTracer
                        ProviderSettings
                            { providerUrl = fromJust (providerAddress (T.unpack url))
                            , providerMagic = 1
                            , providerTokenFile = Nothing
                            , providerTimeDirectory =
                                Just (directory </> marker)
                            }
                let (network, provider) = capReads capabilities
                result <-
                    acquire provider (Latest network) $ \session -> do
                        during <- fmap void (networkTime session)
                        pure (session, during)
                (session, during) <-
                    either (fail . show) pure result
                case during of
                    Left (BackendReadFailure reason) ->
                        reason
                            `shouldBe` "time source unreadable: does not exist"
                    other ->
                        expectationFailure
                            ("the source was not refused: " <> show other)
                facts <- capFacts capabilities
                trace <- capTrace capabilities
                -- collected above, before this read adds a refusal of its own
                later <- fmap void (networkTime session)
                later `shouldBe` Left (ReleasedSession (sessionId session))
                let kinds =
                        [ kind
                        | Object fields <- trace
                        , Just (String kind) <- [KM.lookup "kind" fields]
                        ]
                    asked =
                        [ call
                        | Object fields <- trace
                        , KM.lookup "kind" fields == Just (String "operation")
                        , Just (String call) <- [KM.lookup "call" fields]
                        ]
                [ factVerdict fact
                  | fact <- facts
                  , factQuery fact == "Validated pinned time context"
                  ]
                    `shouldBe` ["Refused"]
                filter (== "time-source-refusal") kinds
                    `shouldBe` ["time-source-refusal"]
                -- nothing but the provider's profile was asked for
                asked `shouldBe` ["profile"]
                forM_
                    [ show during
                    , show facts
                    , show (encode trace)
                    , show (encode facts)
                    ]
                    $ \public -> public `shouldNotSatisfy` isInfixOf marker
