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
refused while the settings are read, the refusal repeats no mark.

The same holds where a vault belongs: an address given there is taken for the
path of a file, and the refusal made while a registry command opens that file
repeats no mark, names the setting and says why. An ordinary path is shown,
one with an @\@@ in it included, and a right vault opens.

The lines of @singular wallet@ are the wallet library's own and are not
covered: they can print the path as given.

A shared setting given twice on the line is refused with the setting's name
and the fact that it was given twice, and nothing else.

The settings are read from the lists in the code. Each one a command takes is
written in each place it can come from, with that setting given nowhere else,
and is then either read from the value written or refused by its own sentence.
A setting added later is covered without a row written for it.
-}
module Singular.CLI.RefusalSecretsSpec (spec) where

import Cardano.Ledger.BaseTypes (Network (..))
import Cardano.Wallet.Tools.Vault.File (createVaultFile)
import Cardano.Wallet.Tools.Vault.Passphrase (mkPassphrase)
import Cardano.Wallet.Tools.Vault.Payload (generatePaymentSigningKey)
import Cardano.Wallet.Tools.Vault.Scrypt
    ( sealVault
    , vaultWorkFactorCap
    )
import Control.Exception (try)
import Control.Monad (forM, forM_, (>=>))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Short qualified as SBS
import Data.Char (chr, digitToInt, isDigit, isHexDigit, toUpper)
import Data.Either (fromLeft)
import Data.List
    ( isInfixOf
    , isPrefixOf
    , nub
    , sort
    , subsequences
    , (\\)
    )
import Data.Maybe (fromJust, mapMaybe, maybeToList)
import Data.Text qualified as T
import Data.Word (Word8)
import System.Directory
    ( createDirectoryIfMissing
    , doesFileExist
    , withCurrentDirectory
    )
import System.Exit (ExitCode (..))
import System.FilePath (takeDirectory, (</>))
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
import Singular.CLI.Failure (CommandFailure (..))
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
import Singular.CLI.Session (signerWallet, vaultRefusal)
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
its tracing, or everything printed in refusing it. Read or refused, neither
stream holds a mark.
-}
reading
    :: [(String, String)]
    -> [String]
    -> IO (Either String (Command, TraceRequest))
reading environment args = do
    (returned, out, errors) <- captured (try parsed)
    showsNoMark (said errors <> said out)
    pure $ case returned of
        Left code ->
            Left
                (said errors <> "left with " <> show (code :: ExitCode) <> said out)
        Right (Left refusal) ->
            Left (said errors <> "singular: " <> refusal <> said out)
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
    (code, out, errors) <-
        captured
            (try (runSingular neutralPackaged (Just stderr) environment args))
    pure (either id id code, said errors <> said out)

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
spec = settingsSpec >> openingSpec

settingsSpec :: Spec
settingsSpec = describe "a refusal made while the settings are read" $ do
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
    -- past an opened vault, so that what refuses is the check of the hash
    describe "an address given as the bundle hash of continue" $
        it "is not repeated" $ do
            sealed <- sealedVault
            inScratch $ do
                BS.writeFile "right.age" sealed
                forM_ addresses $ \address -> do
                    (code, text) <-
                        refusedIn
                            [("CWT_PASSPHRASE", rightPassphrase)]
                            ( ["registry", "continue", address]
                                <> pairs
                                    (chain <> [("--signing-key-vault", "right.age")])
                            )
                    code `shouldNotBe` ExitSuccess
                    refusesWithoutMarks text
                    text `shouldSatisfy` (notAHash `isInfixOf`)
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

-- | What @continue@ says of a word that is no bundle hash.
notAHash :: String
notAHash = "give the whole bundle hash"

-- * Opening a vault

-- | A setting that names a file holding a signing key.
data Named = Named
    { namedFlag :: String
    , namedVariable :: String
    , namedKey :: String
    }

vaultSetting :: Named
vaultSetting =
    Named
        "--signing-key-vault"
        "CWT_SIGNING_KEY_VAULT"
        "signing-key-vault"

-- | The three ways to give such a setting.
data Way = ByFlag | ByVariable | ByWalletFile
    deriving stock (Bounded, Enum, Show)

ways :: [Way]
ways = [minBound .. maxBound]

