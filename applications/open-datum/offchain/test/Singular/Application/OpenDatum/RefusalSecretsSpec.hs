{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE RecordWildCards #-}

{- |
Module      : Singular.Application.OpenDatum.RefusalSecretsSpec
Description : No refusal of continue's settings repeats a secret part of an address
License     : Apache-2.0

A provider address may carry a user, a password, a query or a fragment, and
any of them may be a secret. These rows put such an address, each part marked,
where it can be given to @open-datum continue@, and run the program as far as
it gets with no chain. Whatever refuses it, the refusal repeats no mark.

The same holds where a vault or a payment key file belongs: an address given
there is taken for the path of a file, and the refusal made while that file
is opened repeats no mark, names the setting and says why. An ordinary path
is shown, and a right vault or key file opens.
-}
module Singular.Application.OpenDatum.RefusalSecretsSpec (spec) where

import Cardano.Wallet.Tools.Vault.File (createVaultFile)
import Cardano.Wallet.Tools.Vault.Passphrase (mkPassphrase)
import Cardano.Wallet.Tools.Vault.Payload (generatePaymentSigningKey)
import Cardano.Wallet.Tools.Vault.Scrypt
    ( sealVault
    , vaultWorkFactorCap
    )
import Control.Exception (try)
import Control.Monad (forM_, (>=>))
import Control.Tracer (Tracer)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BL
import Data.Char (chr, digitToInt, isDigit, isHexDigit, toUpper)
import Data.List (isInfixOf, isPrefixOf, nub, sort)
import Data.Maybe (mapMaybe)
import Data.Text qualified as T
import Singular.Application.OpenDatum.Command
    ( loadOpenDatumSources
    , openDatumVersion
    , parseOpenDatumInvocationFrom
    )
import Singular.Application.OpenDatum.CommandRunSpec
    ( captured
    , syntheticBlueprint
    )
import Singular.Application.OpenDatum.Help (openDatumProgram)
import Singular.Application.OpenDatum.Root (runPackagedOpenDatumVia)
import Singular.Application.OpenDatum.Value (openDatumApplication)
import Singular.CLI.Options
    ( Flag (..)
    , Leaf (..)
    , configFlag
    , leafAt
    , shapeFlags
    )
import Singular.CLI.Session (Env (..))
import Singular.CLI.Trace (Trace)
import Singular.CLI.WalletMount (providerFlags, signerFlags)
import Singular.Registry.Blueprint (loadBlueprint)
import Singular.Registry.TxBuilder.Internal (scriptHashBytes)
import Singular.State.Script
    ( ScriptSource (..)
    , StateScript (..)
    , stateScriptFromBlueprint
    , stateScriptHash
    )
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

marks :: [String]
marks = ["USERMARK", "PASSMARK", "QUERYMARK", "FRAGMARK"]

marked :: String
marked =
    "https://USERMARK:PASSMARK@example.invalid:9/path?probe=QUERYMARK#FRAGMARK"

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

addresses :: [String]
addresses =
    [ marked
    , escapedMarked
    , "https://USER%4DARK:12=PASSMARK@example.invalid/path"
    , "http://USERMARK:12/PASSMARK@example.invalid"
    , "USERMARK:PASSMARK@example.invalid"
    ]

unescaped :: String -> String
unescaped = \case
    '%' : high : low : rest
        | isHexDigit high
        , isHexDigit low ->
            chr (16 * digitToInt high + digitToInt low) : unescaped rest
    c : rest -> c : unescaped rest
    [] -> []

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

{- | A chain that fails the row on any use: nothing here gets that far. What a
run traces goes where the line asks, by the program's own composition.
-}
noChain :: Tracer IO Trace -> Env
noChain tracer =
    Env
        { envTracer = tracer
        , envSigningNotice = \_ -> pure ()
        , envProgram = "open-datum"
        , envSource = "fixture"
        , envReaderReads = \_ _ -> fail "read the chain"
        , envReads = \_ _ -> fail "read the chain"
        , envWrites = \_ _ -> fail "opened a writer"
        }

-- | The status and everything printed by a run of the packaged program.
run :: [(String, String)] -> [String] -> IO (ExitCode, String)
run environment line = do
    (code, out, err) <-
        captured
            ( try
                ( runPackagedOpenDatumVia
                    noChain
                    openDatumApplication
                    (pure (Just stderr))
                    line
                    environment
                )
            )
    pure (either id id code, BC.unpack err <> BC.unpack out)

runHash :: String
runHash = replicate 64 'e'

chain :: [(String, String)]
chain =
    [ ("--koios-url", "http://koios.example/api/v1")
    , ("--network-magic", "42")
    ]

vault :: (String, String)
vault = ("--signing-key-vault", "a.age")

pairs :: [(String, String)] -> [String]
pairs = concatMap (\(name, given) -> [name, given])

-- | The complete line with these settings left out.
lineWithout :: [String] -> [String]
lineWithout given =
    ["continue", runHash]
        <> pairs (filter ((`notElem` given) . fst) (chain <> [vault]))

-- | The settings @continue@ declares, read from the program.
declared :: [Flag]
declared =
    nub
        [ flag
        | Just leaf <-
            [leafAt (openDatumProgram openDatumVersion) ["continue"]]
        , flag <- configFlag : shapeFlags (leafShape leaf)
        ]

-- | The provider and signer settings among them.
shared :: [Flag]
shared =
    filter ((`elem` (providerFlags <> signerFlags)) . flagName) declared

settingValue :: String -> String
settingValue = \case
    "--koios-url" -> "http://koios.example/api/v1"
    "--network-magic" -> "42"
    "--passphrase-fd" -> "3"
    "--vault-identity" -> "alice"
    _ -> "a.file"

data Place
    = OnTheLine
    | InVariable String
    | InTheProgramFile String
    | InTheWalletFile String
    deriving stock (Eq, Show)

placesOf :: Flag -> [Place]
placesOf Flag{..} =
    nub $
        [OnTheLine]
            <> [InVariable variable | Just variable <- [flagEnvironment]]
            <> [InTheProgramFile key | Just key <- [flagConfig]]
            <> [ place
               | flagName `elem` (providerFlags <> signerFlags)
               , flagName `notElem` ["--wallet-config", "--passphrase-fd"]
               , place <-
                    [ InVariable (walletVariable flagName)
                    , InTheWalletFile (drop 2 flagName)
                    ]
               ]
  where
    walletVariable =
        ("CWT_" <>)
            . map (\c -> if c == '-' then '_' else toUpper c)
            . drop 2

withFile :: String -> String -> (FilePath -> IO a) -> IO a
withFile name contents act =
    withSystemTempDirectory "open-datum-refusals" $ \dir -> do
        writeFile (dir </> name) contents
        act (dir </> name)

placed
    :: String
    -> Place
    -> String
    -> IO (ExitCode, String)
placed name place value = case place of
    OnTheLine -> run [] (line <> [name, value])
    InVariable variable -> run [(variable, value)] line
    InTheProgramFile key ->
        withFile
            "singular.json"
            ("{" <> show key <> ": " <> show value <> "}")
            $ \file -> run [] (line <> ["--config", file])
    InTheWalletFile key ->
        withFile "wallet.yaml" (key <> ": " <> show value <> "\n") $
            \file -> run [] (line <> ["--wallet-config", file])
  where
    line = lineWithout [name]

-- | Refused, saying something, and nothing of an address's secret parts.
refusedQuietly :: (ExitCode, String) -> Expectation
refusedQuietly (code, text) = do
    code `shouldNotBe` ExitSuccess
    text `shouldNotBe` ""
    showsNoMark text

spec :: Spec
spec = settingsSpec >> openingSpec

settingsSpec :: Spec
settingsSpec = describe "a refusal of continue's settings" $ do
    -- the control for every row below: a line with nothing wrong in its
    -- settings gets past them, to the vault that is not there
    it "a complete line reaches the vault" $ do
        (code, text) <- run [] (lineWithout [])
        code `shouldNotBe` ExitSuccess
        text `shouldSatisfy` ("a.age" `isInfixOf`)
    describe "a shared setting given twice is named, and nothing repeated" $
        forM_ (map flagName shared) $ \flag -> do
            let twice given = do
                    (code, text) <- run [] (lineWithout [flag] <> given)
                    code `shouldBe` ExitFailure 2
                    take 1 (lines text)
                        `shouldSatisfy` any
                            ((flag <> " is given twice: give it once") `isInfixOf`)
                    showsNoMark text
            it (flag <> ", apart") $
                twice [flag, settingValue flag, flag, marked]
            it (flag <> ", with =") $
                twice [flag <> "=" <> marked, flag <> "=" <> settingValue flag]
    describe "a marked value in every place a setting can be written" $
        -- a receipt path is left out: a refused run writes its receipt there
        forM_ (filter ((/= "--receipt") . flagName) declared) $ \flag ->
            forM_ (placesOf flag) $ \place ->
                it (flagName flag <> ", " <> show place) $ do
                    forM_ addresses $
                        placed (flagName flag) place >=> refusedQuietly
                    -- the value written there is the one read: a run that
                    -- dropped the setting would reach the same missing vault
                    marks' <- readAt (flagName flag) place marked
                    other <- readAt (flagName flag) place (otherValue (flagName flag))
                    marks' `shouldNotBe` other
    describe "a flag continue does not take is refused by name"
        $ forM_
            [ "--signing-key"
            , "--wallet-address"
            , "--bundle"
            , "--blueprint"
            , "--state-token"
            , "--registry"
            , "--key"
            , "--holding"
            , "--pending"
            ]
        $ \flag ->
            it flag $
                forM_ addresses $ \address -> do
                    (code, text) <- run [] (lineWithout [] <> [flag, address])
                    code `shouldBe` ExitFailure 2
                    take 1 (lines text) `shouldSatisfy` any (flag `isInfixOf`)
                    showsNoMark text
    describe "an address as a word" $ do
        it "after the bundle hash" $
            forM_ addresses $ \address ->
                run [] (lineWithout [] <> [address]) >>= refusedQuietly
        it "after the bundle hash, written as a flag" $
            forM_ addresses $ \address ->
                run [] (lineWithout [] <> ["--" <> address]) >>= refusedQuietly
        -- past an opened vault, so that what refuses is the check of the hash
        it "in place of the bundle hash" $
            inScratch $ do
                sealed <- sealedVault
                BS.writeFile "right.age" sealed
                forM_ addresses $ \address -> do
                    (code, text) <-
                        run
                            [("CWT_PASSPHRASE", rightPassphrase)]
                            ( ["continue", address]
                                <> pairs
                                    (chain <> [("--signing-key-vault", "right.age")])
                            )
                    refusedQuietly (code, text)
                    text `shouldSatisfy` (notAHash `isInfixOf`)
    describe "a program file that cannot be used repeats nothing" $ do
        let unusable contents expected =
                forM_ addresses $ \address ->
                    withFile "singular.json" (contents address) $ \file -> do
                        (code, text) <-
                            run [] (lineWithout [] <> ["--config", file])
                        refusedQuietly (code, text)
                        text `shouldSatisfy` (expected `isInfixOf`)
        it "a key that is no setting" $
            unusable
                (\address -> "{" <> show address <> ": \"x\"}")
                " has no setting "
        it "a value that is no text" $
            unusable
                (\address -> "{\"blueprint\": [" <> show address <> "]}")
                " \"blueprint\" must be text or a number"
        it "a text where an object is wanted" $
            unusable show " must hold one JSON object of settings"
        it "a file that is no JSON" $
            unusable id " is not JSON"

{- | The line read as the program reads it, with a value written in one place:
what it was read as, or what refused it.
-}
readAt :: String -> Place -> String -> IO String
readAt name place value = case place of
    OnTheLine -> reading [] (line <> [name, value])
    InVariable variable -> reading [(variable, value)] line
    InTheProgramFile key ->
        withFile
            "singular.json"
            ("{" <> show key <> ": " <> show value <> "}")
            $ \file -> reading [] (line <> ["--config", file])
    InTheWalletFile key ->
        withFile "wallet.yaml" (key <> ": " <> inYaml <> "\n") $
            \file -> reading [] (line <> ["--wallet-config", file])
  where
    line = lineWithout [name]
    inYaml = if all isDigit value then value else show value
    reading environment args = do
        (read', _, errors) <-
            captured . try $ do
                sources <- loadOpenDatumSources environment args
                pure (show <$> parseOpenDatumInvocationFrom sources args)
        pure $ case read' of
            Left code -> BC.unpack errors <> show (code :: ExitCode)
            Right answer -> either show id answer

-- | A value the setting accepts, not the one the marked rows write.
otherValue :: String -> String
otherValue = \case
    "--koios-url" -> "http://other.example/api/v1"
    "--network-magic" -> "2"
    "--passphrase-fd" -> "4"
    "--confirm-timeout" -> "7"
    "--trace" -> "how"
    "--trace-to" -> "file:a.log"
    "--trace-format" -> "json"
    _ -> "another.file"

-- | What @continue@ says of a word that is no bundle hash.
notAHash :: String
notAHash = "give the whole bundle hash"

-- * Opening a vault or a key file

-- | A setting that names a file holding a signing key.
data Named = Named
    { namedFlag :: String
    , namedVariable :: String
    , namedKey :: String
    }

vaultSetting, keySetting :: Named
vaultSetting =
    Named
        "--signing-key-vault"
        "CWT_SIGNING_KEY_VAULT"
        "signing-key-vault"
keySetting = Named "--signing-key" "CWT_SIGNING_KEY" "signing-key"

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

-- | A command that opens the file a setting names.
data Opening = Opening
    { openingName :: String
    , openingWords :: IO [String]
    -- ^ Read in the working directory 'inScratch' made
    }

creating, continuing, folding :: Opening
creating =
    Opening "create" $
        pure ["create", "--blueprint", "plutus.json", "--state-dir", "state"]
continuing = Opening "continue" $ pure ["continue", runHash]
-- a registry command that reads the key to find its folder; its registry is
-- one this blueprint serves, or it is refused before the key is read
folding = Opening "fold" $ do
    blueprint <- loadBlueprint "plutus.json" >>= either fail pure
    state <- either fail pure (stateScriptFromBlueprint blueprint)
    let policy =
            B16.encode . scriptHashBytes . stateScriptHash $
                StateScript state Attached
    pure
        [ "fold"
        , "--blueprint"
        , "plutus.json"
        , "--state-dir"
        , "state"
        , "--state-token"
        , BC.unpack policy <> "." <> replicate 64 'b'
        ]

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

unopenableKeys :: [Unopenable]
unopenableKeys =
    [ Unopenable
        "a key file that is not there"
        (\_ _ -> pure ())
        []
        []
        "it does not exist"
    , Unopenable
        "a folder where the key file belongs"
        (\_ -> createDirectoryIfMissing True)
        []
        []
        "inappropriate type"
    , Unopenable
        "a file that is no signing key"
        (\_ -> making "junk\n")
        []
        []
        "not a text envelope"
    ]

{- | An empty folder as the working directory, so that a relative path, an
address among them, can name a file made for the row.
-}
inScratch :: IO a -> IO a
inScratch act =
    withSystemTempDirectory "open-datum-opening" $ \dir ->
        withCurrentDirectory dir $ do
            BL.writeFile "plutus.json" (Aeson.encode syntheticBlueprint)
            act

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

-- | One command, naming this file in this way, in the working directory.
attempt
    :: Opening
    -> Named
    -> Way
    -> [(String, String)]
    -> [String]
    -> FilePath
    -> IO Attempt
attempt Opening{..} Named{..} way variables arguments path = do
    (environment, given) <- case way of
        ByFlag -> pure ([], [namedFlag, path])
        ByVariable -> pure ([(namedVariable, path)], [])
        ByWalletFile -> do
            writeFile "wallet.yaml" (namedKey <> ": " <> show path <> "\n")
            pure ([], ["--wallet-config", "wallet.yaml"])
    command <- openingWords
    (code, printed) <-
        run
            (environment <> variables)
            ( command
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
            , attemptPrinted = printed
            , attemptKept = receipt <> trace
            , attemptReceipt = Aeson.decodeStrict (BC.pack receipt)
            , attemptTrace =
                mapMaybe (Aeson.decodeStrict . BC.pack) (lines trace)
            }
  where
    kept file = do
        there <- doesFileExist file
        if there then BC.unpack <$> BS.readFile file else pure ""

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

-- | A right vault or key file is opened: what refuses the run comes after.
opensRows :: Spec
opensRows = do
    forM_ ways $ \way ->
        it ("a right vault, " <> wayName vaultSetting way) $ do
            sealed <- sealedVault
            inScratch $ do
                making sealed "keys/right.age"
                result <-
                    attempt
                        continuing{openingWords = pure ["continue", "short"]}
                        vaultSetting
                        way
                        [("CWT_PASSPHRASE", rightPassphrase)]
                        []
                        "keys/right.age"
                tracedRefusal (openingName continuing) result
                attemptCode result `shouldBe` ExitFailure 10
                reasonOf result `shouldSatisfy` (notAHash `isInfixOf`)
    forM_ ways $ \way ->
        it ("a right key file, " <> wayName keySetting way) $
            inScratch $ do
                making
                    (B16.encode (BC.replicate 32 'w'))
                    "keys/right.skey"
                result <-
                    attempt creating keySetting way [] [] "keys/right.skey"
                attemptTrace result
                    `shouldSatisfy` any
                        ( \event ->
                            KeyMap.lookup "event" event
                                == Just (Aeson.String "command-ended")
                        )
                reasonOf result `shouldNotSatisfy` (namedFlag keySetting `isInfixOf`)
                reasonOf result `shouldNotSatisfy` ("right.skey" `isInfixOf`)
                attemptPrinted result
                    `shouldSatisfy` ("opened a writer" `isInfixOf`)

openingSpec :: Spec
openingSpec = describe "a vault or a key file that cannot be opened" $ do
    openingRows creating vaultSetting unopenableVaults
    openingRows continuing vaultSetting unopenableVaults
    openingRows creating keySetting unopenableKeys
    openingRows folding keySetting unopenableKeys
    describe "and one that can be opens" opensRows
