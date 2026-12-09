{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.SessionSitesSpec
Description : Every place that sets a session's exact read is accounted for
License     : Apache-2.0

A session wrapper that rewrites the exact read by a record update, and
leaves the several-reference read pointing at the session it wrapped, serves
the unwrapped answer. This suite discovers every place in the
repository's Haskell sources, in every package, that sets the @outputs@ field
of the ledger-provider session and requires each to be classified: a new wrapper cannot appear unnoticed, and a
classified site that disappears cannot stay on the list.

The scan reads source text, so it only proposes the extent. Each classified
site is exercised by behavioural tests in
"Singular.Registry.ReferencedOutputsSpec" or is a fixture that supplies no
batch read at all; the controls below prove the scan finds what it must and
ignores what it must.
-}
module Singular.Registry.SessionSitesSpec (spec) where

import Control.Monad (filterM, forM, forM_, unless)
import Data.List (isPrefixOf, sort)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as TIO
import System.Directory
    ( doesDirectoryExist
    , doesFileExist
    , listDirectory
    )
import System.Environment (lookupEnv)
import System.FilePath (takeExtension, (</>))
import Test.Hspec

import Singular.Registry.SessionSites
    ( Batch (..)
    , Kind (..)
    , outputSites
    , packageDirectories
    , unscannedPackages
    )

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
      World Text
    | {- | a test double over a real session, for a consumer that does not
      read several references at once
      -}
      Double Text

type Site = (FilePath, Text, Kind)

-- | One row: the file, the binding, how it sets the field, how many sites, what was decided.
row
    :: FilePath
    -> Text
    -> Kind
    -> Int
    -> Disposition
    -> (Site, (Int, Disposition))
row file binding kind count disposition = ((file, binding, kind), (count, disposition))

