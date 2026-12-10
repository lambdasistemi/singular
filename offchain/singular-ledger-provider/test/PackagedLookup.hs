{- |
Module      : Main
Description : The packaged network data is found through the built package
License     : Apache-2.0

Looks up, through 'networkDataFile', each file the time sources and the
evaluation fixtures read, and requires it to exist. It names no path of the
source tree: run from an empty directory with the package's data-directory
variable cleared, it finds the data only if the built package carries it
where its own lookup says, and run with the variable pointing at an empty
directory it must fail.
-}
module Main (main) where

import Control.Monad (forM_, unless)
import Singular.Registry.TimeSource (networkDataFile)
import System.Directory (doesFileExist)
import System.Exit (exitFailure)

-- | Files of the shipped network data that a session or a test reads.
packaged :: [FilePath]
packaged =
    [ "preprod/time-manifest.json"
    , "preprod/shelley-genesis.json"
    , "preprod/era-history.cbor"
    , "preprod/evaluation/protocol-parameters.cbor"
    , "devnet/shelley-genesis.json"
    , "devnet/time-manifest.json"
    ]

main :: IO ()
main = forM_ packaged $ \name -> do
    path <- networkDataFile name
    found <- doesFileExist path
    unless found $ do
        putStrLn ("not found: " <> name <> " at " <> path)
        exitFailure
    putStrLn (name <> " -> " <> path)
