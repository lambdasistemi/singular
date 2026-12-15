{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.SourcesSpec
Description : The settings a command line may leave to the environment and a file
License     : Apache-2.0

The standing settings (the chain, the compiled contracts, the registry, the Koios
token file, the tracing and the vault) have three forms: a flag, a variable and
a key of one JSON file. These cases
hold what a person is told: a setting left out of the command line is the
same setting given by its variable or by its key, the flag wins over the
variable and the variable over the file, a command takes only the settings it
declares, a file that says something it should not is refused in a sentence,
and a missing setting names all three of its forms.
-}
module Singular.CLI.SourcesSpec (spec) where

import Control.Monad (forM_)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson.Key qualified as Key (fromString)
import Data.Char (toUpper)
import Data.Either (isLeft, isRight)
import Data.List (isInfixOf, nub, sort)
import Data.Maybe (fromMaybe, isJust, isNothing)
import Singular.CLI.Command
    ( CLIError (..)
    , parseInvocation
    , parseInvocationFrom
    , refusalHint
    , singularVersion
    )
import Singular.CLI.Help (singularProgram)
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , Program
    , Raw (..)
    , exampleSettings
    , leafShape
    , programLeaves
    , shapeFlags
    , shortenedExample
    )
import Singular.CLI.Sources
    ( Sources (..)
    , configFromValue
    , configPath
    , loadSourcesAt
    )
import Singular.Registry.AddressOracle (addressOf)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)

program :: Program
program = singularProgram singularVersion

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

-- | The settings of the wallet library: flag, variable and a value each; no key of singular.json.
sharedSettings :: [(String, String, String)]
sharedSettings =
    [ ("--koios-url", "CWT_KOIOS_URL", "http://koios.example")
    , ("--network-time", "CWT_NETWORK_TIME", "/times")
    , ("--network-magic", "CWT_NETWORK_MAGIC", "42")
    , ("--koios-token-file", "CWT_KOIOS_TOKEN_FILE", "koios.token")
    ]

-- | The standing settings but the vault: flag, variable, key and a value each.
standingSettings :: [(String, String, String, String)]
standingSettings =
    [ ("--blueprint", "SINGULAR_BLUEPRINT", "blueprint", "plutus.json")
    , ("--state-dir", "SINGULAR_STATE_DIR", "state-dir", "/state")
    , ("--trace", "SINGULAR_TRACE", "trace", "how")
    , ("--trace-to", "SINGULAR_TRACE_TO", "trace-to", "stderr")
    , ("--trace-format", "SINGULAR_TRACE_FORMAT", "trace-format", "json")
    ]

-- | Every setting typed on a line: the standing ones and the shared ones.
settings :: [(String, String, String, String)]
settings =
    standingSettings
        <> [ (flag, variable, "", value)
           | (flag, variable, value) <- sharedSettings
           ]

-- | Registry settings used by the reader rather than the create command.
readerSettings :: [(String, String, String, String)]
readerSettings =
    [ ("--state-token", "SINGULAR_STATE_TOKEN", "state-token", token)
    , ("--registry", "SINGULAR_REGISTRY", "registry", registryAddress)
    ]

flagOf :: (String, String, String, String) -> String
flagOf (f, _, _, _) = f

-- | A registry create with the named settings on its command line and no signer.
foldBase :: [(String, String, String, String)] -> [String]
foldBase kept =
    ["registry", "create", "--application-policy", replicate 56 'a']
        <> concat [[f, v] | (f, _, _, v) <- kept]

-- | The same with a vault.
foldWith :: [(String, String, String, String)] -> [String]
foldWith kept = foldBase kept <> ["--vault", "alice.vault"]

meaning :: [String] -> Either CLIError String
meaning = fmap show . parseInvocation []

withEnvironment
    :: [(String, String)] -> [String] -> Either CLIError String
withEnvironment environment =
    fmap show
        . parseInvocationFrom (Sources environment (Right []))

withFile :: [(String, String)] -> [String] -> Either CLIError String
withFile pairs =
    fmap show . parseInvocationFrom (Sources [] (Right pairs))

