{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI
Description : Run one parsed @singular@ command
License     : Apache-2.0

'runCommand' dispatches the registry commands and help. Each
write prints one receipt as JSON on standard output (and to
@--receipt FILE@ when given) and ends with the exit status of its
outcome class ("Singular.CLI.Finish"). A command that stops early
prints a receipt naming its outcome class and why; no secret is ever
printed. Read-only inspection prints human text by default or one JSON answer
when requested, with its reader-specific exit statuses.
-}
module Singular.CLI
    ( runCommand
    , runRegistryCommand
    , runHosted
    ) where

import Singular.CLI.BundleCheck (bundleCheck)
import Singular.CLI.Command
    ( BundleCheckArgs (..)
    , Command (..)
    , StateCreateArgs (..)
    , SubmitArgs (..)
    , walletAddressCommandFor
    , walletCreateCommandFor
    , walletSignCommandFor
    )
import Singular.CLI.Finish (finishFor)
import Singular.CLI.Inspect (neutralInspection, runReader)
import Singular.CLI.Session (Env (..), openWriteSigner)
import Singular.CLI.State (Host, neutralHost, runStateCreate)
import Singular.CLI.Submit (submitBundleFor)
import Singular.Registry.Application (Application)
import System.Exit (ExitCode (..))

-- | Run one command in the environment the entry point composed; the exit status names its outcome class.
runCommand :: Application -> Env -> Command -> IO ExitCode
runCommand = runRegistryCommand

-- | Run one registry command (was runCommand): registry create, wallet, submit and help.
runRegistryCommand :: Application -> Env -> Command -> IO ExitCode
runRegistryCommand _app = runHosted neutralHost "singular"

{- | Run one registry command in a program of this name that hosts an
application: what the application adds to a creation is the host's, and what a
command says on standard error starts with the program's name.
-}
runHosted :: Host -> String -> Env -> Command -> IO ExitCode
runHosted host program env = \case
    Help text -> putStr text >> pure ExitSuccess
    RegistryInspect a -> runReader "registry inspect" env a neutralInspection
    StateCreate a ->
        finishFor
            program
            (envTracer env)
            "registry create"
            (stateCreateReceipt a)
            ( openWriteSigner (stateCreateWrite a) >>= \ws ->
                runStateCreate
                    "registry create"
                    env
                    host
                    a{stateCreateWrite = ws}
            )
    WalletCreate a -> walletCreateCommandFor program a
    WalletAddress a -> walletAddressCommandFor program a
    WalletSign a -> walletSignCommandFor program a
    SubmitBundle a ->
        submitBundleFor
            program
            env
            (submitProvider a)
            (submitBundlePath a)
            (submitWitnessPaths a)
            (submitReceipt a)
    BundleCheck a ->
        bundleCheck
            program
            env
            (bundleCheckProvider a)
            (bundleCheckBundlePath a)
            (bundleCheckReceipt a)
