{-# LANGUAGE LambdaCase #-}

{- |
Module      : Devnet.Arguments
Description : The arguments the devnet launcher reads, in one place

The launcher starts a chain only for arguments it reads. Each flag it reads is a value of this module, named here once: the readers in
"Main" take the flag's name from the value, and the check that refuses an argument no reader reads and the usage text are built from the same
list, so there is no second list of the flags to keep in step.
-}
module Devnet.Arguments
    ( Flag (..)
    , evidenceDirFlag
    , restartControlDirFlag
    , restartResumeTimeoutMsFlag
    , genesisOnlyFlag
    , fundFlag
    , fundAddressFlag
    , fundOutputsFlag
    , fundLovelaceFlag
    , fundSkeyFlag
    , protocolVersionFlag
    , spawnFlags
    , refuseSpawnArguments
    , facadeSmokeFlags
    , refuseFacadeSmokeArguments
    , usage
    ) where

import Data.List (find, isPrefixOf)

-- | A flag of the launcher: its name, the value it takes (a switch takes none) and what it is for.
data Flag = Flag
    { flagName :: String
    , flagMetavar :: Maybe String
    , flagHelp :: String
    }

evidenceDirFlag
    , restartControlDirFlag
    , restartResumeTimeoutMsFlag
    , genesisOnlyFlag
    , fundFlag
    , fundAddressFlag
    , fundOutputsFlag
    , fundLovelaceFlag
    , fundSkeyFlag
    , protocolVersionFlag
        :: Flag
evidenceDirFlag =
    Flag
        "--evidence-dir"
        (Just "DIR")
        "keep the independent source evidence of the chain in this directory"
restartControlDirFlag =
    Flag
        "--restart-control-dir"
        (Just "DIR")
        "run the restartable chain controlled through this directory"
restartResumeTimeoutMsFlag =
    Flag
        "--restart-resume-timeout-ms"
        (Just "MS")
        "wait at most this long, 1 to 120000, for a restarted chain to resume"
genesisOnlyFlag =
    Flag
        "--genesis-only"
        Nothing
        "keep the checked initial allocation and fund nothing"
fundFlag =
    Flag
        "--fund"
        (Just "FILE:N:LOVELACE")
        "pay N outputs of LOVELACE to the wallet of the key file FILE (repeatable)"
fundAddressFlag =
    Flag
        "--fund-address"
        (Just "ADDRESS:N:LOVELACE")
        "pay N outputs of LOVELACE to a test-network address (repeatable)"
fundOutputsFlag =
    Flag
        "--fund-outputs"
        (Just "N")
        "outputs paid to each --fund-skey wallet"
fundLovelaceFlag =
    Flag
        "--fund-lovelace"
        (Just "LOVELACE")
        "lovelace of each output paid to each --fund-skey wallet"
fundSkeyFlag =
    Flag
        "--fund-skey"
        (Just "FILE")
        "a payment key file whose wallet is funded (repeatable)"
protocolVersionFlag =
    Flag
        "--protocol-version"
        (Just "N")
        "start the chain at protocol version N (10, the default, or 11)"

-- | Every flag the launcher's chain-starting command reads.
spawnFlags :: [Flag]
spawnFlags =
    [ evidenceDirFlag
    , restartControlDirFlag
    , restartResumeTimeoutMsFlag
    , genesisOnlyFlag
    , fundFlag
    , fundAddressFlag
    , fundOutputsFlag
    , fundLovelaceFlag
    , fundSkeyFlag
    , protocolVersionFlag
    ]

{- | Refuse, naming it, the first argument no reader reads: an unknown flag, a stray word, a flag that needs a value and has none, a switch given a
value. Nothing has been started when this answers.
-}
refuseSpawnArguments :: [String] -> Either String ()
refuseSpawnArguments = refuseArguments spawnFlags

-- | The flags @facade-smoke@ reads: the directory its evidence is kept in.
facadeSmokeFlags :: [Flag]
facadeSmokeFlags = [evidenceDirFlag]

-- | The check for @facade-smoke@, from the same flags its reader takes.
refuseFacadeSmokeArguments :: [String] -> Either String ()
refuseFacadeSmokeArguments = refuseArguments facadeSmokeFlags

{- | Refuse, naming it, the first argument of a command that none of the given flags reads. A flag that takes a value takes the next argument as
that value only when it is not itself a flag (it does not start with a dash): @--evidence-dir --no-such-flag@ is a missing value and names the
argument that stands where it should be.
-}
refuseArguments :: [Flag] -> [String] -> Either String ()
refuseArguments flags = go
  where
    go = \case
        [] -> Right ()
        argument : rest -> case find (named argument) flags of
            Nothing -> Left ("devnet: unknown argument " <> show argument)
            Just flag -> case flagMetavar flag of
                Nothing
                    | argument == flagName flag -> go rest
                    | otherwise ->
                        Left
                            ( "devnet: "
                                <> flagName flag
                                <> " takes no value, given as "
                                <> show argument
                            )
                Just _
                    | (flagName flag <> "=") `isPrefixOf` argument -> go rest
                    | otherwise -> case rest of
                        value : more
                            | not ("-" `isPrefixOf` value) -> go more
                            | otherwise ->
                                Left
                                    ( "devnet: "
                                        <> flagName flag
                                        <> " needs a value, and "
                                        <> show value
                                        <> " is an option"
                                    )
                        [] -> Left ("devnet: " <> flagName flag <> " needs a value")
    named argument flag =
        argument == flagName flag
            || (flagName flag <> "=") `isPrefixOf` argument

-- | What @devnet --help@ prints: the commands and the flags of the chain-starting command, from the same list the check reads.
usage :: String
usage =
    unlines $
        [ "Usage: devnet [FLAG...]"
        , "       devnet run COMMAND [ARGUMENT...]"
        , "       devnet facade-smoke --evidence-dir DIR"
        , "       devnet probe --node-socket PATH [--network-magic N] [--tx-in TXID#IX]..."
        , "       devnet spend-reference --tx-in TXID#IX"
        , ""
        , "With no command, start a development chain behind the private Koios-shaped facade,"
        , "print its settings as one JSON object and run until stopped. Flags:"
        , ""
        ]
            <> [ "  "
                    <> flagName flag
                    <> maybe "" (" " <>) (flagMetavar flag)
                    <> "\n      "
                    <> flagHelp flag
               | flag <- spawnFlags
               ]
            <> ["", "  -h, --help\n      print this text and exit"]