spec :: Spec
spec = describe "the settings given by the environment and a config file" $ do
    it "has a command line with every setting typed that is accepted" $
        meaning (foldWith settings) `shouldSatisfy` isRight
    describe "each shared setting" $
        forM_ sharedSettings $ \(flag, variable, value) -> do
            let others = filter ((/= flag) . flagOf) settings
            it (flag <> " left out is read from " <> variable) $
                withEnvironment [(variable, value)] (foldWith others)
                    `shouldBe` meaning (foldWith settings)
            it (flag <> " has no key in singular.json") $
                withFile [(drop 2 flag, value)] (foldWith others)
                    `shouldBe` meaning (foldWith others)
            it
                (flag <> " names itself, its variable and its wallet key when missing")
                $ refusalHint (MissingFlag flag)
                    `shouldSatisfy` \ls ->
                        any
                            ( \l ->
                                all
                                    (`isInfixOf` l)
                                    [ flag
                                    , variable
                                    , "\"" <> drop 2 flag <> "\""
                                    , "wallet configuration file"
                                    ]
                            )
                            ls
    describe "each standing setting but the vault" $
        forM_ standingSettings $ \setting@(flag, variable, key, value) -> do
            let others = filter ((/= flag) . flagOf) settings
            it (flag <> " left out is read from " <> variable) $
                withEnvironment [(variable, value)] (foldWith others)
                    `shouldBe` meaning (foldWith settings)
            it (flag <> " left out is read from the key " <> key) $
                withFile [(key, value)] (foldWith others)
                    `shouldBe` meaning (foldWith settings)
            it (flag <> " names itself, its variable and its key when missing") $
                refusalHint (MissingFlag (flagOf setting))
                    `shouldSatisfy` \ls ->
                        any
                            ( \l ->
                                all
                                    (`isInfixOf` l)
                                    [flag, variable, "\"" <> key <> "\""]
                            )
                            ls
    describe "registry settings for inspection" $
        forM_ readerSettings $ \(flag, variable, key, value) -> do
            let line =
                    [ "registry"
                    , "inspect"
                    , "--key"
                    , "reader-key"
                    , "--koios-url"
                    , "http://koios.example"
                    ]
                        <> (if flag == "--state-token" then ["--network-magic", "42"] else [])
                complete = line <> [flag, value]
            it (flag <> " is read from its variable") $
                withEnvironment [(variable, value)] line `shouldBe` meaning complete
            it (flag <> " is read from its settings key") $
                withFile [(key, value)] line `shouldBe` meaning complete
    describe "precedence" $ do
        let at url =
                [ if f == "--blueprint" then (f, v, k, url) else s
                | s@(f, v, k, _) <- settings
                ]
            without = filter ((/= "--blueprint") . flagOf) settings
            environment = [("SINGULAR_BLUEPRINT", "env.json")]
            file = [("blueprint", "file.json")]
        it "gives the flag over the variable and the file" $
            fmap
                show
                ( parseInvocationFrom
                    (Sources environment (Right file))
                    (foldWith (at "flag.json"))
                )
                `shouldBe` meaning (foldWith (at "flag.json"))
        it "gives the variable over the file" $
            fmap
                show
                ( parseInvocationFrom
                    (Sources environment (Right file))
                    (foldWith without)
                )
                `shouldBe` meaning (foldWith (at "env.json"))
        it "gives the file when the line and the environment leave it out" $
            withFile file (foldWith without)
                `shouldBe` meaning (foldWith (at "file.json"))
    describe "the vault" $ do
        let signed = meaning (foldWith settings)
            rivalsOnTheLine =
                [ ("--wallet-skey", "alice.skey")
                ,
                    ( "--wallet-address"
                    , "addr_test1vpd95kj6tfd95kj6tfd95kj6tfd95kj6tfd95kj6tfd95ksypknf7"
                    )
                , ("--bundle", "bundle.json")
                ]
        it "left out is read from SINGULAR_VAULT" $
            withEnvironment
                [("SINGULAR_VAULT", "alice.vault")]
                (foldBase settings)
                `shouldBe` signed
        it "left out is read from the key vault" $
            withFile [("vault", "alice.vault")] (foldBase settings)
                `shouldBe` signed
        it "gives the flag over the variable and the variable over the file" $ do
            let typed = foldBase settings <> ["--vault", "typed.vault"]
            withEnvironment [("SINGULAR_VAULT", "env.vault")] typed
                `shouldBe` meaning typed
            fmap
                show
                ( parseInvocationFrom
                    ( Sources
                        [("SINGULAR_VAULT", "env.vault")]
                        (Right [("vault", "file.vault")])
                    )
                    (foldBase settings)
                )
                `shouldBe` meaning (foldBase settings <> ["--vault", "env.vault"])
        it "keeps the descriptor of its passphrase on the line" $ do
            withEnvironment
                [("SINGULAR_VAULT", "alice.vault")]
                (foldBase settings <> ["--passphrase-fd", "3"])
                `shouldBe` meaning (foldWith settings <> ["--passphrase-fd", "3"])
            withEnvironment
                [("SINGULAR_VAULT", "alice.vault"), ("SINGULAR_PASSPHRASE_FD", "3")]
                (foldBase settings)
                `shouldBe` signed
        forM_ rivalsOnTheLine $ \(flag, value) -> do
            let line' = foldBase settings <> [flag, value]
            it
                ( "from the variable is refused with "
                    <> flag
                    <> " on the line, naming both"
                )
                $ withEnvironment [("SINGULAR_VAULT", "alice.vault")] line'
                    `shouldSatisfy` refusedNaming
                        ["--vault", "the variable SINGULAR_VAULT", flag, "unset the variable"]
            it
                ( "from the file is refused with "
                    <> flag
                    <> " on the line, naming both"
                )
                $ withFile [("vault", "alice.vault")] line'
                    `shouldSatisfy` refusedNaming
                        ["--vault", "\"vault\" key of singular.json", flag, "remove the key"]
            it ("typed with " <> flag <> " is the refusal it always was") $
                meaning (line' <> ["--vault", "alice.vault"])
                    `shouldSatisfy` \case
                        Left (BadValue _ _) -> True
                        _ -> False
        it "names the file the settings were read from" $
            fmap
                show
                ( parseInvocationFrom
                    ( Sources
                        [("SINGULAR_CONFIG", "mine.json")]
                        (Right [("vault", "alice.vault")])
                    )
                    (foldBase settings <> ["--wallet-skey", "alice.skey"])
                )
                `shouldSatisfy` refusedNaming ["\"vault\" key of mine.json"]
        it "is not refused when the line names no other signer" $
            withEnvironment
                [("SINGULAR_VAULT", "alice.vault")]
                (foldBase settings <> ["--passphrase-fd", "0"])
                `shouldSatisfy` isRight
        it "does not hold up a request for help" $
            withEnvironment
                [("SINGULAR_VAULT", "alice.vault")]
                (foldBase settings <> ["--wallet-skey", "alice.skey", "--help"])
                `shouldSatisfy` isRight
    describe "an empty setting" $ do
        let without = filter ((/= "--blueprint") . flagOf) settings
        it "is not a setting in the environment" $
            withEnvironment [("SINGULAR_BLUEPRINT", "")] (foldWith without)
                `shouldBe` meaning (foldWith without)
        it "is not a setting in the file" $
            withFile [("blueprint", "")] (foldWith without)
                `shouldBe` meaning (foldWith without)
    describe "a file that cannot be used" $ do
        it "is refused for a command that runs, before any missing flag" $
            fmap
                fst
                ( parseInvocationFrom
                    (Sources [] (Left "the config file x.json does not exist"))
                    ["registry", "create", "--application-policy", replicate 56 'a']
                )
                `shouldBe` Left (ConfigRefused "the config file x.json does not exist")
        it "is ignored for a request for help" $
            parseInvocationFrom
                (Sources [] (Left "the config file x.json does not exist"))
                ["registry", "create", "--help"]
                `shouldSatisfy` isRight
    describe "the keys of a file" $ do
        let read' = configFromValue program "demo.json"
        it "are the settings, numbers allowed" $
            read'
                ( object
                    [ "blueprint" .= String "plutus.json"
                    , "state-dir" .= Number 42
                    ]
                )
                `shouldSatisfy` \case
                    Right pairs ->
                        sort pairs
                            == [ ("blueprint", "plutus.json")
                               , ("state-dir", "42")
                               ]
                    Left _ -> False
        it "may be null, which is no setting" $
            read' (object ["blueprint" .= Null])
                `shouldBe` Right [("blueprint", "")]
        it "name the nearest setting for a misspelling" $
            read' (object ["blueprin" .= String "x"])
                `shouldSatisfy` mentions ["demo.json", "did you mean \"blueprint\""]
        it "refuse a passphrase in words about passphrases" $
            read' (object ["passphrase" .= String "x"])
                `shouldSatisfy` mentions ["passphrase is never read from a file"]
        it "refuse a setting that is typed on the command line" $ do
            let typedOnly =
                    [ "passphrase-fd"
                    , "wallet-skey"
                    , "wallet-address"
                    , "bundle"
                    , "config"
                    ]
            forM_ typedOnly $ \name ->
                read' (object [Key.fromString name .= String "x"])
                    `shouldSatisfy` mentions ["cannot come from a file", name]
        it "refuse a value that is not text or a number" $ do
            read' (object ["blueprint" .= Bool True]) `shouldSatisfy` isLeft
            read' (object ["blueprint" .= Array mempty]) `shouldSatisfy` isLeft
        it "refuse a file that is not one object" $
            read' (Array mempty) `shouldSatisfy` isLeft
    describe "the file a command names" $ do
        it "is the flag, then the variable" $ do
            configPath
                [("SINGULAR_CONFIG", "env.json")]
                (Raw [] [("--config", Just "flag.json")])
                `shouldBe` Just "flag.json"
            configPath [("SINGULAR_CONFIG", "env.json")] (Raw [] [])
                `shouldBe` Just "env.json"
            configPath [("SINGULAR_CONFIG", "")] (Raw [] []) `shouldBe` Nothing
        it "is read, or refused in a sentence when it is not there" $
            withSystemTempDirectory "sources" $ \dir -> do
                writeFile
                    (dir </> "demo.json")
                    "{\"blueprint\": \"plutus.json\"}"
                writeFile (dir </> "broken.json") "not json"
                found <-
                    loadSourcesAt
                        (dir </> "none.json")
                        program
                        []
                        (Raw [] [("--config", Just (dir </> "demo.json"))])
                sourceConfig found
                    `shouldBe` Right [("blueprint", "plutus.json")]
                missing <-
                    loadSourcesAt
                        (dir </> "none.json")
                        program
                        []
                        (Raw [] [("--config", Just (dir </> "absent.json"))])
                sourceConfig missing
                    `shouldSatisfy` mentionsLeft ["absent.json", "does not exist"]
                broken <-
                    loadSourcesAt
                        (dir </> "none.json")
                        program
                        []
                        (Raw [] [("--config", Just (dir </> "broken.json"))])
                sourceConfig broken
                    `shouldSatisfy` mentionsLeft ["broken.json", "is not JSON"]
        it "is the default file when it is there and none is named" $
            withSystemTempDirectory "sources" $ \dir -> do
                writeFile (dir </> "default.json") "{\"blueprint\": \"plutus.json\"}"
                present <-
                    loadSourcesAt (dir </> "default.json") program [] (Raw [] [])
                sourceConfig present `shouldBe` Right [("blueprint", "plutus.json")]
                absent <- loadSourcesAt (dir </> "absent.json") program [] (Raw [] [])
                sourceConfig absent `shouldBe` Right []
    describe "the declaration" $ do
        let everyFlag = nub (concatMap (shapeFlags . leafShape) (programLeaves program))
            standing = [f | f <- everyFlag, isJust (flagConfig f)]
            shared =
                [ f
                | f <- everyFlag
                , isJust (flagEnvironment f)
                , isNothing (flagConfig f)
                ]
        it "gives exactly these eight settings three forms" $
            sort (nub (map flagName standing))
                `shouldBe` sort ("--vault" : map flagOf (standingSettings <> readerSettings))
        it
            "gives the shared settings the variables of the wallet library and no key"
            $ sort
                ( nub
                    [ (flagName f, flagEnvironment f)
                    | f <- shared
                    , flagName f `elem` map (\(a, _, _) -> a) sharedSettings
                    ]
                )
                `shouldBe` sort [(flag, Just variable) | (flag, variable, _) <- sharedSettings]
        it "names each variable and key after its flag" $
            forM_ standing $ \f -> do
                let name = drop 2 (flagName f)
                flagEnvironment f
                    `shouldBe` Just
                        ("SINGULAR_" <> map (\c -> if c == '-' then '_' else toUpper c) name)
                flagConfig f `shouldBe` Just name
        it "gives no passphrase an environment variable or a key" $
            [ flagName f
            | f <- everyFlag
            , "pass" `isInfixOf` flagName f
            , isJust (flagEnvironment f) || isJust (flagConfig f)
            ]
                `shouldBe` []
    describe "an example in the help that leaves its settings to the file" $
        forM_ (programLeaves program) $ \leaf ->
            forM_ (shortened leaf) $ \(full, short) ->
                it (leafName leaf <> " means the example with every setting typed") $ do
                    let pairs =
                            [ (key, placeholder value)
                            | (flag, _, key, _) <- settings <> readerSettings
                            , (name, value) <- adjacent full
                            , name == flag
                            ]
                    meaning (placeholders full)
                        `shouldBe` withFile pairs (placeholders short)
  where
    mentions needles = \case
        Left why -> all (`isInfixOf` why) needles
        Right _ -> False
    mentionsLeft = mentions
    refusedNaming needles = \case
        Left (ConfigRefused why) -> all (`isInfixOf` why) needles
        _ -> False
    shortened leaf =
        [ (words' full, words' short)
        | not (null (leafExamples leaf))
        , Just shortLines <-
            [shortenedExample (exampleSettings leaf) (leafExamples leaf)]
        , let full = leafExamples leaf
              short = shortLines
        ]
    -- The command line an example is: its words after the program's name.
    words' ls = drop 1 (filter (/= "\\") (words (unwords ls)))
    adjacent ws = zip ws (drop 1 ws)
    placeholders = map placeholder
    placeholder = \case
        "<policy>.<name>" -> token
        "<address>" -> registryAddress
        w -> w