{- | Every site, from the repository root. The table is a reviewer's
decision about what the scan discovers; the scan is what keeps it complete.
-}
classified :: Map Site (Int, Disposition)
classified =
    Map.fromList
        [ row
            "offchain/lib/Singular/Provider/Koios/Provider.hs"
            "koiosProvider"
            Construction
            1
            Builds
        , row
            "offchain/lib/Singular/Registry/Lifecycle.hs"
            "fundingView"
            Update
            1
            (AnswersAlike "only the answers of address queries are filtered")
        , row
            "offchain/local-services/Singular/Registry/ChainedView.hs"
            "chainedSession"
            Update
            1
            Carries
        , row
            "offchain/local-services/Singular/Registry/ProviderTrace.hs"
            "tracedLedgerProvider"
            Update
            1
            Carries
        , row
            "offchain/local-services/Singular/Registry/SessionEvidence.hs"
            "observeSession"
            Update
            1
            Carries
        , row
            "offchain/test/Singular/CLI/BundleCheckSpec.hs"
            "capabilitiesOf"
            Update
            1
            (Double "counts the exact queries a bundle check makes")
        , row
            "offchain/test/Singular/CLI/InspectSpec.hs"
            "inspectPolicy"
            Update
            1
            (World "its exact read answers no output reference")
        , row
            "offchain/test/Singular/CLI/InspectSpec.hs"
            "withReader"
            Update
            1
            (World "its exact read answers no output reference")
        , row
            "offchain/test/Singular/CLI/StateCommandSpec.hs"
            "lyingAbout"
            Update
            1
            (AnswersAlike "only the answer to a script-carrier query is falsified")
        , row
            "offchain/test/Singular/Provider/Koios/ProviderSpec.hs"
            "spec"
            Update
            1
            (Double "makes every exact read refuse")
        , row
            "offchain/test/Singular/Registry/DeploymentSpec.hs"
            "providerServing"
            Update
            1
            (AnswersAlike "only script-carrier queries are answered differently")
        , row
            "offchain/test/Singular/Registry/RawChainFixture.hs"
            "rawChainProvider"
            Update
            1
            Carries
        , row
            "offchain/test/Singular/Registry/ReaderSpec.hs"
            "spec"
            Update
            2
            (World "its exact read answers no output reference")
        , row
            "offchain/test/Singular/Registry/ReferencedOutputsSpec.hs"
            "failureSpec"
            Update
            1
            Carries
        , row
            "offchain/test/Singular/Registry/SessionServicesSpec.hs"
            "rawSession"
            Construction
            1
            Builds
        , row
            "offchain/test/Singular/Registry/StubSession.hs"
            "servingSessionWithId"
            Update
            1
            Carries
        , row
            "offchain/test/Singular/Registry/StubSession.hs"
            "stubSession"
            Construction
            1
            Builds
        , row
            "offchain/test/Singular/Registry/StubSession.hs"
            "withAddressOutputs"
            Update
            1
            Carries
        , row
            "offchain/test/Singular/Registry/StubSession.hs"
            "withResolvedOutputs"
            Update
            1
            Carries
        , row
            "offchain/test/Singular/State/StateFoldSpec.hs"
            "discoverWithOrder"
            Update
            1
            (Double "reorders the exact answers")
        , row
            "offchain/test/Singular/State/StateFoldSpec.hs"
            "spec"
            Update
            2
            (Double "counts and withholds exact answers")
        , row
            "offchain/test/Singular/State/StatePublicationSpec.hs"
            "spec"
            Update
            4
            (AnswersAlike "only the answer to a script-carrier query is falsified")
        , row
            "offchain/test/local-services-record/ConfirmationProbe.hs"
            "probeConfirmation"
            Construction
            1
            Builds
        , row
            "applications/open-datum/offchain/test/Singular/Application/OpenDatum/ClosedModeSpec.hs"
            "stubSessionFor"
            Update
            1
            Carries
        , row
            "applications/open-datum/offchain/test/Singular/Application/OpenDatum/ReaderSpec.hs"
            "historySpec"
            Update
            1
            (Double "records which exact reads the reader makes")
        , row
            "applications/open-datum/offchain/test/Singular/Application/OpenDatum/ReaderSpec.hs"
            "inspectPolicy"
            Update
            1
            (World "its exact read answers no output reference")
        , row
            "applications/open-datum/offchain/test/Singular/Application/OpenDatum/RecoverySpec.hs"
            "withSyntheticSavedRegistry"
            Update
            1
            (AnswersAlike "only the holder of one asset answers differently")
        , row
            "applications/open-datum/offchain/test/Singular/Application/OpenDatum/RequestCommandSpec.hs"
            "holdersAnswering"
            Update
            1
            (AnswersAlike "only the holders of one policy answer differently")
        , row
            "applications/open-datum/offchain/test/Singular/Application/OpenDatum/RequestTerminationFoldSpec.hs"
            "publicOnly"
            Update
            1
            (AnswersAlike "only address queries are checked")
        , row
            "applications/open-datum/offchain/test/Singular/Application/OpenDatum/RequestWorld.hs"
            "chainSession"
            Update
            1
            Carries
        , row
            "applications/open-datum/offchain/test/Singular/Application/OpenDatum/StateTokenFixture.hs"
            "chainSession"
            Update
            1
            Carries
        , row
            "applications/open-datum/offchain/test/Singular/Registry/RawChainFixture.hs"
            "rawChainProvider"
            Update
            1
            Carries
        , row
            "applications/open-datum/offchain/test/Singular/Registry/StubSession.hs"
            "servingSessionWithId"
            Update
            1
            Carries
        , row
            "applications/open-datum/offchain/test/Singular/Registry/StubSession.hs"
            "stubSession"
            Construction
            1
            Builds
        , row
            "applications/open-datum/offchain/test/Singular/Registry/StubSession.hs"
            "withAddressOutputs"
            Update
            1
            Carries
        , row
            "applications/open-datum/offchain/test/Singular/Registry/StubSession.hs"
            "withResolvedOutputs"
            Update
            1
            Carries
        ]

-- | Whether a disposition has the record that sets the exact read also set the batch read.
supplies :: Disposition -> Batch
supplies = \case
    Carries -> WithBatchRead
    Builds -> WithBatchRead
    _ -> WithoutBatchRead

