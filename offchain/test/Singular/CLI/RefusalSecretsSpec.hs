{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.CLI.RefusalSecretsSpec
Description : No refusal made while the settings are read repeats a secret part of an address
License     : Apache-2.0

A provider address may carry a user, a password, a query or a fragment, and
any of them may be a secret. These rows put such an address, each part marked,
wherever an address can be given: on the command line, in the environment, in
the wallet configuration file and in the program's own file. Whatever is then
refused, the refusal repeats no mark.

A shared setting given twice on the line is refused with the setting's name
and the fact that it was given twice, and nothing else.

The settings are read from the lists in the code, so a setting added later is
covered without a row written for it.
-}
module Singular.CLI.RefusalSecretsSpec (spec) where

import Control.Exception (try)
import Control.Monad (forM_)
import Data.Char (toUpper)
import Data.List (isInfixOf, nub)
import Data.Maybe (maybeToList)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (stderr)
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import Singular.CLI.Command
    ( InvocationBinary (..)
    , binaryHint
    , loadInvocationSourcesFor
    , parseInvocationFrom
    , refusalHintFor
    , renderCLIErrorFor
    , retiredEnvironment
    , singularBinary
    , singularVersion
    )
import Singular.CLI.Help (singularProgram)
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , commandPaths
    , leafAt
    , shapeFlags
    )
import Singular.CLI.Packaged
    ( composePackaged
    , neutralPackaged
    , readPackaged
    )
import Singular.CLI.Root (runSingular)
import Singular.CLI.WalletMount (providerFlags, signerFlags)
import Singular.Registry.RunStreams (captured, said)

-- | The marks, one for each secret part of an address.
marks :: [String]
marks = ["USERMARK", "PASSMARK", "QUERYMARK", "FRAGMARK"]

marked :: String
marked =
    "https://USERMARK:PASSMARK@example.invalid:9/path?probe=QUERYMARK#FRAGMARK"

-- | Addresses whose secret part holds what a flag is cut at, or is all there is.
oddlyMarked :: [String]
oddlyMarked =
    [ "https://USERMARK:12=PASSMARK@example.invalid/path"
    , "http://USERMARK:12/PASSMARK@example.invalid"
    , "USERMARK:PASSMARK@example.invalid"
    ]

showsNoMark :: String -> Expectation
showsNoMark text =
    text `shouldSatisfy` \shown -> not (any (`isInfixOf` shown) marks)

policy :: String
policy = replicate 56 'a'

-- | The chain settings, one of each, as a line gives them.
chain :: [(String, String)]
chain =
    [ ("--koios-url", "http://koios.example/api/v1")
    , ("--network-magic", "42")
    ]

-- | A command, and the shared settings it takes.
data Shared = Shared
    { sharedName :: String
    , sharedWords :: [String]
    , sharedTakes :: [String]
    }

create :: Shared
create =
    Shared
        "registry create"
        [ "registry"
        , "create"
        , "--application-policy"
        , policy
        , "--blueprint"
        , "plutus.json"
        ]
        (nub (providerFlags <> signerFlags))

inspect :: Shared
inspect =
    Shared
        "registry inspect"
        [ "registry"
        , "inspect"
        , "--key"
        , "reader-key"
        , "--state-token"
        , policy <> "." <> replicate 64 'b'
        ]
        providerFlags

pairs :: [(String, String)] -> [String]
pairs = concatMap (\(name, given) -> [name, given])

-- | The command with the chain settings it is not given otherwise.
lineWithout :: [String] -> Shared -> [String]
lineWithout given command =
    sharedWords command
        <> pairs (filter ((`notElem` given) . fst) chain)

-- | A value each shared setting can be given.
settingValue :: String -> String
settingValue = \case
    "--koios-url" -> "http://koios.example/api/v1"
    "--network-magic" -> "42"
    "--passphrase-fd" -> "3"
    "--vault-identity" -> "alice"
    _ -> "a.file"

