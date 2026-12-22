{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.WalletMountSpec
Description : The wallet commands are the shared wallet tree; the settings are its settings
License     : Apache-2.0

@singular wallet@ is the wallet command tree of cardano-wallet-tools, and
nothing else in the program is a wallet command: a top-level @submit@ is an
unknown command. The network, the Koios provider and the vault of every
command, the registry commands included, come from the wallet library's shared
settings (its flags, its @CWT_@ variables and its configuration file); the
names Singular used for them are refused by name when present, so that a
stale shell variable is never silently ignored. The identity line names the
wallet library next to Singular.
-}
module Singular.CLI.WalletMountSpec (spec) where

import Cardano.Wallet.Tools.Wallet (walletVersion)
import Control.Monad (forM_)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson.Key qualified as Key (fromString)
import Data.Either (isLeft)
import Data.List (isInfixOf)
import Data.Maybe (fromJust, fromMaybe)
import Data.Version (showVersion)
import Singular.CLI.Command
    ( CLIError (..)
    , Command (..)
    , StateCreateArgs (..)
    , WriteSettings (..)
    , loadInvocationSources
    , parseInvocation
    , parseInvocationFrom
    , refuseRetiredSettings
    , renderCLIError
    , singularVersion
    )
import Singular.CLI.Help (singularProgram)
import Singular.CLI.Inspect (ReaderArgs (..))
import Singular.CLI.Options (Program)
import Singular.CLI.Sources (Sources (..), configFromValue)
import Singular.Registry.AddressOracle (addressOf)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

program :: Program
program = singularProgram singularVersion

-- | A registry inspect that names its registry and no chain setting.
inspectLine :: [String]
inspectLine =
    [ "registry"
    , "inspect"
    , "--key"
    , "reader-key"
    , "--state-token"
    , replicate 56 'a' <> "." <> replicate 64 'b'
    ]

-- | What the wallet library's shared settings give a command.
provider :: ProviderSettings
provider =
    ProviderSettings
        { providerUrl =
            fromJust (providerAddress "http://shared.example/api/v1")
        , providerMagic = 42
        , providerTokenFile = Nothing
        , providerTimeDirectory = Nothing
        }

-- | The provider a parsed inspect carries.
providerOf :: Either CLIError (Command, a) -> Maybe ProviderSettings
providerOf = \case
    Right (RegistryInspect a, _) -> Just (readerProvider a)
    _ -> Nothing

-- | Every name Singular took the network and the provider from, and the vault.
removedVariables :: [String]
removedVariables =
    [ "SINGULAR_KOIOS_URL"
    , "SINGULAR_KOIOS_TOKEN_FILE"
    , "SINGULAR_NETWORK_MAGIC"
    , "SINGULAR_NETWORK_TIME"
    , "CKERI_KOIOS_URL"
    , "CKERI_KOIOS_TOKEN_FILE"
    , "CKERI_NETWORK_MAGIC"
    , "SINGULAR_VAULT"
    , "SINGULAR_PASSPHRASE"
    , "SINGULAR_WALLET_SKEY"
    ]

removedKeys :: [String]
removedKeys =
    [ "koios-url"
    , "koios-token-file"
    , "network-magic"
    , "network-time"
    , "vault"
    ]

