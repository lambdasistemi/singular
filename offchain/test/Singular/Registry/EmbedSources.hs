{- |
Module      : Singular.Registry.EmbedSources
Description : The Haskell sources of the package being compiled, as values
License     : Apache-2.0

A suite that must quantify over every place a source does something needs
those sources at run time, and a packaged check runs in a directory that
holds none. This module reads them while the suite is compiled, from the
package directory, and refuses to compile when a root is missing, so an
empty extent can never be read as a clean one.
-}
module Singular.Registry.EmbedSources
    ( embedHaskellSources
    ) where

import Control.Monad (forM)
import Data.ByteString qualified as BS
import Data.List (sort)
import Language.Haskell.TH (Exp, Q, runIO)
import Language.Haskell.TH.Syntax (addDependentFile, lift)
import System.Directory (doesDirectoryExist, listDirectory)
import System.FilePath (takeExtension, (</>))

{- | Every @.hs@ file under the roots, relative to the package directory,
paired with its bytes, in path order. Build output and recorded fixtures
are not sources.
-}
embedHaskellSources :: [FilePath] -> Q Exp
embedHaskellSources roots = do
    files <- runIO (sort . concat <$> mapM haskellFiles roots)
    mapM_ addDependentFile files
    contents <- runIO (mapM BS.readFile files)
    lift (zip files contents)

haskellFiles :: FilePath -> IO [FilePath]
haskellFiles root = do
    names <- listDirectory root
    fmap concat . forM (sort names) $ \name -> do
        let path = if root == "." then name else root </> name
        isDirectory <- doesDirectoryExist path
        if isDirectory
            then
                if name `elem` ["dist-newstyle", "fixtures", ".git"]
                    then pure []
                    else haskellFiles path
            else pure [path | takeExtension name == ".hs"]