-- | The reason a disposition gives for withholding the batch read.
reasonOf :: Disposition -> Text
reasonOf = \case
    AnswersAlike reason -> reason
    World reason -> reason
    Double reason -> reason
    _ -> ""

{- | The sites the table says exist: each with the batch read the record
is said to set, which the scan derives from the source and must agree with.
-}
expectedSites :: Map (FilePath, Text, Kind, Batch) Int
expectedSites =
    Map.fromList
        [ ((file, binding, kind, supplies disposition), count)
        | ((file, binding, kind), (count, disposition)) <- Map.toList classified
        ]

{- | What the census reads: every Haskell source of the repository with its
path from the repository root, and every package description's path.
-}
data Repository = Repository
    { repositorySources :: [(FilePath, Text)]
    , repositoryPackages :: [FilePath]
    }

{- | The repository root: the directory the wrapper names in
@SINGULAR_HASKELL_SOURCES@, else the checkout above the package. Neither
available is a failure, never an empty census.
-}
repositoryRoot :: IO FilePath
repositoryRoot =
    lookupEnv "SINGULAR_HASKELL_SOURCES" >>= \case
        Just root -> do
            present <- doesDirectoryExist root
            unless present . ioError . userError $
                "SINGULAR_HASKELL_SOURCES names no directory: " <> root
            pure root
        Nothing ->
            filterM
                ( \candidate ->
                    doesFileExist (candidate </> "offchain" </> "singular-registry.cabal")
                )
                [".", "..", "../.."]
                >>= \case
                    root : _ -> pure root
                    [] ->
                        ioError . userError $
                            "no repository sources: SINGULAR_HASKELL_SOURCES is unset and no checkout is above the working directory"

-- | The relative paths of the Haskell sources and package descriptions under a root.
repositoryFiles :: FilePath -> IO [FilePath]
repositoryFiles root = go ""
  where
    go directory = do
        names <- sort <$> listDirectory (root </> directory)
        fmap concat . forM names $ \name -> do
            let path = if null directory then name else directory </> name
            isDirectory <- doesDirectoryExist (root </> path)
            if isDirectory
                then if skipped name then pure [] else go path
                else pure [path | takeExtension name `elem` [".hs", ".cabal"]]
    -- build output, worktree copies and recorded fixtures are not sources
    skipped name =
        "." `isPrefixOf` name
            || name == "dist-newstyle"
            || name == "fixtures"
            || name == "result"
            || "result-" `isPrefixOf` name

readRepository :: IO Repository
readRepository = do
    root <- repositoryRoot
    files <- repositoryFiles root
    sources <-
        forM [file | file <- files, takeExtension file == ".hs"] $ \file ->
            (,) file <$> TIO.readFile (root </> file)
    pure
        Repository
            { repositorySources = sources
            , repositoryPackages = packageDirectories files
            }