spec :: Spec
spec = describe "the wallet command tree and its shared settings" $ do
    describe "a top-level submit" $
        it "is an unknown command" $
            parseInvocation
                []
                [ "submit"
                , "bundle.json"
                , "--witnesses"
                , "witnesses"
                , "--koios-url"
                , "http://koios.example"
                , "--network-magic"
                , "42"
                ]
                `shouldSatisfy` \case
                    Left (UnknownCommand ["submit"]) -> True
                    _ -> False
    describe "--version" $
        it "names the wallet library version beside Singular's own" $
            case parseInvocation [] ["--version"] of
                Right (Help text, _) -> do
                    -- Singular's own identity, then the wallet library's: its
                    -- release and the commit it was built from. Whether the
                    -- commit is stamped is a property of the packaged
                    -- program, held by the wallet help equality check.
                    drop 1 (lines text)
                        `shouldBe` ["cardano-wallet-tools " <> showVersion walletVersion]
                    showVersion walletVersion `shouldSatisfy` isInfixOf "-commit-"
                other -> expectationFailure (show (fmap fst other))
    describe "the network and the provider of a registry command" $ do
        it "come from the shared settings' variables" $
            providerOf
                ( parseInvocationFrom
                    ( Sources
                        [ ("CWT_KOIOS_URL", "http://shared.example/api/v1")
                        , ("CWT_NETWORK_MAGIC", "42")
                        ]
                        (Right [])
                    )
                    inspectLine
                )
                `shouldBe` Just provider
        it "come from the wallet configuration file the shared settings name" $
            withSystemTempDirectory "wallet-mount" $ \dir -> do
                let file = dir </> "wallet.yaml"
                writeFile
                    file
                    ( unlines
                        [ "koios-url: http://shared.example/api/v1"
                        , "network-magic: 42"
                        ]
                    )
                sources <-
                    loadInvocationSources [] (inspectLine <> ["--wallet-config", file])
                providerOf
                    (parseInvocationFrom sources (inspectLine <> ["--wallet-config", file]))
                    `shouldBe` Just provider
    describe "the vault of a registry write" $ do
        let create =
                [ "registry"
                , "create"
                , "--application-policy"
                , replicate 56 'a'
                , "--blueprint"
                , "plutus.json"
                ]
            chain =
                [ ("CWT_KOIOS_URL", "http://shared.example/api/v1")
                , ("CWT_NETWORK_MAGIC", "42")
                ]
            signerOf = \case
                Right (StateCreate args, _) -> show (writeSigner (stateCreateWrite args))
                other -> "not a registry create: " <> show (fmap fst other)
        it "comes from the variable of the shared settings" $
            signerOf
                ( parseInvocationFrom
                    ( Sources
                        (chain <> [("CWT_SIGNING_KEY_VAULT", "alice.vault")])
                        (Right [])
                    )
                    create
                )
                `shouldSatisfy` isInfixOf "SignerVault \"alice.vault\""
        it "comes from the flag of the shared settings" $
            signerOf
                ( parseInvocationFrom
                    (Sources chain (Right []))
                    (create <> ["--signing-key-vault", "flag.vault"])
                )
                `shouldSatisfy` isInfixOf "SignerVault \"flag.vault\""
        it "comes from the wallet configuration file the shared settings name" $
            withSystemTempDirectory "wallet-mount" $ \dir -> do
                let file = dir </> "wallet.yaml"
                    line' = create <> ["--wallet-config", file]
                writeFile
                    file
                    ( unlines
                        [ "koios-url: http://shared.example/api/v1"
                        , "network-magic: 42"
                        , "signing-key-vault: file.vault"
                        , "vault-identity: bob"
                        ]
                    )
                sources <- loadInvocationSources [] line'
                let said = signerOf (parseInvocationFrom sources line')
                said `shouldSatisfy` isInfixOf "SignerVault \"file.vault\""
                said `shouldSatisfy` isInfixOf "bob"
        it "the key file comes from the wallet file" $
            withSystemTempDirectory "wallet-mount" $ \dir -> do
                let file = dir </> "wallet.yaml"
                    line' = create <> ["--wallet-config", file]
                writeFile
                    file
                    ( unlines
                        [ "koios-url: http://shared.example/api/v1"
                        , "network-magic: 42"
                        , "signing-key: file.skey"
                        ]
                    )
                sources <- loadInvocationSources [] line'
                signerOf (parseInvocationFrom sources line')
                    `shouldSatisfy` isInfixOf "SignerKeyFile \"file.skey\""
        it "the payment key file is refused under its old flag, by name" $
            parseInvocationFrom
                (Sources chain (Right []))
                (create <> ["--wallet-skey", "alice.skey"])
                `shouldSatisfy` \case
                    Left (RemovedSetting "--wallet-skey") -> True
                    _ -> False
        it
            "the refusal of the old payment key flag says where the key file is named now"
            $ renderCLIError (RemovedSetting "--wallet-skey")
                `shouldSatisfy` \said ->
                    all
                        (`isInfixOf` said)
                        ["--wallet-skey", "--signing-key", "CWT_SIGNING_KEY"]
        it "the payment key file comes from the flag of the shared settings" $
            signerOf
                ( parseInvocationFrom
                    (Sources chain (Right []))
                    (create <> ["--signing-key", "alice.skey"])
                )
                `shouldSatisfy` isInfixOf "SignerKeyFile \"alice.skey\""
        it
            "the payment key file comes from the variable of the shared settings"
            $ signerOf
                ( parseInvocationFrom
                    ( Sources
                        (chain <> [("CWT_SIGNING_KEY", "alice.skey")])
                        (Right [])
                    )
                    create
                )
                `shouldSatisfy` isInfixOf "SignerKeyFile \"alice.skey\""
        it "the old key variable beside the shared one is refused by name" $
            parseInvocationFrom
                ( Sources
                    ( chain
                        <> [ ("SINGULAR_WALLET_SKEY", "old.skey")
                           , ("CWT_SIGNING_KEY", "new.skey")
                           ]
                    )
                    (Right [])
                )
                create
                `shouldSatisfy` \case
                    Left (RemovedSetting "SINGULAR_WALLET_SKEY") -> True
                    _ -> False
        it "is refused under its old flag, by name" $
            parseInvocationFrom
                (Sources chain (Right []))
                (create <> ["--vault", "alice.vault"])
                `shouldSatisfy` \case
                    Left (BadValue "--vault" _) -> True
                    _ -> False
    describe "a removed name that is still set" $ do
        forM_ removedVariables $ \name ->
            it (name <> " is refused by name") $
                parseInvocationFrom
                    ( Sources
                        [ (name, "x")
                        , ("CWT_KOIOS_URL", "http://shared.example/api/v1")
                        , ("CWT_NETWORK_MAGIC", "42")
                        ]
                        (Right [])
                    )
                    inspectLine
                    `shouldSatisfy` \case
                        Left (RemovedSetting n) -> n == name
                        _ -> False
        forM_ removedKeys $ \key ->
            it ("the singular.json key " <> key <> " is refused by name") $
                configFromValue
                    program
                    "singular.json"
                    (object [Key.fromString key .= String "x"])
                    `shouldSatisfy` \case
                        Left why -> key `isInfixOf` why
                        Right _ -> False
    describe "a registry command without the shared settings" $
        it "is refused" $
            parseInvocation [] inspectLine `shouldSatisfy` isLeft
    describe "the shared settings are the only source of the network" $ do
        it "a registry address does not supply the network" $
            fmap
                fst
                ( parseInvocationFrom
                    (Sources [("CWT_KOIOS_URL", "http://shared.example/api/v1")] (Right []))
                    (inspectLine <> ["--registry", registryAddress42])
                )
                `shouldBe` Left (MissingFlag "--network-magic")
        it "a network magic out of range is refused, not wrapped" $
            parseInvocationFrom
                (Sources [("CWT_KOIOS_URL", "http://shared.example/api/v1")] (Right []))
                (inspectLine <> ["--network-magic", "4294967338"])
                `shouldSatisfy` isLeft
        it "a url alone in the shared settings is refused by the library" $ do
            sources <-
                loadInvocationSources
                    [("CWT_KOIOS_URL", "http://shared.example/api/v1")]
                    inspectLine
            sourceConfig sources `shouldSatisfy` isLeft
        it "a network magic out of range is refused by the library" $ do
            sources <-
                loadInvocationSources
                    [("CWT_KOIOS_URL", "http://shared.example/api/v1")]
                    (inspectLine <> ["--network-magic", "4294967338"])
            sourceConfig sources `shouldSatisfy` isLeft
    describe "a configuration file that cannot be read"
        $ forM_
            [
                ( "a type error beside a retired key"
                , "{\"blueprint\": true, \"koios-url\": \"x\"}"
                )
            , ("a file that is not JSON", "not json")
            ]
        $ \(label, body) ->
            it (label <> " is refused whole, for the wallet commands too") $
                withSystemTempDirectory "wallet-mount" $ \dir -> do
                    let file = dir </> "singular.json"
                    writeFile file body
                    refuseRetiredSettings [("SINGULAR_CONFIG", file)]
                        >>= (`shouldSatisfy` isLeft)
    describe "a retired setting still set" $
        forM_ removedVariables $ \name ->
            it (name <> " is refused for the wallet commands too") $
                refuseRetiredSettings
                    [ (name, "x")
                    , ("CWT_KOIOS_URL", "http://shared.example/api/v1")
                    , ("CWT_NETWORK_MAGIC", "42")
                    ]
                    `shouldReturn` Left (RemovedSetting name)

-- | An address on the development network, as the registry's own address.
registryAddress42 :: String
registryAddress42 =
    fromMaybe
        (error "WalletMountSpec: no address for the token")
        (addressOf 42 (replicate 56 'a' <> "." <> replicate 64 'b'))
