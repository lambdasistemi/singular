{- |
Module      : Singular.CLI.Packaged
Description : An application executable, declared as one value for the packaged front door
License     : Apache-2.0

An application executable is one call to the packaged front door with one
'Packaged' value: the program's identity, the registry application, what the
application adds to a registry's creation and fold (the host), and the
application's own commands, each declared once with its flags.
-}
module Singular.CLI.Packaged
    ( Packaged (..)
    , AppGroup (..)
    , AppCommand (..)
    , AppRun
    , neutralPackaged
    , composePackaged
    ) where

import Data.Version (Version)
import System.Exit (ExitCode)

import Singular.CLI.Command
    ( CLIError
    , InvocationBinary
    , singularBinary
    , singularVersion
    )
import Singular.CLI.Help (singularProgram)
import Singular.CLI.Options (Leaf, Program (..))
import Singular.CLI.Session (Env)
import Singular.CLI.State (Host, neutralHost)
import Singular.Registry.Application (Application, neutralApplication)

-- | What one application command does, over the provider environment the front door composed.
type AppRun = Env -> IO ExitCode

-- | A group of commands the application introduces: its path, one line and longer description.
data AppGroup = AppGroup
    { groupPath :: [String]
    , groupSummary :: String
    , groupDescription :: [String]
    }

-- | One command of an application.
data AppCommand = AppCommand
    { appGroup :: [String]
    -- ^ the group words above the command
    , appLeaf :: Leaf
    -- ^ the command's declaration
    , appReading
        :: [(String, String)]
        -> Maybe String
        -> [(String, Maybe String)]
        -> Either CLIError AppRun
    -- ^ from the environment, the positional word and the flags to a refusal or a run
    }

-- | The application executable as the packaged front door takes it.
data Packaged = Packaged
    { packagedName :: String
    , packagedSummary :: String
    , packagedVersion :: Version
    , packagedFooter :: [String]
    , packagedApplication :: Application
    , packagedHost :: Host
    , packagedGroups :: [AppGroup]
    , packagedCommands :: [AppCommand]
    }

-- | Singular's own program: the neutral registry application and host, no command.
neutralPackaged :: Packaged
neutralPackaged =
    Packaged
        { packagedName = programName base
        , packagedSummary = programSummary base
        , packagedVersion = singularVersion
        , packagedFooter = programFooter base
        , packagedApplication = neutralApplication
        , packagedHost = neutralHost
        , packagedGroups = []
        , packagedCommands = []
        }
  where
    base = singularProgram singularVersion

-- | The binary description the reader reads, or the sentence that refuses the composition.
composePackaged :: Packaged -> Either String InvocationBinary
composePackaged _ = Right singularBinary
