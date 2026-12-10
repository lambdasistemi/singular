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

The classifications are the tables that sit in the packages whose sites they
describe, found by their file name and read at run time like the sources; a package that has sites and no table has unclassified sites. The
scan reads source text, so it only proposes the extent. Each classified
site is exercised by behavioural tests in
"Singular.Registry.ReferencedOutputsSpec" or is a fixture that supplies no
batch read at all; the controls below prove the scan finds what it must and
ignores what it must, and that the census goes red for each kind of
disagreement, in every package it discovers.
-}
module Singular.Registry.SessionSitesSpec (spec) where

import Control.Monad (filterM, forM, forM_, unless)
import Data.List (isPrefixOf, nub, sort)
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
import System.FilePath
    ( takeDirectory
    , takeExtension
    , takeFileName
    , (</>)
    )
import Test.Hspec

import Singular.Registry.SessionSites
    ( Batch (..)
    , Disposition (..)
    , Kind (..)
    , Site
    , classifications
    , outputSites
    , packageDirectories
    , supplies
    , unscannedPackages
    )

{- | The sites the tables say exist: each with the batch read the record
is said to set, which the scan derives from the source and must agree with.
-}
expectedSites
    :: Map Site (Int, Disposition) -> Map (FilePath, Text, Kind, Batch) Int
expectedSites classified =
    Map.fromList
        [ ((file, binding, kind, supplies disposition), count)
        | ((file, binding, kind), (count, disposition)) <-
            Map.toList classified
        ]

-- | The name of the file that classifies the sites of the package that holds it.
tableName :: FilePath
tableName = "session-sites.tsv"

{- | Where the scan and the tables disagree: each site whose number the scan
found differs from the number the tables say, with both numbers, so a
failure names the sites and nothing else.
-}
disagreements
    :: Map (FilePath, Text, Kind, Batch) Int
    -> Map (FilePath, Text, Kind, Batch) Int
    -> [((FilePath, Text, Kind, Batch), Int, Int)]
disagreements found said =
    [ (site, inFound, inSaid)
    | site <- Map.keys (Map.union found said)
    , let inFound = Map.findWithDefault 0 site found
          inSaid = Map.findWithDefault 0 site said
    , inFound /= inSaid
    ]

