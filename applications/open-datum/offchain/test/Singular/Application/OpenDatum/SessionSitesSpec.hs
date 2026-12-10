{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Application.OpenDatum.SessionSitesSpec
Description : Every place in this package that sets a session's exact read is accounted for
License     : Apache-2.0

The census of this package's own sites: the sources of this package against
the table it carries (@session-sites.tsv@), run by this suite. The
repository-wide census in the registry suite reads this package too, but only
through the source bundle that suite is given; this one reads the package
itself, so the extent of its sites is checked whether or not that bundle
includes it. The scanner is the registry's, carried here unchanged and kept
equal to it by the registry suite.
-}
module Singular.Application.OpenDatum.SessionSitesSpec (spec) where

import Control.Monad (forM, forM_, unless)
import Data.List (nub)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as TIO
import System.Directory (doesDirectoryExist, doesFileExist)
import System.Environment (lookupEnv)
import System.FilePath (takeExtension, takeFileName, (</>))
import Test.Hspec

import Singular.Registry.SessionSites
    ( Batch
    , Disposition
    , Kind
    , Site
    , classifications
    , disagreements
    , expectedSites
    , outputSites
    , sourceFiles
    , tableName
    )

-- | What the census reads: the Haskell sources of the package with their paths from its root, and its classifications.
data Package = Package
    { packageSources :: [(FilePath, Text)]
    , packageClassified :: Map Site (Int, Disposition)
    }

{- | The package root: the directory the wrapper names in
@SINGULAR_PACKAGE_SOURCES@, else the current directory when it holds the
package description. Neither available is a failure, never an empty census.
-}
packageRoot :: IO FilePath
packageRoot =
    lookupEnv "SINGULAR_PACKAGE_SOURCES" >>= \case
        Just root -> do
            present <- doesDirectoryExist root
            unless present . ioError . userError $
                "SINGULAR_PACKAGE_SOURCES names no directory: " <> root
            pure root
        Nothing -> do
            here <- doesFileExist "open-datum.cabal"
            if here
                then pure "."
                else
                    ioError . userError $
                        "no package sources: SINGULAR_PACKAGE_SOURCES is unset and the working directory is not the package"

readPackage :: IO Package
readPackage = do
    root <- packageRoot
    files <- sourceFiles root
    let readAll wanted =
            forM (filter wanted files) $ \file ->
                (,) file <$> TIO.readFile (root </> file)
    sources <- readAll ((== ".hs") . takeExtension)
    tables <- readAll ((== tableName) . takeFileName)
    classified <-
        either (ioError . userError) pure (classifications tables)
    pure
        Package
            { packageSources = sources
            , packageClassified = classified
            }

-- | Where the scan of these sources disagrees with the table of the package.
censusOf
    :: Package
    -> [(FilePath, Text)]
    -> [((FilePath, Text, Kind, Batch), Int, Int)]
censusOf package sources =
    disagreements
        (outputSites sources)
        (expectedSites (packageClassified package))

spec :: Spec
spec = describe
    "every place in this package that sets a session's exact read"
    $ beforeAll readPackage
    $ do
        it
            "reads the sources of this package, this suite among them, and its table"
            $ \package -> do
                map fst (packageSources package)
                    `shouldSatisfy` elem "test/Singular/Application/OpenDatum/SessionSitesSpec.hs"
                Map.null (packageClassified package) `shouldBe` False
        it
            "classifies every site of the package, and finds every classified site"
            $ \package -> do
                putStrLn $
                    "session-site census of the package: "
                        <> show (length (packageSources package))
                        <> " sources, "
                        <> show (sum (Map.elems (outputSites (packageSources package))))
                        <> " sites in "
                        <> show (Map.size (packageClassified package))
                        <> " classified rows"
                censusOf package (packageSources package) `shouldBe` []
        it "notices a site its table does not classify" $ \package -> do
            let extra =
                    ( "Extra.hs"
                    , T.unlines
                        [ "import Singular.Registry.LedgerProvider"
                        , "wrap s = s{outputs = f}"
                        ]
                    )
            censusOf package (extra : packageSources package)
                `shouldNotBe` censusOf package (packageSources package)
        it "notices a classified site that is no longer in the sources" $ \package -> do
            let files = nub [file | (file, _, _) <- Map.keys (packageClassified package)]
                without file = filter ((/= file) . fst) (packageSources package)
            files `shouldSatisfy` (not . null)
            forM_ files $ \file ->
                censusOf package (without file)
                    `shouldNotBe` censusOf package (packageSources package)
