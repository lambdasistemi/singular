{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TemplateHaskell #-}
-- The splice runs while this module compiles and makes GHC load the shared
-- libraries of the suite's dependencies; one of them is not on the loader path
-- of every build environment, and nothing here uses its symbols.
{-# OPTIONS_GHC -Wno-missed-extra-shared-lib #-}

{- |
Module      : Singular.Registry.SessionSitesSpec
Description : Every place that sets a session's exact read is accounted for
License     : Apache-2.0

A session wrapper that rewrites the exact read by a record update, and
leaves the several-reference read pointing at the session it wrapped, serves
the unwrapped answer. This suite discovers every place in the package
sources that sets the @outputs@ field of the ledger-provider session and
requires each to be classified: a new wrapper cannot appear unnoticed, and a
classified site that disappears cannot stay on the list.

The scan reads source text, so it only proposes the extent. Each classified
site is exercised by behavioural tests in
"Singular.Registry.ReferencedOutputsSpec" or is a fixture that supplies no
batch read at all; the controls below prove the scan finds what it must and
ignores what it must.
-}
module Singular.Registry.SessionSitesSpec (spec) where

import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Test.Hspec

import Singular.Registry.EmbedSources (embedHaskellSources)
import Singular.Registry.SessionSites (Kind (..), outputSites)

-- | What a reviewer decided about a site that sets the exact read.
data Disposition
    = {- | rewrites the exact read and the batch read together; exercised
      by "Singular.Registry.ReferencedOutputsSpec"
      -}
      Carries
    | -- | builds a session and supplies the batch read itself
      Builds
    | -- | rewrites only answers the batch read does not depend on
      AnswersAlike Text
    | {- | updates the empty fixture session with a world whose exact read
      never answers an output reference, so the batch read can stay its
      explicit refusal without disagreeing with it; a world that does
      answer one supplies the batch read over its exact read ('Carries')
      -}
      World
    | {- | a test double over a real session, for a consumer that does not
      read several references at once
      -}
      Double Text

type Site = (FilePath, Text, Kind)

classified :: Map Site (Int, Disposition)
classified =
    Map.fromList
        [
            (
                ( "lib/Singular/Provider/Koios/Provider.hs"
                , "koiosProvider"
                , Construction
                )
            , (1, Builds)
            )
        ,
            ( ("lib/Singular/Registry/Lifecycle.hs", "fundingView", Update)
            , (1, AnswersAlike "only the answers of address queries are filtered")
            )
        ,
            (
                ( "local-services/Singular/Registry/ChainedView.hs"
                , "chainedSession"
                , Update
                )
            , (1, Carries)
            )
        ,
            (
                ( "local-services/Singular/Registry/ProviderTrace.hs"
                , "tracedLedgerProvider"
                , Update
                )
            , (1, Carries)
            )
        ,
            (
                ( "local-services/Singular/Registry/SessionEvidence.hs"
                , "observeSession"
                , Update
                )
            , (1, Carries)
            )
        ,
            ( ("test/Singular/CLI/BundleCheckSpec.hs", "capabilitiesOf", Update)
            , (1, Double "counts the exact queries a bundle check makes")
            )
        ,
            ( ("test/Singular/CLI/InspectSpec.hs", "inspectPolicy", Update)
            , (1, World)
            )
        ,
            ( ("test/Singular/CLI/InspectSpec.hs", "withReader", Update)
            , (1, World)
            )
        ,
            ( ("test/Singular/CLI/StateCommandSpec.hs", "lyingAbout", Update)
            , (1, Double "adds a script carrier to the answer of one query")
            )
        ,
            ( ("test/Singular/Provider/Koios/ProviderSpec.hs", "spec", Update)
            , (1, Double "makes every exact read refuse")
            )
        ,
            (
                ( "test/Singular/Registry/DeploymentSpec.hs"
                , "providerServing"
                , Update
                )
            , (1, Double "adds script carriers to the answer of one query")
            )
        ,
            (
                ( "test/Singular/Registry/RawChainFixture.hs"
                , "rawChainProvider"
                , Update
                )
            , (1, Carries)
            )
        ,
            (
                ( "test/Singular/Registry/ReferencedOutputsSpec.hs"
                , "failureSpec"
                , Update
                )
            ,
                ( 1
                , Double "refuses every read, to show the agreement property can fail"
                )
            )
        , (("test/Singular/Registry/ReaderSpec.hs", "spec", Update), (2, World))
        ,
            (
                ( "test/Singular/Registry/SessionServicesSpec.hs"
                , "rawSession"
                , Construction
                )
            , (1, Builds)
            )
        ,
            (
                ( "test/Singular/Registry/StubSession.hs"
                , "servingSessionWithId"
                , Update
                )
            , (1, Carries)
            )
        ,
            ( ("test/Singular/Registry/StubSession.hs", "stubSession", Construction)
            , (1, Builds)
            )
        ,
            (
                ( "test/Singular/Registry/StubSession.hs"
                , "withAddressOutputs"
                , Update
                )
            , (1, Carries)
            )
        ,
            (
                ( "test/Singular/Registry/StubSession.hs"
                , "withResolvedOutputs"
                , Update
                )
            , (1, Carries)
            )
        ,
            ( ("test/Singular/State/StateFoldSpec.hs", "discoverWithOrder", Update)
            , (1, Double "reorders the exact answers")
            )
        ,
            ( ("test/Singular/State/StateFoldSpec.hs", "spec", Update)
            , (2, Double "counts and withholds exact answers")
            )
        ,
            ( ("test/Singular/State/StatePublicationSpec.hs", "spec", Update)
            , (4, Double "falsifies the answer of one query")
            )
        ,
            (
                ( "test/local-services-record/ConfirmationProbe.hs"
                , "probeConfirmation"
                , Construction
                )
            , (1, Builds)
            )
        ]

{- | The sources of the package, read while this suite was compiled: the
root is the package directory, and a missing one is a compile error.
-}
sources :: [(FilePath, Text)]
sources =
    [ (path, TE.decodeUtf8 bytes)
    | (path, bytes) <- $(embedHaskellSources ["."])
    ]

spec :: Spec
spec = describe "every place that sets a session's exact read" $ do
    describe "the scan" $ do
        it "finds a record update and a record construction" $ do
            outputSites
                [
                    ( "a.hs"
                    , T.unlines
                        [ "import Singular.Registry.LedgerProvider"
                        , "wrap s = s{outputs = f}"
                        , "build = Session { outputs = g, other = 1 }"
                        ]
                    )
                ]
                `shouldBe` Map.fromList
                    [ (("a.hs", "wrap", Update), 1)
                    , (("a.hs", "build", Construction), 1)
                    ]
        it "finds an update written over several lines, under an alias" $ do
            outputSites
                [
                    ( "b.hs"
                    , T.unlines
                        [ "import Singular.Registry.LedgerProvider qualified as LP"
                        , "wrap session ="
                        , "    session"
                        , "        { LP.sessionTracer = t"
                        , "        , LP.outputs = \\query -> g query"
                        , "        }"
                        ]
                    )
                ]
                `shouldBe` Map.fromList [(("b.hs", "wrap", Update), 1)]
        it "counts every site of one binding" $ do
            outputSites
                [
                    ( "c.hs"
                    , T.unlines
                        [ "import Singular.Registry.LedgerProvider"
                        , "spec = do"
                        , "    a s = s{outputs = f}"
                        , "    b s = s{outputs = g}"
                        ]
                    )
                ]
                `shouldBe` Map.fromList [(("c.hs", "spec", Update), 2)]
        it "ignores comments, strings, local names and another module's alias" $ do
            outputSites
                [
                    ( "d.hs"
                    , T.unlines
                        [ "import Singular.Registry.LedgerProvider"
                        , "import Singular.Registry.SessionIO qualified as Cage"
                        , "-- s{outputs = f}"
                        , "{- s{outputs = f} -}"
                        , "note = \"s{outputs = f}\""
                        , "local = let outputs = 1 in outputs"
                        , "other s = s{Cage.outputs = f}"
                        , "outputs = 2"
                        ]
                    )
                ]
                `shouldBe` Map.empty
        it "ignores a source that imports a different module for the field" $ do
            outputSites
                [("e.hs", T.unlines ["module E where", "f s = s{outputs = g}"])]
                `shouldBe` Map.empty
    it "reads some sources" $ do
        length sources `shouldSatisfy` (> 100)
    it "notices a site the table does not classify" $ do
        let extra =
                ( "extra.hs"
                , T.unlines
                    [ "import Singular.Registry.LedgerProvider"
                    , "wrap s = s{outputs = f}"
                    ]
                )
        outputSites (extra : sources) `shouldNotBe` Map.map fst classified
    it "notices a classified site that is no longer in the sources" $ do
        let without =
                filter
                    ((/= "test/Singular/Registry/StubSession.hs") . fst)
                    sources
        outputSites without `shouldNotBe` Map.map fst classified
    it
        "classifies every discovered site, and discovers every classified site"
        $ do
            outputSites sources `shouldBe` Map.map fst classified
