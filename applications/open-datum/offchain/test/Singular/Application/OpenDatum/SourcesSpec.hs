{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Application.OpenDatum.SourcesSpec
Description : open-datum reads its standing settings from the environment and a file
License     : Apache-2.0

The chain (@koios-url@, @network-time@, @network-magic@), the compiled
contracts (@blueprint@), the registry (@state-dir@, @state-token@), the Koios
token file, the tracing and the vault are typed on every command today. Each
has three forms: the flag, the variable @SINGULAR_<NAME>@ and the key @<name>@
of one JSON file. With the first six in the file, @open-datum insert --key
alice --payload payload.json --signing-key-vault alice.vault@ is a whole command and
means what the same command with the six flags means. A vault from the
environment or the file is never joined to a key file or an external signer on
the line.
-}
module Singular.Application.OpenDatum.SourcesSpec (spec) where

import Control.Monad (forM_)
import Data.Either (isRight)
import Data.List (isInfixOf, nub, sort)
import Data.Maybe (fromMaybe, isJust)
import Data.Text qualified as T
import Singular.Application.OpenDatum.Command
    ( CLIError (..)
    , loadOpenDatumSources
    , openDatumRefusalHint
    , openDatumVersion
    , parseOpenDatumInvocation
    , parseOpenDatumInvocationFrom
    , renderCLIError
    )
import Singular.Application.OpenDatum.Help (openDatumProgram)
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , Program
    , helpText
    , leafShape
    , programLeaves
    , shapeFlags
    )
import Singular.CLI.Sources (Sources (..))
import Singular.Registry.AddressOracle (addressOf)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)

program :: Program
program = openDatumProgram openDatumVersion

token :: String
token = replicate 56 'a' <> "." <> replicate 64 'b'

{- | The address of the token on the development network (network magic 42), as
the bech32 package writes it: the registry setting agrees with the state token
and the network magic the table gives beside it.
-}
registryAddress :: String
registryAddress =
    fromMaybe
        (error "SourcesSpec: no address for the token")
        (addressOf 42 token)

-- | The standing settings but the vault: flag, variable, key and a value each; a setting of the wallet library has no key.
settings :: [(String, String, String, String)]
settings =
    [
        ( "--koios-url"
        , "CWT_KOIOS_URL"
        , ""
        , "http://koios.example"
        )
    , ("--network-time", "CWT_NETWORK_TIME", "", "/times")
    , ("--network-magic", "CWT_NETWORK_MAGIC", "", "42")
    , ("--blueprint", "SINGULAR_BLUEPRINT", "blueprint", "plutus.json")
    , ("--state-dir", "SINGULAR_STATE_DIR", "state-dir", "/state")
    , ("--state-token", "SINGULAR_STATE_TOKEN", "state-token", token)
    , ("--registry", "SINGULAR_REGISTRY", "registry", registryAddress)
    ,
        ( "--koios-token-file"
        , "CWT_KOIOS_TOKEN_FILE"
        , ""
        , "koios.token"
        )
    , ("--trace", "SINGULAR_TRACE", "trace", "how")
    , ("--trace-to", "SINGULAR_TRACE_TO", "trace-to", "stderr")
    , ("--trace-format", "SINGULAR_TRACE_FORMAT", "trace-format", "json")
    ]

flagOf :: (String, String, String, String) -> String
flagOf (f, _, _, _) = f

-- | Each command with what it needs beside the standing settings.
commands :: [(String, [String])]
commands =
    [ ("create", ["--signing-key-vault", "alice.vault"])
    , ("fold", ["--pending", pending, "--signing-key-vault", "alice.vault"])
    ,
        ( "insert"
        ,
            [ "--key"
            , "alice"
            , "--payload"
            , "payload.json"
            , "--signing-key-vault"
            , "alice.vault"
            ]
        )
    ,
        ( "reclaim"
        , ["--pending", pending, "--signing-key-vault", "alice.vault"]
        )
    ,
        ( "cleanup"
        , ["--pending", pending, "--signing-key-vault", "alice.vault"]
        )
    ,
        ( "update"
        ,
            [ "--holding"
            , pending
            , "--payload"
            , "payload.json"
            , "--signing-key-vault"
            , "alice.vault"
            ]
        )
    ,
        ( "terminate"
        , ["--holding", pending, "--signing-key-vault", "alice.vault"]
        )
    ]
  where
    pending = replicate 64 'a' <> "#0"

