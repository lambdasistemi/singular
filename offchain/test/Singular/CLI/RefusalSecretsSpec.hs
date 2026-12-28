{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE RecordWildCards #-}

{- |
Module      : Singular.CLI.RefusalSecretsSpec
Description : No refusal made while the settings are read repeats a secret part of an address
License     : Apache-2.0

A provider address may carry a user, a password, a query or a fragment, and
any of them may be a secret. These rows put such an address, each part marked,
wherever an address can be given: on the command line, in the environment, in
the wallet configuration file and in the program's own file. Whatever is then
refused while the settings are read, the refusal repeats no mark. A refusal
made while a vault or a key file is opened is not covered: it can print the
path as given (#925).

A shared setting given twice on the line is refused with the setting's name
and the fact that it was given twice, and nothing else.

The settings are read from the lists in the code. Each one a command takes is
written in each place it can come from, with that setting given nowhere else,
and is then either read from the value written or refused by its own sentence.
A setting added later is covered without a row written for it.
-}
module Singular.CLI.RefusalSecretsSpec (spec) where

import Cardano.Ledger.BaseTypes (Network (..))
import Control.Exception (try)
import Control.Monad (forM, forM_, (>=>))
import Data.ByteString qualified as BS
import Data.ByteString.Short qualified as SBS
import Data.Char (chr, digitToInt, isDigit, isHexDigit, toUpper)
import Data.Either (fromLeft)
import Data.List (isInfixOf, isPrefixOf, nub, subsequences, (\\))
import Data.Maybe (fromJust, maybeToList)
import Data.Text qualified as T
import Data.Word (Word8)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (stderr)
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import Singular.CLI.Command
    ( ApplicationPolicy (..)
    , BundleCheckArgs (..)
    , Command (..)
    , ContinueArgs (..)
    , InvocationBinary (..)
    , StateCreateArgs (..)
    , WriteSettings (..)
    , binaryHint
    , loadInvocationSourcesFor
    , refusalHintFor
    , renderCLIErrorFor
    , retiredEnvironment
    , singularBinary
    , singularVersion
    )
import Singular.CLI.FlagGroup (Signer (..))
import Singular.CLI.Help (singularProgram)
import Singular.CLI.Inspect (ReaderArgs (..))
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , configFlag
    , leafAt
    , shapeFlags
    )
import Singular.CLI.Packaged
    ( Invocation (..)
    , composePackaged
    , neutralPackaged
    , readPackaged
    )
import Singular.CLI.Root (runSingular)
import Singular.CLI.Trace (TraceRequest, noTraceRequest)
import Singular.CLI.WalletMount (providerFlags, signerFlags)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.RunStreams (captured, said)
import Singular.Registry.TxBuilder.Internal (addrFromKeyHashBytes)
import Singular.Registry.Wallet (bech32Address)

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

-- | An address whose secret parts hold percent-escaped characters.
escapedMarked :: String
escapedMarked =
    "https://USER%40MARK:PASS%2FMARK@example.invalid:9/path"
        <> "?probe=QUERY%26MARK#FRAG%23MARK"

-- | Each of those parts as it is written and as it decodes.
escapedParts :: [(String, String)]
escapedParts =
    [ ("USER%40MARK", "USER@MARK")
    , ("PASS%2FMARK", "PASS/MARK")
    , ("QUERY%26MARK", "QUERY&MARK")
    , ("FRAG%23MARK", "FRAG#MARK")
    ]

-- | Every form of address the rows write.
addresses :: [String]
addresses = marked : escapedMarked : oddlyMarked

unescaped :: String -> String
unescaped = \case
    '%' : high : low : rest
        | isHexDigit high
        , isHexDigit low ->
            chr (16 * digitToInt high + digitToInt low) : unescaped rest
    c : rest -> c : unescaped rest
    [] -> []

{- | The marks a text holds: in it as written, or in what it decodes to; the
escaped forms of a part as well as the parts themselves.
-}
found :: String -> [String]
found text =
    [ mark
    | mark <-
        marks
            <> concatMap (\(written, decoded) -> [written, decoded]) escapedParts
    , mark `isInfixOf` text || mark `isInfixOf` unescaped text
    ]

showsNoMark :: String -> Expectation
showsNoMark text = found text `shouldBe` []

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

runHash :: String
runHash = replicate 64 'e'

continuing :: Shared
continuing =
    Shared
        "registry continue"
        ["registry", "continue", runHash]
        ( providerFlags
            <> ["--signing-key-vault", "--vault-identity", "--passphrase-fd"]
        )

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

{- | A command line read as the packaged program reads it: the command and
its tracing, or everything printed in refusing it.
-}
reading
    :: [(String, String)]
    -> [String]
    -> IO (Either String (Command, TraceRequest))
reading environment args = do
    (returned, _, errors) <- captured (try parsed)
    pure $ case returned of
        Left code -> Left (said errors <> "left with " <> show (code :: ExitCode))
        Right (Left refusal) -> Left (said errors <> "singular: " <> refusal)
        Right (Right result) -> Right result
  where
    parsed = case composePackaged neutralPackaged of
        Left why -> fail why
        Right binary -> do
            sources <- loadInvocationSourcesFor binary environment args
            pure $ case readPackaged neutralPackaged binary sources args of
                Right (Registered command, tracing) -> Right (command, tracing)
                Right (Applied _, _) -> Left "read as an application command"
                Left err ->
                    Left . unlines $
                        renderCLIErrorFor "singular" err
                            : refusalHintFor (binaryProgram binary) err
                                <> binaryHint binary args

-- | What reading a line prints in refusing it; nothing when it is read.
printed :: [(String, String)] -> [String] -> IO String
printed environment args =
    fromLeft "" <$> reading environment args

-- | Something was refused, and the refusal repeats no mark.
refusesWithoutMarks :: String -> Expectation
refusesWithoutMarks text = do
    text `shouldNotBe` ""
    showsNoMark text

{- | The status and the refusal of a run of the program, whether it returned
its status or left with it, as the wallet library does.
-}
refused :: [String] -> IO (ExitCode, String)
refused = refusedIn []

refusedIn :: [(String, String)] -> [String] -> IO (ExitCode, String)
refusedIn environment args = do
    (code, _, errors) <-
        captured
            (try (runSingular neutralPackaged (Just stderr) environment args))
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

-- | A file of settings, for one action.
withFile :: String -> String -> (FilePath -> IO a) -> IO a
withFile name contents act =
    withSystemTempDirectory "refusal-secrets" $ \dir -> do
        writeFile (dir </> name) contents
        act (dir </> name)

-- | A complete line of one command, its words apart from its settings.
data Complete = Complete
    { completePath :: [String]
    , completeArguments :: [String]
    , completeSettings :: [(String, String)]
    }

creating, inspecting, checking :: Complete
creating =
    Complete
        ["registry", "create"]
        []
        ( chain
            <> [ ("--application-policy", policy)
               , ("--blueprint", "plutus.json")
               , ("--signing-key", "a.skey")
               ]
        )
inspecting =
    Complete
        ["registry", "inspect"]
        []
        ( chain
            <> [ ("--key", "reader-key")
               , ("--state-token", policy <> "." <> replicate 64 'b')
               ]
        )
checking = Complete ["bundle-check"] ["a.bundle"] chain

continuingRun :: Complete
continuingRun =
    Complete
        ["registry", "continue"]
        [runHash]
        (chain <> [("--signing-key-vault", "a.age")])

completes :: [Complete]
completes = [creating, inspecting, checking, continuingRun]

completeName :: Complete -> String
completeName = unwords . completePath

lineOf :: Complete -> [(String, String)] -> [String]
lineOf command settings =
    completePath command <> completeArguments command <> pairs settings

-- | The settings the command declares that take a value.
takenBy :: Complete -> [Flag]
takenBy command =
    nub
        [ flag
        | leaf <- maybeToList (leafAt program (completePath command))
        , flag <- configFlag : shapeFlags (leafShape leaf)
        , flagName flag `elem` binaryValued singularBinary
        ]
  where
    program = singularProgram singularVersion

-- | Where a setting's value can be written.
data Place
    = OnTheLine
    | InVariable String
    | InTheProgramFile String
    | InTheWalletFile String
    deriving stock (Eq, Show)

placesOf :: Flag -> [Place]
placesOf Flag{flagName, flagEnvironment, flagConfig} =
    nub $
        [OnTheLine]
            <> [InVariable variable | Just variable <- [flagEnvironment]]
            <> [InTheProgramFile key | Just key <- [flagConfig]]
            <> [ place
               | flagName `elem` walletSettings
               , place <-
                    [ InVariable (walletVariable flagName)
                    , InTheWalletFile (drop 2 flagName)
                    ]
               ]
            <> [ InVariable "CWT_CONFIG_FILE"
               | flagName == "--wallet-config"
               ]

-- | What a setting is read only together with.
needed :: String -> [(String, String)]
needed = \case
    "--vault-identity" -> [("--signing-key-vault", "a.age")]
    "--passphrase-fd" -> [("--signing-key-vault", "a.age")]
    "--wallet-address" -> [("--bundle", "a.bundle")]
    "--bundle" -> [("--wallet-address", anAddress 0x5a)]
    _ -> []

-- | What a setting cannot stand beside.
displaced :: String -> [String]
displaced = \case
    "--key-hex" -> ["--key"]
    name
        | name
            `elem` [ "--signing-key-vault"
                   , "--vault-identity"
                   , "--passphrase-fd"
                   , "--wallet-address"
                   , "--bundle"
                   ] ->
            ["--signing-key"]
    _ -> []

{- | A complete command with one value written in one place, and that setting
in no other.
-}
placed
    :: Complete
    -> String
    -> Place
    -> String
    -> ([(String, String)] -> [String] -> IO a)
    -> IO a
placed command name place value act =
    case place of
        OnTheLine -> act [] (line <> [name, value])
        InVariable variable -> act [(variable, value)] line
        InTheProgramFile key ->
            withFile
                "singular.json"
                ("{" <> show key <> ": " <> show value <> "}")
                $ \file -> act [] (line <> ["--config", file])
        InTheWalletFile key ->
            withFile "wallet.yaml" (key <> ": " <> inYaml value <> "\n") $
                \file -> act [] (line <> ["--wallet-config", file])
  where
    inYaml written
        | all isDigit written = written
        | otherwise = show written
    line =
        lineOf
            command
            [ setting
            | setting@(other, _) <- nub (completeSettings command <> needed name)
            , other `notElem` (name : displaced name)
            ]

anAddress :: Word8 -> String
anAddress =
    bech32Address . addrFromKeyHashBytes Testnet . BS.replicate 28

-- | A value the setting accepts, not the one the complete line gives it.
otherValue :: String -> String
otherValue = \case
    "--koios-url" -> "http://other.example/api/v1"
    "--network-magic" -> "2"
    "--passphrase-fd" -> "4"
    "--vault-identity" -> "bob"
    "--application-policy" -> replicate 56 'c'
    "--state-token" -> replicate 56 'c' <> "." <> replicate 64 'd'
    "--key" -> "another-key"
    "--key-hex" -> "6b"
    "--seed" -> replicate 64 'd' <> "#1"
    "--process-time" -> "7"
    "--retract-time" -> "7"
    "--confirm-timeout" -> "7"
    "--wallet-address" -> anAddress 0x4b
    "--trace" -> "how"
    "--trace-to" -> "file:a.log"
    "--trace-format" -> "json"
    _ -> "another.file"

rowName :: Complete -> String -> Place -> String
rowName command name place =
    completeName command <> ", " <> name <> ", " <> case place of
        OnTheLine -> "on the line"
        InVariable variable -> "in " <> variable
        InTheProgramFile key -> "as " <> key <> " in the program's file"
        InTheWalletFile key -> "as " <> key <> " in the wallet file"

-- | The valued flags of the program that a command does not take.
notTakenBy :: Complete -> [String]
notTakenBy command =
    nub (binaryValued singularBinary) \\ map flagName (takenBy command)

{- | The first lines a setting's own refusal of the marked address begins
with; none where the setting takes it.
-}
refusalOf :: String -> Place -> Maybe [String]
refusalOf name place = case name of
    "--config" ->
        said' ("the config file " <> stripped <> " does not exist")
    "--wallet-config" ->
        said'
            ("the wallet configuration file does not exist: " <> stripped)
    "--application-policy" ->
        said'
            "--application-policy is not hex: give 56 hex characters (a 28-byte policy hash)"
    "--seed" -> said' ("--seed transaction id is not hex: " <> stripped)
    "--network-magic" -> Just $ case place of
        OnTheLine ->
            ["singular: Failed to read option:", "--network-magic "]
        InVariable variable ->
            ["singular: Failed to read env var:", variable <> " "]
        InTheWalletFile key ->
            [ "singular: Failed to parse configuration:"
            , "Network magic"
            , key <> ":"
            ]
        InTheProgramFile _ -> []
    "--passphrase-fd" ->
        Just ["singular: Failed to read option:", "--passphrase-fd "]
    "--wallet-address" ->
        said'
            ( "--wallet-address "
                <> stripped
                <> " is not a bech32 address: name the signer's own address"
            )
    "--confirm-timeout" ->
        said' "--confirm-timeout is not a whole number of seconds"
    "--trace" -> said' "--trace is off, what or how"
    "--trace-to" -> said' "--trace-to is stderr or file:PATH"
    "--trace-format" -> said' "--trace-format is text or json"
    "--registry" ->
        said'
            "--registry is not an address: it is not one bech32 word, in lower case or in upper case; --registry once named the state directory, which is --state-dir now"
    "--state-token" -> said' "--state-token the policy is not hex"
    "--key" ->
        said'
            ( "--key names "
                <> show (length marked)
                <> " bytes; a registry key is at most 32 bytes"
            )
    "--key-hex" -> said' "--key-hex is not base16 bytes"
    _ -> Nothing
  where
    said' sentence = Just ["singular: " <> sentence]
    stripped = "https://example.invalid:9/path"

leadingLines :: [String] -> String -> Expectation
leadingLines leading text =
    [ if expected `isPrefixOf` line then expected else line
    | (expected, line) <- zip leading (lines text)
    ]
        `shouldBe` leading

-- | Singular's sentences for a signer setting that cannot be used.
noIdentity, noDescriptor, twoSigners :: String
noIdentity =
    "--vault-identity is meaningless without --signing-key-vault: name the vault too"
noDescriptor =
    "--passphrase-fd is meaningless without --signing-key-vault: name the vault too"
twoSigners =
    "--signing-key-vault cannot be combined with --signing-key: a write takes exactly one signer"

{- | How a line with these flags is refused where its signer settings cannot
be used: both signers on the line, or a vault setting with no vault
anywhere. Where a variable names a key file, that setting stands against it,
and the sentence is the one for a variable against the line.
-}
signerSentence :: Bool -> Bool -> [String] -> Maybe String
signerSentence keyVariable vaultElsewhere named
    | all (`elem` named) ["--signing-key", "--signing-key-vault"] =
        Just twoSigners
    | "--signing-key-vault" `elem` named || vaultElsewhere = Nothing
    | keyVariable
    , any (`elem` named) ["--vault-identity", "--passphrase-fd"]
    , "--signing-key" `notElem` named =
        Just "--signing-key comes from the variable CWT_SIGNING_KEY and --"
    | "--passphrase-fd" `elem` named = Just noDescriptor
    | "--vault-identity" `elem` named = Just noIdentity
    | otherwise = Nothing

{- | The lines with a signer setting that cannot be used, and the sentence
Singular already has for each.
-}
signerRefusals :: [(String, [(String, String)], [String], String)]
signerRefusals =
    [ ("a lone identity, a key file named", withKey, identity, noIdentity)
    , ("a lone identity, no signer", withoutKey, identity, noIdentity)
    ,
        ( "a lone descriptor, a key file named"
        , withKey
        , descriptor
        , noDescriptor
        )
    , ("a lone descriptor, no signer", withoutKey, descriptor, noDescriptor)
    , ("a vault and a key file", withKey, vault, twoSigners)
    , ("both, with the identity", withKey, vault <> identity, twoSigners)
    ,
        ( "both, with the descriptor"
        , withKey
        , vault <> descriptor
        , twoSigners
        )
    ,
        ( "both, with the identity and the descriptor"
        , withKey
        , vault <> identity <> descriptor
        , twoSigners
        )
    ]
  where
    withKey = completeSettings creating
    withoutKey = filter ((/= "--signing-key") . fst) withKey
    vault = ["--signing-key-vault", marked]
    identity = ["--vault-identity", marked]
    descriptor = ["--passphrase-fd", "3"]

-- | What the line of 'inspecting' asks to read.
inspectedRequest :: String
inspectedRequest =
    "ReaderRequest {requestedNetwork = Network 42, readerRegistry = RegistryIdentity (StatePolicyId \"\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\\170\") \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\", readerKey = \"reader-key\"}"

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
        forM_ [create, inspect, continuing] $ \command ->
            forM_ (sharedTakes command) $ \flag -> do
                let base = lineWithout [flag] command
                it (sharedName command <> ", " <> flag <> ", apart") $
                    refused (base <> [flag, settingValue flag, flag, marked])
                        >>= saysGivenTwice flag
                it (sharedName command <> ", " <> flag <> ", with =") $
                    refused
                        (base <> [flag <> "=" <> marked, flag <> "=" <> settingValue flag])
                        >>= saysGivenTwice flag
    describe "a marked value reaches the setting it is written to" $
        forM_ completes $ \command ->
            forM_ (takenBy command) $ \Flag{flagName = name, ..} ->
                forM_ (placesOf Flag{flagName = name, ..}) $ \place ->
                    it (rowName command name place) $ do
                        let at value = placed command name place value reading
                        forM_ addresses $ at >=> showsNoMark . fromLeft ""
                        written <- at marked
                        case refusalOf name place of
                            Just leading ->
                                leadingLines leading (fromLeft "" written)
                            Nothing -> do
                                -- read, and read from the value given: another
                                -- value in the same place reads differently
                                other <- at (otherValue name)
                                case (written, other) of
                                    (Right given, Right control) ->
                                        (given == control) `shouldBe` False
                                    _ ->
                                        expectationFailure . fromLeft "read" $
                                            written >> other
    describe "a flag a command does not take is refused by name" $
        forM_ completes $ \command ->
            forM_ (notTakenBy command) $ \name ->
                it (completeName command <> ", " <> name) $
                    forM_ addresses $ \address -> do
                        text <-
                            printed
                                []
                                ( lineOf command (completeSettings command)
                                    <> [name, address]
                                )
                        showsNoMark text
                        take 1 (lines text)
                            `shouldSatisfy` any (("singular: " <> name <> " ") `isPrefixOf`)
    describe "a retired variable is refused by name" $
        forM_ retiredEnvironment $ \variable ->
            it variable $
                forM_ addresses $ \address -> do
                    (code, text) <-
                        refusedIn
                            [(variable, address)]
                            (lineOf creating (completeSettings creating))
                    code `shouldBe` ExitFailure 2
                    showsNoMark text
                    take 1 (lines text)
                        `shouldSatisfy` any (("singular: " <> variable <> " ") `isPrefixOf`)
    describe "the development passphrase variable is read and never said" $
        it "CWT_PASSPHRASE" $ do
            let at value =
                    placed
                        creating
                        "--vault-identity"
                        (InVariable "CWT_PASSPHRASE")
                        value
                        (\environment line -> reading environment (line <> vault))
                vault = ["--vault-identity", "alice"]
            forM_ addresses $ at >=> showsNoMark . show
            written <- at marked
            other <- at "another passphrase"
            case (written, other) of
                (Right given, Right control) -> (given == control) `shouldBe` False
                _ -> expectationFailure (fromLeft "read" (written >> other))
    describe
        "a wallet configuration file of another shape repeats nothing"
        $ forM_
            [
                ( "a list where a text is wanted"
                , "koios-url:\n- " <> show marked
                , "--koios-url"
                , "singular: Failed to parse configuration:"
                )
            ,
                ( "a mapping where a number is wanted"
                , "network-magic:\n  a: " <> show marked
                , "--network-magic"
                , "singular: Failed to parse configuration:"
                )
            ,
                ( "a file that is no YAML"
                , "koios-url: \"" <> marked <> "\n: ["
                , "--koios-url"
                , "Failed to parse yaml file"
                )
            ,
                ( "a file that is one address"
                , marked
                , "--koios-url"
                , "Failed to parse yaml file"
                )
            ]
        $ \(what, contents, flag, leading) ->
            it what $
                withFile "wallet.yaml" (contents <> "\n") $ \file -> do
                    text <-
                        printed
                            []
                            ( lineOf
                                creating
                                ( filter
                                    ((/= flag) . fst)
                                    (completeSettings creating)
                                )
                                <> ["--wallet-config", file]
                            )
                    leadingLines [leading] text
                    showsNoMark text
    describe "a program file that cannot be used repeats nothing" $
        forM_ completes $ \command -> do
            let unusable contents expected =
                    forM_ addresses $ \address ->
                        withFile "singular.json" (contents address) $ \file -> do
                            text <-
                                printed
                                    []
                                    ( lineOf command (completeSettings command)
                                        <> ["--config", file]
                                    )
                            showsNoMark text
                            take 1 (lines text)
                                `shouldSatisfy` any (expected `isInfixOf`)
                named = completeName command <> ", "
            it (named <> "a key that is no setting") $
                unusable
                    (\address -> "{" <> show address <> ": \"x\"}")
                    " has no setting "
            it (named <> "a value that is no text") $
                unusable
                    (\address -> "{\"blueprint\": [" <> show address <> "]}")
                    " \"blueprint\" must be text or a number"
            it (named <> "a text where an object is wanted") $
                unusable show " must hold one JSON object of settings"
            it (named <> "a file that is no JSON") $
                unusable id " is not JSON"
    describe
        "a signer setting that cannot be used is refused in Singular's words"
        $ forM_ signerRefusals
        $ \(what, settings, extra, sentence) ->
            it what $ do
                (code, text) <- refused (lineOf creating settings <> extra)
                (code, take 1 (lines text))
                    `shouldBe` (ExitFailure 2, ["singular: " <> sentence])
                showsNoMark text
    describe "no combination of shared settings repeats a value"
        $ forM_
            [ ("with no vault or key elsewhere", [], "network-time: times\n")
            ,
                ( "with a vault in the environment"
                , [("CWT_SIGNING_KEY_VAULT", marked)]
                , "network-time: times\n"
                )
            ,
                ( "with a key file in the environment"
                , [("CWT_SIGNING_KEY", marked)]
                , "network-time: times\n"
                )
            ,
                ( "with a vault in the wallet file"
                , []
                , "signing-key-vault: " <> show marked <> "\n"
                )
            ,
                ( "with a key file in the wallet file"
                , []
                , "signing-key: " <> show marked <> "\n"
                )
            ]
        $ \(what, environment, contents) ->
            it what $
                withFile "wallet.yaml" contents $ \file -> do
                    answers <-
                        forM (subsequences (sharedLine file)) $ \chosen -> do
                            text <-
                                printed
                                    environment
                                    ( completePath creating
                                        <> [ "--application-policy"
                                           , policy
                                           , "--blueprint"
                                           , "plutus.json"
                                           ]
                                        <> pairs chosen
                                    )
                            pure (map fst chosen, text)
                    -- the sweep is of refusals too
                    filter (not . null . snd) answers `shouldNotBe` []
                    [ named
                      | (named, text) <- answers
                      , "Unrecognised" `isInfixOf` text || not (null (found text))
                      ]
                        `shouldBe` []
                    -- a signer setting that cannot be used stays refused, in
                    -- Singular's sentence
                    let vaultElsewhere named =
                            any
                                ((== "CWT_SIGNING_KEY_VAULT") . fst)
                                environment
                                || "--wallet-config" `elem` named
                                    && "signing-key-vault" `isPrefixOf` contents
                        judged =
                            [ (named, take 1 (lines text), sentence)
                            | (named, text) <- answers
                            , -- with the chain settings whole: a half of them is
                            -- refused for that first
                            all (`elem` named) ["--koios-url", "--network-magic"]
                            , Just sentence <-
                                [ signerSentence
                                    (any ((== "CWT_SIGNING_KEY") . fst) environment)
                                    (vaultElsewhere named)
                                    named
                                ]
                            ]
                    judged `shouldNotBe` []
                    [ named
                      | (named, said', sentence) <- judged
                      , not (any (("singular: " <> sentence) `isPrefixOf`) said')
                      ]
                        `shouldBe` []
    describe "an address as a stray word"
        $ forM_
            [ ("after a known command", ["registry", "create"])
            , ("after an unknown command", ["state", "fold"])
            , ("after bundle-check and its file", ["bundle-check", "a.bundle"])
            , ("as the only word", [])
            , ("after continue and its hash", ["registry", "continue", runHash])
            ]
        $ \(what, words') ->
            it what $
                forM_ addresses $ \address -> do
                    printed [] (words' <> [address]) >>= refusesWithoutMarks
                    printed [] (words' <> pairs chain <> [address])
                        >>= refusesWithoutMarks
                    printed [] (words' <> ["--" <> address]) >>= refusesWithoutMarks
    describe "each setting once is read as written" $ do
        it "create, a key file and the optional provider settings" $
            readAs
                []
                ( createLine
                    <> pairs chain
                    <> [ "--koios-token-file"
                       , "a.token"
                       , "--network-time"
                       , "times"
                       , "--signing-key"
                       , "a.skey"
                       , "--confirm-timeout"
                       , "7"
                       , "--receipt"
                       , "a.receipt"
                       ]
                )
                ( creation
                    (provider (Just "a.token") (Just "times"))
                    (SignerKeyFile "a.skey")
                    (Just 7)
                    (Just "a.receipt")
                )
        it "create, a vault with its identity and descriptor, each with =" $
            readAs
                []
                ( createLine
                    <> map
                        (\(name, value) -> name <> "=" <> value)
                        ( chain
                            <> [ ("--signing-key-vault", "a.age")
                               , ("--vault-identity", "alice")
                               , ("--passphrase-fd", "3")
                               ]
                        )
                )
                ( creation
                    (provider Nothing Nothing)
                    (SignerVault "a.age" (Just 3) (Just "alice") Nothing)
                    Nothing
                    Nothing
                )
        it "create, the settings of an existing wallet configuration"
            $ withFile
                "wallet.yaml"
                ( "koios-url: http://koios.example/api/v1\nnetwork-magic: 42\n"
                    <> "network-time: times\nsigning-key-vault: a.age\n"
                    <> "vault-identity: alice\n"
                )
            $ \file ->
                readAs
                    []
                    (createLine <> ["--wallet-config", file])
                    ( creation
                        (provider Nothing (Just "times"))
                        (SignerVault "a.age" Nothing (Just "alice") Nothing)
                        Nothing
                        Nothing
                    )
        it "bundle-check, the provider settings" $
            readAs
                []
                ( ["bundle-check", "a.bundle"]
                    <> pairs chain
                    <> ["--koios-token-file", "a.token", "--network-time", "times"]
                )
                ( BundleCheck
                    ( BundleCheckArgs
                        "a.bundle"
                        (provider (Just "a.token") (Just "times"))
                        Nothing
                    )
                )
        it "inspect, the provider settings and the key" $ do
            answer <-
                reading
                    []
                    ( lineOf inspecting (completeSettings inspecting)
                        <> ["--koios-token-file", "a.token", "--network-time", "times"]
                    )
            case answer of
                Right (RegistryInspect ReaderArgs{..}, tracing) -> do
                    readerProvider `shouldBe` provider (Just "a.token") (Just "times")
                    (readerJson, readerQueryWork) `shouldBe` (False, False)
                    tracing `shouldBe` noTraceRequest
                    show readerRequest `shouldBe` inspectedRequest
                _ -> expectationFailure (fromLeft "another command" answer)
        it "continue, the vault of the run with its identity and descriptor" $
            readAs
                []
                ( ["registry", "continue", runHash]
                    <> pairs chain
                    <> [ "--signing-key-vault"
                       , "a.age"
                       , "--vault-identity"
                       , "alice"
                       , "--passphrase-fd"
                       , "3"
                       , "--confirm-timeout"
                       , "7"
                       , "--receipt"
                       , "a.receipt"
                       , "--state-dir"
                       , "a.state"
                       ]
                )
                ( RegistryContinue
                    ( ContinueArgs
                        (Just "a.state")
                        (T.pack runHash)
                        ( WriteSettings
                            (provider Nothing Nothing)
                            (SignerVault "a.age" (Just 3) (Just "alice") Nothing)
                            (Just 7)
                        )
                        (Just "a.receipt")
                    )
                )
    -- the word continue takes is refused here by whatever stops the run
    -- first, the missing vault; its own sentence repeats no word
    describe "an address given as the bundle hash of continue" $
        it "is not repeated" $
            forM_ addresses $ \address -> do
                -- the run's own refusal is a result, on the output
                (code, out, errors) <-
                    captured
                        ( try
                            ( runSingular
                                neutralPackaged
                                (Just stderr)
                                []
                                ( ["registry", "continue", address]
                                    <> pairs
                                        (chain <> [("--signing-key-vault", "a.age")])
                                )
                            )
                        )
                either id id code `shouldNotBe` ExitSuccess
                refusesWithoutMarks (said out <> said errors)
    describe "no combination of continue's settings repeats a value" $
        it "every subset of them, on the line" $
            withFile "wallet.yaml" "network-time: times\n" $ \file -> do
                answers <- forM (subsequences (sharedLine file)) $ \chosen -> do
                    text <-
                        printed
                            []
                            (["registry", "continue", runHash] <> pairs chosen)
                    pure (map fst chosen, text)
                filter (not . null . snd) answers `shouldNotBe` []
                [ named
                  | (named, text) <- answers
                  , "Unrecognised" `isInfixOf` text || not (null (found text))
                  ]
                    `shouldBe` []
    describe "the check for a mark rejects each part in each form" $ do
        forM_ (marks <> concatMap both escapedParts) $ \form ->
            it form $
                showsNoMark ("refused: " <> form <> " end")
                    `shouldThrow` anyException
        it "a mark written with an escaped letter" $
            showsNoMark "refused: %55SERMARK end" `shouldThrow` anyException
  where
    both (written, decoded) = [written, decoded]
    createLine =
        ["registry", "create", "--application-policy", policy]
            <> ["--blueprint", "plutus.json"]
    provider =
        ProviderSettings
            (fromJust (providerAddress "http://koios.example/api/v1"))
            42
    creation settings signer timeout receipt =
        StateCreate
            ( StateCreateArgs
                Nothing
                "plutus.json"
                (WriteSettings settings signer timeout)
                Nothing
                (Just (ApplicationPolicy (SBS.toShort (BS.replicate 28 0xaa))))
                receipt
            )
    readAs environment line expected = do
        answer <- reading environment line
        answer `shouldBe` Right (expected, noTraceRequest)
    sharedLine file =
        [ ("--wallet-config", file)
        , ("--koios-url", marked)
        , ("--koios-token-file", marked)
        , ("--network-time", marked)
        , ("--network-magic", "42")
        , ("--signing-key", marked)
        , ("--signing-key-vault", marked)
        , ("--vault-identity", marked)
        , ("--passphrase-fd", "3")
        ]