{- | What reading a command line prints when it refuses it, as the packaged
program prints it; nothing when the line is read.
-}
printed :: [(String, String)] -> [String] -> IO String
printed environment args = do
    (returned, _, errors) <- captured (try reading)
    pure (said errors <> either left id returned)
  where
    left code = "left with " <> show (code :: ExitCode)
    reading = case composePackaged neutralPackaged of
        Left why -> fail why
        Right binary -> do
            sources <- loadInvocationSourcesFor binary environment args
            pure $ case readPackaged neutralPackaged binary sources args of
                Right _ -> ""
                Left err ->
                    unlines $
                        renderCLIErrorFor "singular" err
                            : refusalHintFor (binaryProgram binary) err
                                <> binaryHint binary args

-- | Something was refused, and the refusal repeats no mark.
refusesWithoutMarks :: String -> Expectation
refusesWithoutMarks text = do
    text `shouldNotBe` ""
    showsNoMark text

{- | The status and the refusal of a run of the program, whether it returned
its status or left with it, as the wallet library does.
-}
refused :: [String] -> IO (ExitCode, String)
refused args = do
    (code, _, errors) <-
        captured (try (runSingular neutralPackaged (Just stderr) [] args))
    pure (either id id code, said errors)

{- | The setting is named as given twice on the first line, which holds no
value; the usage lines below it repeat no mark.
-}
saysGivenTwice :: String -> (ExitCode, String) -> Expectation
saysGivenTwice flag (code, text) = do
    (code, take 1 (lines text))
        `shouldBe` ( ExitFailure 2
                   , ["singular: " <> flag <> " is given twice: give it once"]
                   )
    showsNoMark text

-- | Every flag of every command, as the program declares them.
declared :: [Flag]
declared =
    nub
        [ flag
        | path <- commandPaths program
        , leaf <- maybeToList (leafAt program path)
        , flag <- shapeFlags (leafShape leaf)
        ]
  where
    program = singularProgram singularVersion

-- | The variable the wallet library reads for one of its flags.
walletVariable :: String -> String
walletVariable =
    ("CWT_" <>)
        . map (\c -> if c == '-' then '_' else toUpper c)
        . drop 2

-- | The settings the wallet library reads from a variable and from its file.
walletSettings :: [String]
walletSettings =
    filter
        (`notElem` ["--wallet-config", "--passphrase-fd"])
        (nub (providerFlags <> signerFlags))

environmentVariables :: [String]
environmentVariables =
    nub $
        map walletVariable walletSettings
            <> ["CWT_CONFIG_FILE", "CWT_PASSPHRASE", "SINGULAR_CONFIG"]
            <> [name | Flag{flagEnvironment = Just name} <- declared]
            <> retiredEnvironment

-- | A file of settings, for one action.
withFile :: String -> String -> (FilePath -> IO a) -> IO a
withFile name contents act =
    withSystemTempDirectory "refusal-secrets" $ \dir -> do
        writeFile (dir </> name) contents
        act (dir </> name)