-- | The standing settings a command declares, but the vault.
takenBy :: String -> [(String, String, String, String)]
takenBy name =
    [ s
    | s <- settings
    , Just leaf <-
        [ lookup
            (last (words name))
            [(leafName l, l) | l <- programLeaves program]
        ]
    , flagOf s `elem` map flagName (shapeFlags (leafShape leaf))
    ]

line :: String -> [(String, String, String, String)] -> [String]
line name kept =
    words name
        <> concat [[f, v] | (f, _, _, v) <- kept]
        <> fromMaybe [] (lookup name commands)

meaning :: [String] -> Either CLIError String
meaning = fmap show . parseOpenDatumInvocation []

withEnvironment
    :: [(String, String)] -> [String] -> Either CLIError String
withEnvironment environment =
    fmap show
        . parseOpenDatumInvocationFrom (Sources environment (Right []))

-- | A rendering without the passphrase a vault signer carries.
carriedAway :: String -> String
carriedAway =
    T.unpack
        . T.replace (T.pack " (Just <passphrase>)") (T.pack " Nothing")
        . T.pack

refusedNaming :: [String] -> Either CLIError String -> Bool
refusedNaming needles (Left (ConfigRefused why)) = all (`isInfixOf` why) needles
refusedNaming _ _ = False

withFile :: [(String, String)] -> [String] -> Either CLIError String
withFile pairs =
    fmap show
        . parseOpenDatumInvocationFrom (Sources [] (Right pairs))