wayName :: Named -> Way -> String
wayName Named{..} = \case
    ByFlag -> "as " <> namedFlag
    ByVariable -> "in " <> namedVariable
    ByWalletFile -> "as " <> namedKey <> " in the wallet file"

-- | A file that cannot be opened, and why the refusal says so.
data Unopenable = Unopenable
    { unopenableName :: String
    , unopenableMake :: BS.ByteString -> FilePath -> IO ()
    -- ^ Given a sealed vault, make the file at this path
    , unopenableVariables :: [(String, String)]
    , unopenableArguments :: [String]
    , unopenableWhy :: String
    }

rightPassphrase :: String
rightPassphrase = "the right passphrase"

-- | The bytes of a vault sealed under 'rightPassphrase', holding one new key.
sealedVault :: IO BS.ByteString
sealedVault = do
    key <- generatePaymentSigningKey
    passphrase <-
        either (fail . show) pure (mkPassphrase "the right passphrase")
    sealed <-
        sealVault vaultWorkFactorCap passphrase key
            >>= either (fail . show) pure
    withSystemTempDirectory "sealed-vault" $ \dir -> do
        createVaultFile (dir </> "v.age") sealed
            >>= either (fail . show) pure
        BS.readFile (dir </> "v.age")

-- | A file at a path, its folders made first.
making :: BS.ByteString -> FilePath -> IO ()
making contents path = do
    createDirectoryIfMissing True (takeDirectory path)
    BS.writeFile path contents

unopenableVaults :: [Unopenable]
unopenableVaults =
    [ Unopenable
        "a vault that is not there"
        (\_ _ -> pure ())
        []
        []
        "cannot read the vault file"
    , Unopenable
        "a file that is no vault"
        (\_ -> making "junk\n")
        [("CWT_PASSPHRASE", rightPassphrase)]
        []
        "wrong passphrase, corrupt file, or not a vault"
    , Unopenable
        "a wrong passphrase"
        making
        [("CWT_PASSPHRASE", "another passphrase")]
        []
        "wrong passphrase, corrupt file, or not a vault"
    , Unopenable
        "a passphrase descriptor that cannot be read"
        making
        []
        ["--passphrase-fd", "97"]
        "cannot read the passphrase from descriptor 97"
    , Unopenable
        "an identity the vault does not hold"
        making
        [("CWT_PASSPHRASE", rightPassphrase)]
        ["--vault-identity", "bob"]
        "vault identity `bob` was chosen"
    ]

{- | An empty folder as the working directory, so that a relative path, an
address among them, can name a file made for the row.
-}
inScratch :: IO a -> IO a
inScratch act =
    withSystemTempDirectory "registry-opening" $ \dir ->
        withCurrentDirectory dir act

-- | What a run of a command left: its status, all it wrote, and its receipt.
data Attempt = Attempt
    { attemptCode :: ExitCode
    , attemptPrinted :: String
    -- ^ Standard error and output
    , attemptKept :: String
    -- ^ The receipt file and the trace file
    , attemptReceipt :: Maybe Aeson.Object
    , attemptTrace :: [Aeson.Object]
    -- ^ The events of the trace file
    }

-- | The trace file holds the client's refusal and the end of this command.
tracedRefusal :: String -> Attempt -> Expectation
tracedRefusal command Attempt{attemptTrace} = do
    attemptTrace
        `shouldSatisfy` any (holds [("event", "refused"), ("kind", "client")])
    attemptTrace
        `shouldSatisfy` any
            ( holds
                [ ("event", "command-ended")
                , ("command", T.pack command)
                , ("outcome", "client-refusal")
                ]
            )
  where
    holds fields event =
        all
            (\(key, value) -> KeyMap.lookup key event == Just (Aeson.String value))
            fields

-- | A command that opens the vault a setting names.
data Opening = Opening
    { openingName :: String
    , openingWords :: [String]
    }

openingCreate, openingContinue :: Opening
openingCreate =
    Opening
        "registry create"
        [ "registry"
        , "create"
        , "--application-policy"
        , policy
        , "--blueprint"
        , "plutus.json"
        ]
openingContinue = Opening "registry continue" ["registry", "continue", runHash]

-- | One command, naming this file in this way, in the working directory.
attempt
    :: Opening
    -> Named
    -> Way
    -> [(String, String)]
    -> [String]
    -> FilePath
    -> IO Attempt
