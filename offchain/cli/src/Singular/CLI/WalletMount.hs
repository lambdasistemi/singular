{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.CLI.WalletMount
Description : The wallet command tree of cardano-wallet-tools, mounted under @wallet@
License     : Apache-2.0

@singular wallet@ is the wallet command tree of cardano-wallet-tools, mounted
unchanged: the commands, flags, environment variables, configuration keys,
help pages and exit statuses are the library's, and this module declares
none of them. Singular only decides how its users invoke the tree (the
words @singular wallet@, which a refusal and an example name) and hands the
library the arguments after them.

The same shared settings serve the registry commands: the network, the Koios
provider are read by the library's own parser, from the flags, the @CWT_@
variables and the wallet configuration file, and the values it resolves are
the ones a registry command reads. No name of Singular's own reads them.
-}
module Singular.CLI.WalletMount
    ( walletMountFor
    , runWalletTree
    , walletIdentityLine
    , sharedFlags
    , providerFlags
    , signerFlags
    , sharedEnvironment
    , withEnvironment
    ) where

import Cardano.Wallet.Tools.Vault.Payload (IdentitySelector (..))
import Cardano.Wallet.Tools.Wallet
    ( ChainBackend (..)
    , ProviderSettings (..)
    , WalletMount (..)
    , defaultWalletMount
    , runWallet
    , walletChainBackend
    , walletParser
    , walletSummary
    , walletVersion
    , withWalletSettings
    )
import Cardano.Wallet.Tools.Wallet.Help (runWalletParser)
import Cardano.Wallet.Tools.Wallet.Passphrase
    ( PassphraseChoice (..)
    , passphraseVariable
    )
import Cardano.Wallet.Tools.Wallet.Settings
    ( SignerSource (..)
    , providerSettingsParser
    , signerSourceParser
    )
import Control.Applicative (optional)
import Control.Exception (bracket)
import Control.Monad (forM_, unless)
import Data.List (nub, (\\))
import Data.Maybe (catMaybes, fromMaybe)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Version (showVersion)
import OptEnvConf
    ( allOrNothing
    , command
    , commands
    )
import OptEnvConf.Args (parseArgs)
import OptEnvConf.Capability (allCapabilities)
import OptEnvConf.EnvMap qualified as EnvMap
import OptEnvConf.Error
    ( ParseError (..)
    , ParseErrorMessage (..)
    , renderErrors
    )
import OptEnvConf.Run (runParserOn)
import Singular.Registry.LocknessKoios (boundedAnswers)
import Singular.Registry.ProviderAddress
    ( addressAsGiven
    , notAnAddress
    , providerAddress
    , shownWord
    )
import System.Directory (doesFileExist)
import System.Environment
    ( getEnvironment
    , setEnv
    , unsetEnv
    , withArgs
    , withProgName
    )
import System.Exit (ExitCode)
import Text.Colour (TerminalCapabilities (..), renderChunksText)

{- | How a program mounts the tree: invoked as its name and @wallet@, with the
canonical names alone. A prefix of the program's own for the variables
would name every one of them again, the retired ones included.
-}
walletMountFor :: String -> WalletMount
walletMountFor program =
    defaultWalletMount{mountInvocation = program <> " wallet"}

{- | The wallet library a program embeds, said next to the program's own
identity: the release of the library and the commit it was built from.
-}
walletIdentityLine :: String
walletIdentityLine = "cardano-wallet-tools " <> showVersion walletVersion

{- | Run the tree on a command line that starts with @wallet@, in a program
of this name, over this environment. The library reads the process's
arguments, program name and environment, so they are made the ones given
for the run and restored after it; it ends help, version and a command line
it cannot read with an exit, which comes back as the status.
-}
runWalletTree
    :: String -> [(String, String)] -> [String] -> IO ExitCode
runWalletTree program environment args =
    withEnvironment environment
        . withProgName program
        . withArgs args
        $ do
            wallet <-
                runWalletParser
                    walletVersion
                    walletSummary
                    ( commands
                        [command "wallet" walletSummary (walletParser mount)]
                    )
            backend <- walletChainBackend wallet
            -- the tree's receipts carry the submitter's answer: none of it
            -- is the service's words
            runWallet
                mount
                backend
                    { chainSubmitter = boundedAnswers (chainSubmitter backend)
                    }
                wallet
  where
    mount = walletMountFor program

{- | Run an action with the process environment made exactly this, and
restore the environment after it. For the packaged program, whose
environment is the process's, nothing changes.
-}
withEnvironment :: [(String, String)] -> IO a -> IO a
withEnvironment wanted act =
    bracket getEnvironment replace (\_ -> replace wanted >> act)
  where
    replace target = do
        current <- getEnvironment
        forM_ current $ \(name, _) ->
            unless (name `elem` map fst target) (unsetEnv name)
        forM_ target $ \(name, value) ->
            unless (null value) (setEnv name value)

{- | The flags of the shared settings a registry command reads: the wallet
configuration file and the network and provider settings.
-}
sharedFlags :: [String]
sharedFlags =
    providerFlags
        <> ["--signing-key", "--signing-key-vault", "--vault-identity"]