spec :: Spec
spec = describe "the settings given by the environment and a config file" $ do
    -- The command of the Demo 1 runbook: insert --key alice
    -- --payload payload.json --signing-key-vault alice.vault, with the settings in the file.
    it "needs only its own options once the settings are in the file" $ do
        let whole = line "insert" (takenBy "insert")
        meaning whole `shouldSatisfy` isRight
        withFile
            [(k, v) | (_, _, k, v) <- takenBy "insert", not (null k)]
            (line "insert" [s | s@(_, _, k, _) <- takenBy "insert", null k])
            `shouldBe` meaning whole
    forM_ (map fst commands) $ \name ->
        describe ("open-datum " <> name) $ do
            let taken = takenBy name
            it "takes the settings it declares from the variables" $
                withEnvironment
                    [(variable, v) | (_, variable, _, v) <- taken]
                    (line name [])
                    `shouldBe` meaning (line name taken)
            it "takes the settings it declares from the file" $
                withFile
                    [(k, v) | (_, _, k, v) <- taken, not (null k)]
                    (line name (filter (\(_, _, k, _) -> null k) taken))
                    `shouldBe` meaning (line name taken)
            it "has a line with every setting typed that is accepted" $
                meaning (line name taken) `shouldSatisfy` isRight
            it "lists the three forms of each on its help page" $
                forM_ taken $ \(flag, variable, key, _) ->
                    helpText program [] (words name)
                        `shouldSatisfy` \page ->
                            all
                                (`isInfixOf` page)
                                ([flag, "env: " <> variable] <> [key <> ": " | not (null key)])
    describe "the payment key file" $ do
        let bare =
                words "insert"
                    <> concat [[f, v] | (f, _, _, v) <- takenBy "insert"]
                    <> ["--key", "alice", "--payload", "payload.json"]
        it "comes from the wallet configuration file the shared settings name" $
            withSystemTempDirectory "open-datum-wallet-config" $ \dir -> do
                let file = dir </> "wallet.yaml"
                    line' = bare <> ["--wallet-config", file]
                writeFile file "signing-key: file.skey\n"
                sources <- loadOpenDatumSources [] line'
                fmap fst (parseOpenDatumInvocationFrom sources line')
                    `shouldSatisfy` either
                        (const False)
                        (isInfixOf "SignerKeyFile \"file.skey\"" . show)
        it "the old key variable beside the shared one is refused by name" $
            parseOpenDatumInvocation
                [ ("SINGULAR_WALLET_SKEY", "old.skey")
                , ("CWT_SIGNING_KEY", "new.skey")
                ]
                bare
                `shouldSatisfy` either
                    ( \case
                        RemovedSetting "SINGULAR_WALLET_SKEY" -> True
                        _ -> False
                    )
                    (const False)
        it
            "is refused under its old flag by name, naming where it is given now"
            $ do
                parseOpenDatumInvocation [] (bare <> ["--wallet-skey", "alice.skey"])
                    `shouldSatisfy` either
                        ( \refusal ->
                            all
                                (`isInfixOf` renderCLIError refusal)
                                [ "--wallet-skey"
                                , "--signing-key"
                                , "CWT_SIGNING_KEY"
                                , "wallet configuration file"
                                ]
                        )
                        (const False)
    describe "the vault" $ do
        let bare =
                words "insert"
                    <> concat [[f, v] | (f, _, _, v) <- takenBy "insert"]
                    <> ["--key", "alice", "--payload", "payload.json"]
            signed = meaning (bare <> ["--signing-key-vault", "alice.vault"])
        it "left out is read from CWT_SIGNING_KEY_VAULT" $ do
            signed `shouldSatisfy` isRight
            withEnvironment [("CWT_SIGNING_KEY_VAULT", "alice.vault")] bare
                `shouldBe` signed
        it "is shown with its variable and its key on the help page" $
            helpText program [] ["insert"]
                `shouldSatisfy` \page ->
                    all (`isInfixOf` page) ["env: CWT_SIGNING_KEY_VAULT"]
        forM_
            [ ("--signing-key", "alice.skey")
            ,
                ( "--wallet-address"
                , "addr_test1vpd95kj6tfd95kj6tfd95kj6tfd95kj6tfd95kj6tfd95ksypknf7"
                )
            , ("--bundle", "bundle.json")
            ]
            $ \(flag, value) -> do
                it
                    ( "from the variable is refused with "
                        <> flag
                        <> " on the line, naming both"
                    )
                    $ refusedNaming
                        ["--signing-key-vault", "the variable CWT_SIGNING_KEY_VAULT", flag]
                        ( withEnvironment
                            [("CWT_SIGNING_KEY_VAULT", "alice.vault")]
                            (bare <> [flag, value])
                        )
                        `shouldBe` True
    describe "the passphrase" $ do
        let environmentEntry = "CWT_PASSPHRASE The vault passphrase"
        it
            "is not a setting: CWT_PASSPHRASE in the environment adds no flag to a command line, a vault signer only carries it"
            $ forM_ (map fst commands)
            $ \name ->
                fmap
                    carriedAway
                    ( withEnvironment
                        [("CWT_PASSPHRASE", "weak")]
                        (line name (takenBy name))
                    )
                    `shouldBe` meaning (line name (takenBy name))
        it
            "is listed for development networks only on the help of every command that opens a vault"
            $ forM_ (map fst commands)
            $ \name ->
                unwords (words (helpText program [] (words name)))
                    `shouldSatisfy` \page ->
                        all
                            (`isInfixOf` page)
                            [ environmentEntry
                            , "development network only"
                            , "mainnet (764824073)"
                            , "preprod (1)"
                            , "preview (2)"
                            ]
    describe "the declaration" $ do
        let everyFlag = nub (concatMap (shapeFlags . leafShape) (programLeaves program))
        it "gives the same seven settings three forms as singular" $
            sort (nub [flagName f | f <- everyFlag, isJust (flagConfig f)])
                `shouldBe` sort
                    [flagOf s | s@(_, _, k, _) <- settings, not (null k)]
    describe "a missing setting" $
        it "names its flag, its variable and its key" $
            openDatumRefusalHint (MissingFlag "--koios-url")
                `shouldSatisfy` any
                    ( \l ->
                        all
                            (`isInfixOf` l)
                            [ "--koios-url"
                            , "CWT_KOIOS_URL"
                            , "\"koios-url\""
                            , "wallet configuration file"
                            ]
                    )
    describe "a file that cannot be used" $ do
        it "is refused for a command that runs" $
            fmap
                fst
                ( parseOpenDatumInvocationFrom
                    (Sources [] (Left "the config file x.json is not JSON"))
                    ["fold"]
                )
                `shouldBe` Left (ConfigRefused "the config file x.json is not JSON")
        it "is ignored for help" $
            parseOpenDatumInvocationFrom
                (Sources [] (Left "the config file x.json is not JSON"))
                ["insert", "--help"]
                `shouldSatisfy` isRight