attempt Opening{openingWords} Named{..} way variables arguments path = do
    (environment, given) <- case way of
        ByFlag -> pure ([], [namedFlag, path])
        ByVariable -> pure ([(namedVariable, path)], [])
        ByWalletFile -> do
            writeFile "wallet.yaml" (namedKey <> ": " <> show path <> "\n")
            pure ([], ["--wallet-config", "wallet.yaml"])
    (code, printed') <-
        refusedIn
            (environment <> variables)
            ( openingWords
                <> pairs chain
                <> given
                <> arguments
                <> ["--receipt", "receipt.json"]
                <> ["--trace", "how", "--trace-to", "file:trace.log"]
            )
    receipt <- kept "receipt.json"
    trace <- kept "trace.log"
    pure
        Attempt
            { attemptCode = code
            , attemptPrinted = printed'
            , attemptKept = receipt <> trace
            , attemptReceipt = Aeson.decodeStrict (BC.pack receipt)
            , attemptTrace =
                mapMaybe (Aeson.decodeStrict . BC.pack) (lines trace)
            }
  where
    kept name = do
        there <- doesFileExist name
        if there then BC.unpack <$> BS.readFile name else pure ""

-- | The receipt's reason, when it has one.
reasonOf :: Attempt -> String
reasonOf Attempt{attemptReceipt} =
    case attemptReceipt >>= KeyMap.lookup "reason" of
        Just (Aeson.String why) -> T.unpack why
        _ -> ""

{- | Refused by the client, the reason beginning with the setting and saying
why.
-}
refusedOpening
    :: Opening -> Named -> Unopenable -> Attempt -> Expectation
refusedOpening Opening{openingName} Named{namedFlag} Unopenable{unopenableWhy} result = do
    attemptCode result `shouldBe` ExitFailure 10
    (attemptReceipt result >>= KeyMap.lookup "command")
        `shouldBe` Just (Aeson.String (T.pack openingName))
    fmap (sort . map show . KeyMap.keys) (attemptReceipt result)
        `shouldBe` Just (map show ["command", "outcome", "reason" :: String])
    (attemptReceipt result >>= KeyMap.lookup "outcome")
        `shouldBe` Just (Aeson.String "client-refusal")
    reasonOf result `shouldSatisfy` ((namedFlag <> " ") `isPrefixOf`)
    reasonOf result `shouldSatisfy` (unopenableWhy `isInfixOf`)

openingRows :: Opening -> Named -> [Unopenable] -> Spec
openingRows opening named@Named{namedFlag} unopenables =
    forM_ unopenables $ \unopenable@Unopenable{..} ->
        forM_ ways $ \way -> do
            let name =
                    openingName opening
                        <> ", "
                        <> unopenableName
                        <> ", "
                        <> wayName named way
                at sealed path = do
                    unopenableMake sealed path
                    attempt
                        opening
                        named
                        way
                        unopenableVariables
                        unopenableArguments
                        path
            it (name <> ": repeats no secret of an address") $ do
                sealed <- sealedVault
                forM_ addresses $ \address -> inScratch $ do
                    result <- at sealed address
                    tracedRefusal (openingName opening) result
                    showsNoMark
                        (attemptPrinted result <> attemptKept result)
                    refusedOpening opening named unopenable result
            it (name <> ": names the setting, the path and why") $ do
                sealed <- sealedVault
                inScratch $ do
                    result <- at sealed "keys/mine.file"
                    tracedRefusal (openingName opening) result
                    refusedOpening opening named unopenable result
                    reasonOf result
                        `shouldSatisfy` ((namedFlag <> " keys/mine.file: ") `isPrefixOf`)

{- | What is shown of a value given as a vault's file: a path as it is, an
address without its secret parts or not at all. An @\@@ alone, with no @:@
before it, does not make a value an address.
-}
shownVaults :: [(String, String, String)]
shownVaults =
    [ asGiven
        "a path with an @ in a folder's name"
        "/home/name@domain.invalid/vault.age"
    , asGiven
        "a relative path with an @"
        "keys/name@domain.invalid/vault.age"
    , asGiven
        "a user without a password, a limit: shown as a path"
        "name@host.invalid"
    , hidden
        "a password with a slash"
        "USERMARK:PASS/MARK@example.invalid"
    , hidden
        "an address joined to a folder"
        "keys/https://USERMARK:PASSMARK@example.invalid/path"
    , hidden
        "http: inside a value"
        "/home/name/http:USERMARK@example.invalid"
    , hidden
        "any scheme inside a value"
        "keys/ftp://USERMARK@example.invalid"
    , hidden
        "the scheme in capitals"
        "HTTPS:USERMARK@example.invalid"
    , hidden
        "a path with a colon before an @, a limit: not shown"
        "keys/a:b/name@domain.invalid"
    , hidden
        "the same, of a folder named after a year"
        "/home/archive:2026/name@domain.invalid/vault.age"
    ,
        ( "an address, without its secret parts"
        , marked
        , "https://example.invalid:9/path"
        )
    ]
  where
    asGiven name value = (name, value, value)
    hidden name value = (name, value, "(an address, not shown)")

shownRows :: Spec
shownRows =
    forM_ shownVaults $ \(name, value, shown) ->
        it name $
            inScratch $ do
                result <-
                    attempt openingContinue vaultSetting ByFlag [] [] value
                tracedRefusal (openingName openingContinue) result
                showsNoMark (attemptPrinted result <> attemptKept result)
                reasonOf result
                    `shouldBe` ( "--signing-key-vault "
                                    <> shown
                                    <> ": cannot read the vault file"
                               )

{- | The wallet library's reason ends with the path it was given. That ending
is taken off; a reason that holds the path anywhere else is not repeated.
-}
reasonRows :: Spec
reasonRows =
    forM_
        [
            ( "the ending is taken off"
            , "keys/mine.age"
            , "cannot read the vault file: keys/mine.age"
            , "keys/mine.age: cannot read the vault file"
            )
        ,
            ( "a path in the middle of a reason"
            , "keys/mine.age"
            , "cannot read keys/mine.age as a vault"
            , "keys/mine.age: cannot be opened"
            )
        ,
            ( "a path in the middle and at the end"
            , "keys/mine.age"
            , "keys/mine.age is locked: keys/mine.age"
            , "keys/mine.age: cannot be opened"
            )
        ,
            ( "an address in the middle of a reason"
            , marked
            , "cannot read " <> marked <> " as a vault"
            , "https://example.invalid:9/path: cannot be opened"
            )
        ,
            ( "a reason without the path"
            , "keys/mine.age"
            , "wrong passphrase"
            , "keys/mine.age: wrong passphrase"
            )
        ]
        $ \(name, path, why, shown) ->
            it name $
                vaultRefusal path why
                    `shouldBe` ("--signing-key-vault " <> shown)

{- | A command that did not open its vault refuses to sign from it, naming it
as any refusal does.
-}
unopenedRows :: Spec
unopenedRows =
    forM_
        [ ("an address", marked, "https://example.invalid:9/path")
        , ("a path", "keys/mine.age", "keys/mine.age")
        ]
        $ \(name, value, shown) ->
            it name $ do
                outcome <-
                    try $
                        signerWallet
                            "unused"
                            42
                            (SignerVault value Nothing Nothing Nothing)
                case outcome of
                    Left (CommandFailure _ why _) ->
                        why
                            `shouldBe` ( "this command does not sign from the vault "
                                            <> shown
                                            <> ": name a key file, or an address with a \
                                               \bundle file"
                                       )
                    Right _ -> expectationFailure "it signed from the vault"

-- | A right vault is opened: what follows is not its refusal.
opensRows :: Spec
opensRows =
    forM_ ways $ \way ->
        it ("a right vault for continue, " <> wayName vaultSetting way) $ do
            sealed <- sealedVault
            inScratch $ do
                making sealed "keys/right.age"
                result <-
                    attempt
                        openingContinue{openingWords = ["registry", "continue", "short"]}
                        vaultSetting
                        way
                        [("CWT_PASSPHRASE", rightPassphrase)]
                        []
                        "keys/right.age"
                tracedRefusal (openingName openingContinue) result
                attemptCode result `shouldBe` ExitFailure 10
                reasonOf result `shouldSatisfy` (notAHash `isInfixOf`)

openingSpec :: Spec
openingSpec = describe "a vault that cannot be opened" $ do
    openingRows openingCreate vaultSetting unopenableVaults
    openingRows openingContinue vaultSetting unopenableVaults
    describe "what is shown of the value given" shownRows
    describe "a reason of the wallet library" reasonRows
    describe "a vault the command did not open" unopenedRows
    describe "and one that can be opens" opensRows