-- | The flags of the network and provider group, and the wallet configuration file.
providerFlags :: [String]
providerFlags =
    [ "--wallet-config"
    , "--koios-url"
    , "--koios-token-file"
    , "--network-time"
    , "--network-magic"
    ]

-- | The flags of the signer group: the vault, its identity, and its passphrase descriptor.
signerFlags :: [String]
signerFlags =
    [ "--signing-key"
    , "--signing-key-vault"
    , "--vault-identity"
    , "--passphrase-fd"
    ]

{- | The refusal of a setting the line gives more than once. It names the
setting and repeats no value: any of them may hold a secret.
-}
givenTwice :: String -> String
givenTwice name = name <> " is given twice: give it once"

{- | What the shared settings give a command line, as the variables of the
shared settings: the library's own parser reads the flags of the line, the
environment and the wallet configuration file, and what it resolves is said
again as @CWT_KOIOS_URL@ and its neighbours, for the registry reading to
find where it finds every standing setting. Nothing is said when the
settings are not all there: the command's own reading then says which one
is missing. A wallet configuration file that is named and is not there is
refused, as the library refuses it.
-}
sharedEnvironment
    :: String
    -> [(String, String)]
    -> [(String, Maybe String)]
    -> Bool
    -> IO (Either String [(String, String)])
sharedEnvironment program environment flags signs = do
    named <- case [path | ("--wallet-config", Just path) <- flags] of
        path : _ -> pure (Just path)
        [] -> pure (lookup "CWT_CONFIG_FILE" environment)
    missing <- case named of
        Just path -> not <$> doesFileExist path
        Nothing -> pure False
    case taken \\ nub taken of
        -- said here, before the library reads the line: it would name
        -- what was left over, value and all
        name : _ -> pure (Left (givenTwice name))
        []
            | missing ->
                pure . Left $
                    "the wallet configuration file does not exist: "
                        <> shownWord (fromMaybe "" named)
            | otherwise -> readShared (signs && not twoSigners)
  where
    mount = walletMountFor program
    -- every shared setting the line names, once for each time
    taken = [name | (name, _) <- flags, name `elem` namesOf signs]
    namesOf signer = providerFlags <> (if signer then signerFlags else [])
    -- a key file and a vault on one line: singular's own reading of the
    -- command refuses that in its own words, so the library is given no
    -- signer of it
    twoSigners =
        all (`elem` taken) ["--signing-key", "--signing-key-vault"]
    -- an identity or a descriptor with no vault anywhere: the library
    -- leaves them over, and singular's reading refuses them too
    loneVaultSetting errors =
        all unrecognised errors
            && "--signing-key-vault" `notElem` taken
            && any (`elem` taken) ["--vault-identity", "--passphrase-fd"]
    unrecognised = \case
        ParseError _ (ParseErrorUnrecognised _) -> True
        _ -> False
    readShared signed = do
        resolved <-
            runParserOn
                allCapabilities
                Nothing
                ( withWalletSettings
                    mount
                    ( (,)
                        <$> optional (allOrNothing providerSettingsParser)
                        <*> if signed
                            then optional signerSourceParser
                            else pure Nothing
                    )
                )
                ( parseArgs
                    ( concat
                        [ [name, value]
                        | (name, Just value) <- flags
                        , name `elem` namesOf signed
                        ]
                    )
                )
                (EnvMap.parse environment)
                Nothing
        case resolved of
            Left errors
                | signed && loneVaultSetting errors -> readShared False
            _ -> pure (answer resolved)
    answer = \case
        Right (provider, signer) -> do
            shared <- traverse said provider
            Right (concat shared <> maybe [] saidSigner signer)
        Left errors ->
            Left
                ( T.unpack
                    ( T.strip
                        ( renderChunksText
                            WithoutColours
                            (renderErrors errors)
                        )
                    )
                )
    saidSigner = \case
        SignerVault path choice identity ->
            ("CWT_SIGNING_KEY_VAULT", path)
                : [ ("CWT_VAULT_IDENTITY", T.unpack label)
                  | Just (IdentitySelector label) <- [identity]
                  ]
                    <> [ (passphraseVariable, T.unpack (TE.decodeUtf8 bytes))
                       | Just bytes <- [chosenVariable choice]
                       ]
        SignerKeyFile path -> [("CWT_SIGNING_KEY", path)]
    -- the address is checked here, where it can still be said which
    -- setting gave it
    said settings = case providerAddress (koiosUrl settings) of
        Nothing -> Left (urlSetting <> " " <> notAnAddress)
        Just address ->
            Right $
                catMaybes
                    [ Just ("CWT_KOIOS_URL", addressAsGiven address)
                    , Just ("CWT_NETWORK_MAGIC", show (koiosMagic settings))
                    , (,) "CWT_KOIOS_TOKEN_FILE" <$> koiosTokenFile settings
                    , (,) "CWT_NETWORK_TIME" <$> koiosNetworkTime settings
                    ]
    urlSetting
        | "--koios-url" `elem` map fst flags = "--koios-url"
        | maybe False (not . null) (lookup "CWT_KOIOS_URL" environment) =
            "CWT_KOIOS_URL"
        | otherwise = "koios-url in the wallet configuration file"
