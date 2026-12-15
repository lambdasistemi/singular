{- |
Module      : Main
Description : The packaged @singular@ command
License     : Apache-2.0

@singular registry create@, @singular wallet submit@ and the other commands:
one ordinary process per command over your state directory. See
"Singular.CLI.Command" for the command line, "Singular.CLI" for what each
command does and "Singular.CLI.Root" for the composition this runs.
-}
module Main (main) where

import System.Environment (getArgs, getEnvironment)
import System.Exit (exitWith)

import Singular.CLI.Packaged (neutralPackaged)
import Singular.CLI.Root (runPackaged)
import Singular.CLI.Version (builtCommit, stampedEnvironment)

main :: IO ()
main = do
    args <- getArgs
    environment <- stampedEnvironment builtCommit <$> getEnvironment
    runPackaged neutralPackaged args environment >>= exitWith