spec :: Spec
spec = describe "every place that sets a session's exact read" $ do
    describe "the scan" $ do
        it
            "finds a record update and a record construction, and whether each sets the batch read"
            $ do
                outputSites
                    [
                        ( "a.hs"
                        , T.unlines
                            [ "import Singular.Registry.LedgerProvider"
                            , "wrap s = s{outputs = f}"
                            , "build = Session { outputs = g, other = 1 }"
                            , "both s = s{outputs = f, referencedOutputs = h}"
                            ]
                        )
                    ]
                    `shouldBe` Map.fromList
                        [ (("a.hs", "wrap", Update, WithoutBatchRead), 1)
                        , (("a.hs", "build", Construction, WithoutBatchRead), 1)
                        , (("a.hs", "both", Update, WithBatchRead), 1)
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
                        , "        , LP.referencedOutputs = \\asked -> h asked"
                        , "        }"
                        , "stale session ="
                        , "    session"
                        , "        { LP.outputs = \\query -> g query"
                        , "        }"
                        ]
                    )
                ]
                `shouldBe` Map.fromList
                    [ (("b.hs", "wrap", Update, WithBatchRead), 1)
                    , (("b.hs", "stale", Update, WithoutBatchRead), 1)
                    ]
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
                `shouldBe` Map.fromList
                    [(("c.hs", "spec", Update, WithoutBatchRead), 2)]
        it
            "does not count the batch read of another record, a comment or a string"
            $ do
                outputSites
                    [
                        ( "f.hs"
                        , T.unlines
                            [ "import Singular.Registry.LedgerProvider"
                            , "nested s = s{outputs = f, other = T{referencedOutputs = h}}"
                            , "-- s{outputs = f, referencedOutputs = h}"
                            , "commented s = s{outputs = f} -- referencedOutputs = h"
                            , "quoted s = s{outputs = f, note = \"referencedOutputs = h\"}"
                            , "next s = s{outputs = f}"
                            , "other = T{referencedOutputs = h}"
                            ]
                        )
                    ]
                    `shouldBe` Map.fromList
                        [ (("f.hs", "nested", Update, WithoutBatchRead), 1)
                        , (("f.hs", "commented", Update, WithoutBatchRead), 1)
                        , (("f.hs", "quoted", Update, WithoutBatchRead), 1)
                        , (("f.hs", "next", Update, WithoutBatchRead), 1)
                        ]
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
    describe "the repository" $ beforeAll readRepository $ do
        it "reads the Haskell sources of every package the repository has" $ \repository -> do
            let packages = repositoryPackages repository
                scanned = map fst (repositorySources repository)
                counts =
                    [ ( package
                      , length [() | path <- scanned, (package <> "/") `isPrefixOf` path]
                      )
                    | package <- packages
                    ]
            putStrLn $
                "session-site census: "
                    <> show (length scanned)
                    <> " sources in "
                    <> show (length packages)
                    <> " packages: "
                    <> unwords [package <> " (" <> show n <> ")" | (package, n) <- counts]
            -- the packages are discovered; these three are what the discovery must find
            packages
                `shouldSatisfy` ( \found ->
                                    all
                                        (`elem` found)
                                        ["offchain", "applications/open-datum/offchain", "conformance"]
                                )
            unscannedPackages packages scanned `shouldBe` []
        it
            "classifies every discovered site, and discovers every classified site"
            $ \repository ->
                outputSites (repositorySources repository)
                    `shouldBe` expectedSites
        it "notices a site the table does not classify, in any package" $ \repository -> do
            let extra path =
                    ( path
                    , T.unlines
                        [ "import Singular.Registry.LedgerProvider"
                        , "wrap s = s{outputs = f}"
                        ]
                    )
            forM_
                [ "offchain/extra.hs"
                , "applications/open-datum/offchain/test/Extra.hs"
                , "conformance/test/Extra.hs"
                ]
                $ \path ->
                    outputSites (extra path : repositorySources repository)
                        `shouldNotBe` expectedSites
        it "notices a classified site that is no longer in the sources" $ \repository -> do
            let without file = filter ((/= file) . fst) (repositorySources repository)
            forM_
                [ "offchain/test/Singular/Registry/StubSession.hs"
                , "applications/open-datum/offchain/test/Singular/Registry/StubSession.hs"
                ]
                $ \file ->
                    outputSites (without file) `shouldNotBe` expectedSites
    it "gives a reason for every site that withholds the batch read" $
        [ site
        | (site, (_, disposition)) <- Map.toList classified
        , supplies disposition == WithoutBatchRead
        , T.null (reasonOf disposition)
        ]
            `shouldBe` []
    describe "the package check" $ do
        it "reports a package none of whose sources were scanned" $
            unscannedPackages
                ["offchain", "conformance", "conformance/coverage"]
                ["offchain/a.hs", "conformance/coverage/b.hs"]
                `shouldBe` ["conformance"]
        it "does not count a nested package's sources for the outer one" $
            unscannedPackages
                ["conformance", "conformance/coverage"]
                ["conformance/coverage/b.hs"]
                `shouldBe` ["conformance"]
        it "discovers packages from their descriptions" $
            packageDirectories
                [ "offchain/x.cabal"
                , "offchain/a.hs"
                , "applications/y/y.cabal"
                ]
                `shouldBe` ["applications/y", "offchain"]