spec :: Spec
spec = describe "a refusal made while the settings are read" $ do
    describe "a shared setting given twice is named, and nothing repeated" $ do
        it "the address, as reported" $
            refused
                [ "registry"
                , "create"
                , "--network-magic"
                , "42"
                , "--koios-url"
                , "https://one.invalid"
                , "--koios-url"
                , marked
                ]
                >>= saysGivenTwice "--koios-url"
        forM_ [create, inspect] $ \command ->
            forM_ (sharedTakes command) $ \flag -> do
                let base = lineWithout [flag] command
                it (sharedName command <> ", " <> flag <> ", apart") $
                    refused (base <> [flag, settingValue flag, flag, marked])
                        >>= saysGivenTwice flag
                it (sharedName command <> ", " <> flag <> ", with =") $
                    refused
                        (base <> [flag <> "=" <> marked, flag <> "=" <> settingValue flag])
                        >>= saysGivenTwice flag
    describe "an address given as the value of a flag" $
        forM_ (nub (binaryValued singularBinary)) $ \flag ->
            forM_ [create, inspect] $ \command ->
                it (sharedName command <> ", " <> flag) $
                    forM_ (marked : oddlyMarked) $ \address -> do
                        let base = lineWithout [flag] command
                        printed [] (base <> [flag, address]) >>= showsNoMark
                        printed [] (base <> [flag <> "=" <> address])
                            >>= showsNoMark
    describe "an address given by a variable" $
        forM_ environmentVariables $ \name ->
            it name $
                forM_ (marked : oddlyMarked) $ \address ->
                    forM_ [create, inspect] $ \command -> do
                        printed [(name, address)] (lineWithout [] command)
                            >>= showsNoMark
                        printed [(name, address)] (sharedWords command)
                            >>= showsNoMark
    describe "an address in the wallet configuration file" $ do
        forM_ (map (drop 2) walletSettings) $ \key ->
            it key $
                forM_ (marked : oddlyMarked) $ \address ->
                    forM_ [create, inspect] $ \command -> do
                        let others =
                                unlines
                                    [ k <> ": " <> show v
                                    | (flag, v) <- chain
                                    , let k = drop 2 flag
                                    , k /= key
                                    ]
                        withFile
                            "wallet.yaml"
                            (others <> key <> ": " <> show address <> "\n")
                            $ \file ->
                                printed
                                    []
                                    (sharedWords command <> ["--wallet-config", file])
                                    >>= showsNoMark
        forM_
            [ ("a list where a text is wanted", "koios-url:\n- " <> show marked)
            ,
                ( "a mapping where a number is wanted"
                , "network-magic:\n  a: " <> show marked
                )
            , ("a file that is no YAML", "koios-url: \"" <> marked <> "\n: [")
            , ("a file that is one address", marked)
            ]
            $ \(what, contents) ->
                it what $
                    withFile "wallet.yaml" (contents <> "\n") $ \file ->
                        printed
                            []
                            (sharedWords create <> ["--wallet-config", file])
                            >>= refusesWithoutMarks
    describe "an address in the program's own file" $
        forM_ (nub [key | Flag{flagConfig = Just key} <- declared]) $ \key ->
            it key
                $ withFile
                    "singular.json"
                    ("{" <> show key <> ": " <> show marked <> "}")
                $ \file ->
                    forM_ [create, inspect] $ \command ->
                        printed [] (lineWithout [] command <> ["--config", file])
                            >>= showsNoMark
    describe "two signers named on one line" $
        it "repeats neither" $ do
            (code, text) <-
                refused
                    ( lineWithout [] create
                        <> ["--signing-key", "a.skey"]
                        <> ["--signing-key-vault", marked]
                        <> ["--vault-identity", marked]
                    )
            code `shouldBe` ExitFailure 2
            refusesWithoutMarks text
    describe "an address as a stray word"
        $ forM_
            [ ("after a known command", ["registry", "create"])
            , ("after an unknown command", ["state", "fold"])
            , ("after bundle-check and its file", ["bundle-check", "a.bundle"])
            , ("as the only word", [])
            ]
        $ \(what, words') ->
            it what $
                forM_ (marked : oddlyMarked) $ \address -> do
                    printed [] (words' <> [address]) >>= refusesWithoutMarks
                    printed [] (words' <> pairs chain <> [address])
                        >>= refusesWithoutMarks
                    printed [] (words' <> ["--" <> address]) >>= refusesWithoutMarks
    describe "each setting once is read as before" $ do
        forM_ [create, inspect] $ \command ->
            it (sharedName command) $ do
                let line =
                        lineWithout [] command
                            <> ["--signing-key" | sharedName command == sharedName create]
                            <> ["a.skey" | sharedName command == sharedName create]
                sources <- loadInvocationSourcesFor singularBinary [] line
                case parseInvocationFrom sources line of
                    Right _ -> pure ()
                    Left err -> expectationFailure (show err)