{- | What the census reads: every Haskell source of the repository with its
path from the repository root, every package description's path, and the
decisions of every table of session sites.
-}
data Repository = Repository
    { repositorySources :: [(FilePath, Text)]
    , repositoryPackages :: [FilePath]
    , repositoryTables :: [FilePath]
    , repositoryClassified :: Map Site (Int, Disposition)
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

{- | The relative paths of the Haskell sources, package descriptions and
tables of session sites under a root.
-}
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
                else
                    pure
                        [ path
                        | takeExtension name `elem` [".hs", ".cabal"] || name == tableName
                        ]
    -- build output, worktree copies and recorded fixtures are not sources
    skipped name =
        "." `isPrefixOf` name
            || name == "dist-newstyle"
            || name == "fixtures"
            || name == "result"
            || "result-" `isPrefixOf` name

-- | Where the scan of these sources disagrees with the tables of the repository.
censusOf
    :: Repository
    -> [(FilePath, Text)]
    -> [((FilePath, Text, Kind, Batch), Int, Int)]
censusOf repository sources =
    disagreements
        (outputSites sources)
        (expectedSites (repositoryClassified repository))

readRepository :: IO Repository
readRepository = do
    root <- repositoryRoot
    files <- repositoryFiles root
    let readAll wanted =
            forM (filter wanted files) $ \file ->
                (,) file <$> TIO.readFile (root </> file)
    sources <- readAll ((== ".hs") . takeExtension)
    tables <- readAll ((== tableName) . takeFileName)
    classified <-
        either (ioError . userError) pure (classifications tables)
    pure
        Repository
            { repositorySources = sources
            , repositoryPackages = packageDirectories files
            , repositoryTables = map fst tables
            , repositoryClassified = classified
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
            -- the packages are discovered from their descriptions, never listed
            packages `shouldSatisfy` elem "offchain"
            unscannedPackages packages scanned `shouldBe` []
        it "finds no Haskell source outside the packages it found" $ \repository ->
            [ path
            | (path, _) <- repositorySources repository
            , not
                ( any
                    (\package -> (package <> "/") `isPrefixOf` path)
                    (repositoryPackages repository)
                )
            ]
                `shouldBe` []
        it "finds every table of sites inside a package it found" $ \repository -> do
            repositoryTables repository `shouldSatisfy` (not . null)
            [ table
              | table <- repositoryTables repository
              , takeDirectory table `notElem` repositoryPackages repository
              ]
                `shouldBe` []
        it
            "classifies every discovered site, and discovers every classified site"
            $ \repository -> do
                let classified = repositoryClassified repository
                    discovered = outputSites (repositorySources repository)
                putStrLn $
                    "session-site census: "
                        <> show (sum (Map.elems discovered))
                        <> " sites in "
                        <> show (Map.size classified)
                        <> " classified rows of "
                        <> show (length (repositoryTables repository))
                        <> " tables"
                Map.null classified `shouldBe` False
                censusOf repository (repositorySources repository) `shouldBe` []
        it "notices a site no table classifies, in every package" $ \repository -> do
            let extra package =
                    ( package </> "Extra.hs"
                    , T.unlines
                        [ "import Singular.Registry.LedgerProvider"
                        , "wrap s = s{outputs = f}"
                        ]
                    )
                packages = repositoryPackages repository
            packages `shouldSatisfy` (not . null)
            forM_ packages $ \package ->
                censusOf repository (extra package : repositorySources repository)
                    `shouldNotBe` censusOf repository (repositorySources repository)
        it "notices a classified site that is no longer in the sources" $ \repository -> do
            let files =
                    nub
                        [file | (file, _, _) <- Map.keys (repositoryClassified repository)]
                without file = filter ((/= file) . fst) (repositorySources repository)
            files `shouldSatisfy` (not . null)
            forM_ files $ \file ->
                censusOf repository (without file)
                    `shouldNotBe` censusOf repository (repositorySources repository)
        it
            "notices a record that no longer sets the batch read its table says it sets"
            $ \repository -> do
                let classified = repositoryClassified repository
                    carrying =
                        nub
                            [ file
                            | ((file, _, _), (_, disposition)) <- Map.toList classified
                            , supplies disposition == WithBatchRead
                            ]
                    lacking file =
                        [ ( path
                          , if path == file
                                then T.replace "referencedOutputs" "referencedOutputsRemoved" source
                                else source
                          )
                        | (path, source) <- repositorySources repository
                        ]
                carrying `shouldSatisfy` (not . null)
                forM_ carrying $ \file -> do
                    lacking file `shouldNotBe` repositorySources repository
                    censusOf repository (lacking file)
                        `shouldNotBe` censusOf repository (repositorySources repository)
        it
            "notices a table that gives a site the other decision about the batch read"
            $ \repository -> do
                let classified = repositoryClassified repository
                    opposite disposition = case supplies disposition of
                        WithBatchRead -> Double "opposite"
                        WithoutBatchRead -> Carries
                forM_ (Map.keys classified) $ \site ->
                    disagreements
                        (outputSites (repositorySources repository))
                        (expectedSites (Map.adjust (fmap opposite) site classified))
                        `shouldNotBe` censusOf repository (repositorySources repository)
    describe "the tables" $ do
        it "reads each row against the directory of its table" $
            classifications
                [
                    ( "pkg/session-sites.tsv"
                    , T.unlines
                        [ "# a comment"
                        , ""
                        , "lib/A.hs\twrap\tupdate\t2\tcarries"
                        , "lib/B.hs\tbuild\tconstruction\t1\tbuilds"
                        , "test/C.hs\tfake\tupdate\t1\tdouble\tcounts the exact queries"
                        , "  test/D.hs\tother\tupdate\t1\tworld\tno output reference  "
                        ]
                    )
                ]
                `shouldBe` Right
                    ( Map.fromList
                        [ (("pkg/lib/A.hs", "wrap", Update), (2, Carries))
                        , (("pkg/lib/B.hs", "build", Construction), (1, Builds))
                        ,
                            ( ("pkg/test/C.hs", "fake", Update)
                            , (1, Double "counts the exact queries")
                            )
                        ,
                            ( ("pkg/test/D.hs", "other", Update)
                            , (1, World "no output reference")
                            )
                        ]
                    )
        it "reads several tables into one" $
            classifications
                [ ("one/session-sites.tsv", "x.hs\tf\tupdate\t1\tcarries")
                , ("two/session-sites.tsv", "x.hs\tf\tupdate\t1\tcarries")
                ]
                `shouldBe` Right
                    ( Map.fromList
                        [ (("one/x.hs", "f", Update), (1, Carries))
                        , (("two/x.hs", "f", Update), (1, Carries))
                        ]
                    )
        it "refuses a row it cannot read, naming the table and the line"
            $ forM_
                [ "x.hs  f  update  1  carries"
                , "x.hs\tf\tupdate\t1"
                , "x.hs\tf\tchange\t1\tcarries"
                , "x.hs\tf\tupdate\t0\tcarries"
                , "x.hs\tf\tupdate\tmany\tcarries"
                , "x.hs\tf\tupdate\t1\tshrugs"
                , "x.hs\tf\tupdate\t1\tcarries\twith a reason"
                , "x.hs\tf\tupdate\t1\tbuilds\twith a reason"
                , "x.hs\tf\tupdate\t1\tdouble"
                , "x.hs\tf\tupdate\t1\tworld"
                , "x.hs\tf\tupdate\t1\tanswers-alike"
                , "../x.hs\tf\tupdate\t1\tcarries"
                , "lib/../../x.hs\tf\tupdate\t1\tcarries"
                , "/x.hs\tf\tupdate\t1\tcarries"
                ]
            $ \row ->
                classifications
                    [("pkg/session-sites.tsv", "# header\n" <> row)]
                    `shouldSatisfy` either ("pkg/session-sites.tsv:2:" `isPrefixOf`) (const False)
        it "refuses a site that two lines classify" $ do
            classifications
                [
                    ( "pkg/session-sites.tsv"
                    , T.unlines
                        ["x.hs\tf\tupdate\t1\tcarries", "x.hs\tf\tupdate\t2\tbuilds"]
                    )
                ]
                `shouldSatisfy` either ("classified twice: pkg/x.hs f" `isPrefixOf`) (const False)
            classifications
                [ ("pkg/session-sites.tsv", "lib/x.hs\tf\tupdate\t1\tcarries")
                , ("pkg/lib/session-sites.tsv", "x.hs\tf\tupdate\t1\tcarries")
                ]
                `shouldSatisfy` either ("classified twice: pkg/lib/x.hs f" `isPrefixOf`) (const False)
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
                , "extras/y/y.cabal"
                ]
                `shouldBe` ["extras/y", "offchain"]
