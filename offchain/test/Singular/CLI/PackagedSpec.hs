{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.PackagedSpec
Description : An application's own commands run through the packaged front door
License     : Apache-2.0

A stand-in application with one reading command and one writing command is
passed to the packaged front door with an in-memory provider. Its commands
are read, helped, refused and run as Singular's are, under its own program
name, and Singular's commands keep working beside them.
-}
module Singular.CLI.PackagedSpec (spec) where

import Cardano.Wallet.Tools.Vault.File (createVaultFile)
import Cardano.Wallet.Tools.Vault.Passphrase (mkPassphrase)
import Cardano.Wallet.Tools.Vault.Payload
    ( OpenedKey (..)
    , generatePaymentSigningKey
    )
import Cardano.Wallet.Tools.Vault.Scrypt
    ( sealVault
    , vaultWorkFactorCap
    )
import Cardano.Wallet.Tools.Wallet (walletVersion)
import Control.Exception (bracket_, try)
import Control.Monad (forM_, join)
import Control.Tracer (traceWith)
import Data.ByteString.Char8 qualified as BC
import Data.Either (fromLeft, isLeft)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (isInfixOf, isPrefixOf)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Version (makeVersion, showVersion)
import Singular.CLI.Command
    ( CLIError (..)
    , InvocationBinary (..)
    , WriteSettings (..)
    , usage
    )
import Singular.CLI.Declared (nodeShape, signerShape)
import Singular.CLI.Failure (CommandFailure (..))
import Singular.CLI.FlagGroup
    ( DevelopmentPassphrase (..)
    , Signer (..)
    , parseFlagGroup
    )
import Singular.CLI.Options
    ( Leaf (..)
    , Shape (..)
    , helpText
    , standing
    , valued
    )
import Singular.CLI.Packaged
    ( AppCommand (..)
    , AppGroup (..)
    , Invocation (..)
    , Packaged (..)
    , composePackaged
    , neutralPackaged
    , readPackaged
    )
import Singular.CLI.Root (runPackagedVia)
import Singular.CLI.Session
    ( Env (..)
    , openSigner
    , openWriteSigner
    , serviceEnv
    , walletOfOpenedKey
    )
import Singular.CLI.Sources (noSources)
import Singular.CLI.Trace (Ended (..), TxEvent (..), txUnder)
import Singular.CLI.WalletMount (runWalletTree)
import Singular.Registry.RunStreams (captured)
import Singular.Registry.Wallet
    ( bech32Address
    , walletAddr
    )
import System.Directory (doesFileExist)
import System.Environment (setEnv, unsetEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (hPutStrLn, stderr)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.IO (OpenMode (..), defaultFileFlags, openFd)
import System.Posix.Types (Fd (..))
import Test.Hspec

-- | The program name of the stand-in application.
standIn :: String
standIn = "standin"

{- | The stand-in: a reading command in Singular's @registry@ group and a
writing command in a group of its own. Each records what its runner met.
-}
application :: IORef [String] -> Packaged
application seen =
    neutralPackaged
        { packagedName = standIn
        , packagedSummary = "A stand-in application."
        , packagedVersion = makeVersion [9, 8, 7]
        , packagedFooter = ["Stand-in footer."]
        , packagedGroups =
            [ AppGroup
                ["stand"]
                "Commands of the stand-in"
                ["The stand-in's own commands."]
            ]
        , packagedCommands = [noteCommand seen, postCommand seen]
        }

noteCommand :: IORef [String] -> AppCommand
noteCommand seen =
    AppCommand
        { appGroup = ["registry"]
        , appLeaf =
            Leaf
                { leafName = "note"
                , leafSummary = "Write a note"
                , leafDescription = ["Writes the label, as many times as asked."]
                , leafShape =
                    Each
                        [ Needs (standing (valued "--label" "TEXT" "What the note says."))
                        , Takes (valued "--times" "N" "How many times the note is written.")
                        ]
                , leafWord = Nothing
                , leafEnvironment = []
                , leafExamples = []
                , leafNotes = []
                }
        , appReading = \_ _ flags -> do
            label <-
                maybe
                    (Left (MissingFlag "--label"))
                    Right
                    (join (lookup "--label" flags))
            let times = maybe 1 read (join (lookup "--times" flags)) :: Int
            pure $ \env -> do
                modifyIORef'
                    seen
                    (<> ["note " <> label <> " from " <> T.unpack (envSource env)])
                traceWith (txUnder (envTracer env)) (TxBuilt "note" 1 Done)
                mapM_ (const (putStrLn label)) [1 .. times]
                pure ExitSuccess
        }

postCommand :: IORef [String] -> AppCommand
postCommand seen =
    AppCommand
        { appGroup = ["stand"]
        , appLeaf =
            Leaf
                { leafName = "post"
                , leafSummary = "Open the signer and say its address"
                , leafDescription = ["Opens the signer once and prints its address."]
                , leafShape = Each [signerShape, nodeShape]
                , leafWord = Nothing
                , leafEnvironment = []
                , leafExamples = []
                , leafNotes = []
                }
        , appReading = \_ _ flags -> do
            write <-
                parseFlagGroup
                    MissingFlag
                    BadValue
                    UnsafeSettings
                    WriteSettings
                    []
                    flags
            pure $ \env -> do
                modifyIORef' seen (<> ["post"])
                traceWith (txUnder (envTracer env)) (TxBuilt "post" 1 Done)
                opened <- openSigner 42 (writeSigner write)
                case opened of
                    Left why -> hPutStrLn stderr (standIn <> ": " <> why) >> pure (ExitFailure 1)
                    Right (_, address) -> putStrLn (bech32Address address) >> pure ExitSuccess
        }

-- | One packaged run of an application: status, standard output, standard error.
run
    :: Packaged
    -> [(String, String)]
    -> [String]
    -> IO (ExitCode, String, String)
run app environment args = do
    (code, out, err) <-
        captured
            ( runPackagedVia
                (\tracer -> (serviceEnv tracer){envSource = "in-memory"})
                app
                (pure (Just stderr))
                args
                environment
            )
    pure (code, BC.unpack out, BC.unpack err)

-- | A descriptor holding this passphrase as its one line.
descriptorOf :: FilePath -> String -> String -> IO Int
descriptorOf dir name passphrase = do
    BC.writeFile (dir </> name) (BC.pack (passphrase <> "\n"))
    Fd n <- openFd (dir </> name) ReadOnly defaultFileFlags
    pure (fromIntegral n)

-- | A sealed vault on the development network, and the address of its key.
withVault :: (FilePath -> FilePath -> String -> IO a) -> IO a
withVault use = withSystemTempDirectory "packaged" $ \dir -> do
    let vault = dir </> "alice.vault"
    passphrase <-
        either (fail . show) pure (mkPassphrase "the right passphrase")
    key <- generatePaymentSigningKey
    sealed <-
        sealVault vaultWorkFactorCap passphrase key
            >>= either (fail . show) pure
    createVaultFile vault sealed >>= either (fail . show) pure
    use
        dir
        vault
        (bech32Address (walletAddr (walletOfOpenedKey 42 (OpenedPlain key))))

-- | The words of a refusal, with the program's name in the places a refusal puts it: the first word, the usage line, the hint.
programWords :: String -> String -> [String]
programWords program = map rename . words
  where
    rename word = case word of
        "singular:" -> program <> ":"
        "singular" -> program
        "'singular" -> "'" <> program
        "`singular" -> "`" <> program
        other -> other

-- | The sentence that refused a composition, when it was refused.
refusal :: Either String a -> Maybe String
refusal = either Just (const Nothing)

spec :: Spec
spec = describe "an application's commands in the packaged front door" $ do
    commandsRun
    flagsDeclaredOnce
    helpFromDeclarations
    refusalsNameTheProgram
    singularCommandsUnderTheApplication
    groupOrder
    declarationShapes
    noShadowing
    oneApplicationValue
    signerOpenedOnce

commandsRun :: Spec
commandsRun = describe "application commands run" $ do
    it "reach the runner with the provider built from the composed tracer" $ do
        seen <- newIORef []
        (code, out, _) <-
            run
                (application seen)
                []
                ["registry", "note", "--label", "hello", "--times", "2"]
        code `shouldBe` ExitSuccess
        out `shouldBe` "hello\nhello\n"
        readIORef seen `shouldReturn` ["note hello from in-memory"]
    it
        "fill what the line leaves out from the environment, then the configuration file"
        $ withSystemTempDirectory "packaged"
        $ \dir -> do
            seen <- newIORef []
            (_, fromEnvironment, _) <-
                run
                    (application seen)
                    [("SINGULAR_LABEL", "from the variable")]
                    ["registry", "note"]
            fromEnvironment `shouldBe` "from the variable\n"
            let file = dir </> "app.json"
            writeFile file "{\"label\": \"from the file\"}"
            (_, fromFile, _) <-
                run (application seen) [] ["registry", "note", "--config", file]
            fromFile `shouldBe` "from the file\n"
            (_, line, _) <-
                run
                    (application seen)
                    [("SINGULAR_LABEL", "from the variable")]
                    ["registry", "note", "--config", file, "--label", "from the line"]
            line `shouldBe` "from the line\n"
    it
        "honour --trace-format: the format asked for, which differs from a file's default"
        $ withSystemTempDirectory "packaged"
        $ \dir -> do
            seen <- newIORef []
            let note = ["registry", "note", "--label", "x", "--trace", "how"]
                into path format = ["--trace-to", "file:" <> path, "--trace-format", format]
                asText = dir </> "text.log"
                asJson = dir </> "json.log"
            (textCode, _, _) <-
                run (application seen) [] (note <> into asText "text")
            (jsonCode, _, _) <-
                run (application seen) [] (note <> into asJson "json")
            textCode `shouldBe` ExitSuccess
            jsonCode `shouldBe` ExitSuccess
            text <- contentsOf asText
            text `shouldSatisfy` ("build note" `isInfixOf`)
            text `shouldNotSatisfy` ("tx-built" `isInfixOf`)
            json <- contentsOf asJson
            json `shouldSatisfy` ("tx-built" `isInfixOf`)
            json `shouldNotSatisfy` ("build note" `isInfixOf`)
    it "honour --trace: the level asked for, and no more" $
        withSystemTempDirectory "packaged" $ \dir -> do
            seen <- newIORef []
            let line level path =
                    [ "registry"
                    , "note"
                    , "--label"
                    , "x"
                    , "--trace"
                    , level
                    , "--trace-to"
                    , "file:" <> path
                    , "--trace-format"
                    , "text"
                    ]
                mechanics = dir </> "how.log"
                protocol = dir </> "what.log"
            _ <- run (application seen) [] (line "how" mechanics)
            _ <- run (application seen) [] (line "what" protocol)
            contentsOf mechanics >>= (`shouldSatisfy` ("build note" `isInfixOf`))
            contentsOf protocol `shouldReturn` ""
    it
        "honour --trace-to: a file sink takes the narration off standard error, and none asked takes it nowhere"
        $ withSystemTempDirectory "packaged"
        $ \dir -> do
            seen <- newIORef []
            let note = ["registry", "note", "--label", "x"]
                path = dir </> "narration.log"
            (_, _, toFile) <-
                run
                    (application seen)
                    []
                    ( note
                        <> [ "--trace"
                           , "how"
                           , "--trace-to"
                           , "file:" <> path
                           , "--trace-format"
                           , "text"
                           ]
                    )
            toFile `shouldBe` ""
            contentsOf path >>= (`shouldSatisfy` ("build note" `isInfixOf`))
            (_, _, toStderr) <-
                run (application seen) [] (note <> ["--trace", "how"])
            toStderr `shouldSatisfy` ("build note" `isInfixOf`)
            (_, _, nothingAsked) <- run (application seen) [] note
            nothingAsked `shouldBe` ""
    it
        "write the phase log named by the log variable, and no file when it is not named"
        $ withSystemTempDirectory "packaged"
        $ \dir -> do
            seen <- newIORef []
            let phases = dir </> "phases.log"
                note = ["registry", "note", "--label", "x"]
            (code, _, narration) <-
                run (application seen) [("SINGULAR_LOG", phases)] note
            code `shouldBe` ExitSuccess
            narration `shouldBe` ""
            written <- contentsOf phases
            written `shouldSatisfy` ("build" `isInfixOf`)
            written `shouldSatisfy` ("note" `isInfixOf`)
            let absent = dir </> "absent.log"
            _ <- run (application seen) [] note
            contentsOf absent `shouldReturn` ""
    it
        "include a writing command that opens the signer through the exported function"
        $ withVault
        $ \dir vault address -> do
            seen <- newIORef []
            fd <- descriptorOf dir "post.pass" "the right passphrase"
            (code, out, _) <-
                run
                    (application seen)
                    []
                    [ "stand"
                    , "post"
                    , "--signing-key-vault"
                    , vault
                    , "--passphrase-fd"
                    , show fd
                    , "--koios-url"
                    , "http://fixture.invalid"
                    , "--network-magic"
                    , "42"
                    ]
            code `shouldBe` ExitSuccess
            out `shouldBe` address <> "\n"
            readIORef seen `shouldReturn` ["post"]

flagsDeclaredOnce :: Spec
flagsDeclaredOnce = describe "flags declared once" $ do
    it
        "refuses by name a flag the command's declaration does not have, before its runner starts"
        $ do
            seen <- newIORef []
            (code, _, err) <-
                run
                    (application seen)
                    []
                    [ "registry"
                    , "note"
                    , "--label"
                    , "x"
                    , "--koios-url"
                    , "http://fixture.invalid"
                    ]
            code `shouldBe` ExitFailure 2
            take 1 (lines err)
                `shouldBe` ["standin: --koios-url is not accepted by registry note"]
            readIORef seen `shouldReturn` []
    it "refuses by name a flag no command of the binary declares" $ do
        seen <- newIORef []
        (code, _, err) <-
            run
                (application seen)
                []
                ["registry", "note", "--label", "x", "--nonsense", "1"]
        code `shouldBe` ExitFailure 2
        take 1 (lines err)
            `shouldBe` ["standin: --nonsense is not a flag standin reads"]
        readIORef seen `shouldReturn` []

helpFromDeclarations :: Spec
helpFromDeclarations = describe "help from the declarations" $ do
    it
        "lists the application's commands beside Singular's in the overview and the group pages"
        $ do
            seen <- newIORef []
            (code, overview, _) <- run (application seen) [] ["--help"]
            code `shouldBe` ExitSuccess
            take 1 (lines overview) `shouldBe` ["standin 9.8.7 (commit unknown)"]
            mapM_
                (\word -> overview `shouldSatisfy` (word `isInfixOf`))
                ["note", "stand", "wallet", "Stand-in footer."]
            overview
                `shouldNotSatisfy` ("Every command takes --trace" `isInfixOf`)
            (_, registry, _) <- run (application seen) [] ["registry", "--help"]
            mapM_
                (\word -> registry `shouldSatisfy` (word `isInfixOf`))
                ["create", "inspect", "note"]
            (_, stand, _) <- run (application seen) [] ["stand", "--help"]
            stand `shouldSatisfy` ("post" `isInfixOf`)
    it "gives each application command a page from its declaration" $ do
        seen <- newIORef []
        (code, page, _) <-
            run (application seen) [] ["registry", "note", "--help"]
        code `shouldBe` ExitSuccess
        mapM_
            (\word -> page `shouldSatisfy` (word `isInfixOf`))
            [ "--label TEXT"
            , "What the note says."
            , "--times N"
            , "Writes the label, as many times as asked."
            ]
        readIORef seen `shouldReturn` []
    it "names the application's program and version on the version line" $ do
        seen <- newIORef []
        (code, line, _) <- run (application seen) [] ["--version"]
        code `shouldBe` ExitSuccess
        take 1 (lines line) `shouldBe` ["standin 9.8.7 (commit unknown)"]
        drop 1 (lines line)
            `shouldBe` ["cardano-wallet-tools " <> showVersion walletVersion]

refusalsNameTheProgram :: Spec
refusalsNameTheProgram = describe "refusals name the program" $ do
    it
        "starts with the program, carries the usage and the hint, and ends with status 2"
        $ do
            seen <- newIORef []
            (code, _, err) <- run (application seen) [] ["registry", "note"]
            code `shouldBe` ExitFailure 2
            let ls = lines err
            take 1 ls `shouldBe` ["standin: missing --label"]
            err `shouldSatisfy` ("SINGULAR_LABEL" `isInfixOf`)
            err `shouldSatisfy` ("Usage: standin registry note" `isInfixOf`)
            take 1 (reverse ls) `shouldBe` ["Try 'standin registry note --help'."]
    it
        "says a path that is neither Singular's nor the application's is not a command, with the nearest"
        $ do
            seen <- newIORef []
            (code, _, err) <- run (application seen) [] ["registry", "nout"]
            code `shouldBe` ExitFailure 2
            take 1 (lines err)
                `shouldBe` ["standin: not a command standin supports: registry nout"]
            err
                `shouldSatisfy` ("Did you mean `standin registry note`?" `isInfixOf`)

singularCommandsUnderTheApplication :: Spec
singularCommandsUnderTheApplication = describe "Singular's commands under an application" $ do
    it "refuse as in singular, the program name aside" $ do
        seen <- newIORef []
        mapM_
            ( \line -> do
                (singularCode, _, singularErr) <- run neutralPackaged [] line
                (code, _, err) <- run (application seen) [] line
                code `shouldBe` singularCode
                words err `shouldBe` programWords standIn singularErr
            )
            [ ["registry", "create"]
            , ["registry", "inspect"]
            , ["submit", "bundle.json"]
            ]
    it "refuse a flag only an application command declares" $ do
        seen <- newIORef []
        mapM_
            ( \(command, line) -> do
                (code, _, err) <- run (application seen) [] line
                code `shouldBe` ExitFailure 2
                take 1 (lines err)
                    `shouldBe` ["standin: --label is not accepted by " <> command]
            )
            [ ("registry inspect", ["registry", "inspect", "--label", "x"])
            ]
        readIORef seen `shouldReturn` []
    it "mount the wallet tree under the program's own name" $ do
        seen <- newIORef []
        (code, page, _) <- run (application seen) [] ["wallet", "--help"]
        code `shouldBe` ExitSuccess
        mapM_
            (\word -> page `shouldSatisfy` (word `isInfixOf`))
            ["standin wallet", "submit", "send"]

noShadowing :: Spec
noShadowing = describe "no shadowing" $ do
    let shadowing seen =
            (application seen)
                { packagedCommands =
                    [ (noteCommand seen)
                        { appGroup = ["registry"]
                        , appLeaf = (appLeaf (noteCommand seen)){leafName = "create"}
                        }
                    ]
                }
    it
        "refuses, when composed, a command whose path Singular already runs"
        $ do
            seen <- newIORef []
            refusal (composePackaged (shadowing seen))
                `shouldSatisfy` any ("registry create" `isInfixOf`)
    it
        "never replaces Singular's command: the front door refuses to start naming the path"
        $ do
            seen <- newIORef []
            (code, out, err) <- run (shadowing seen) [] ["registry", "create"]
            code `shouldNotBe` ExitSuccess
            out `shouldBe` ""
            take 1 (lines err) `shouldSatisfy` all ("standin: " `isPrefixOf`)
            err `shouldSatisfy` ("registry create" `isInfixOf`)
            readIORef seen `shouldReturn` []
    it "refuses a command whose path is one of Singular's groups" $ do
        seen <- newIORef []
        let onGroup =
                (application seen)
                    { packagedCommands =
                        [ (noteCommand seen)
                            { appGroup = []
                            , appLeaf = (appLeaf (noteCommand seen)){leafName = "wallet"}
                            }
                        ]
                    }
        refusal (composePackaged onGroup)
            `shouldSatisfy` any ("wallet" `isInfixOf`)
    it
        "refuses two commands at one path, and a command in a group nobody declares"
        $ do
            seen <- newIORef []
            let twice =
                    (application seen)
                        { packagedCommands = [noteCommand seen, noteCommand seen]
                        }
                lost =
                    (application seen)
                        { packagedCommands = [(noteCommand seen){appGroup = ["nowhere"]}]
                        }
            refusal (composePackaged twice)
                `shouldSatisfy` any ("registry note" `isInfixOf`)
            refusal (composePackaged lost)
                `shouldSatisfy` any ("nowhere" `isInfixOf`)
    it "composes the stand-in itself" $ do
        seen <- newIORef []
        refusal (composePackaged (application seen)) `shouldBe` Nothing

oneApplicationValue :: Spec
oneApplicationValue = describe "one application value" $ do
    it "makes singular the front door with the neutral value" $
        fmap
            (\binary -> helpText (binaryProgram binary) [] [])
            (composePackaged neutralPackaged)
            `shouldBe` Right usage
    it
        "is run by the front door as Singular's own program, name and summary included"
        $ do
            (code, out, _) <- run neutralPackaged [] ["--help"]
            code `shouldBe` ExitSuccess
            out `shouldBe` usage

signerOpenedOnce :: Spec
signerOpenedOnce = describe "signer opened once" $ do
    it
        "opens a sealed vault and returns the address wallet address prints for it"
        $ withVault
        $ \dir vault address -> do
            fd <- descriptorOf dir "open.pass" "the right passphrase"
            opened <- openSigner 42 (SignerVault vault (Just fd) Nothing Nothing)
            fmap (bech32Address . snd) opened `shouldBe` Right address
            case opened of
                Right (SignerVaultOpened _, _) -> pure ()
                other ->
                    expectationFailure
                        ("the vault was not returned open: " <> show (fmap fst other))
    it
        "reads the passphrase once: a descriptor holding one line serves one opening"
        $ withVault
        $ \dir vault _ -> do
            fd <- descriptorOf dir "once.pass" "the right passphrase"
            first <- openSigner 42 (SignerVault vault (Just fd) Nothing Nothing)
            first `shouldSatisfy` either (const False) (const True)
    it
        "refuses a wrong passphrase with the sentence the write commands give"
        $ withVault
        $ \dir vault _ -> do
            wrong <- descriptorOf dir "wrong.pass" "another passphrase"
            refused <-
                openSigner 42 (SignerVault vault (Just wrong) Nothing Nothing)
            sentence <- case refused of
                Left why -> pure why
                Right _ -> fail "a wrong passphrase opened the vault"
            sentence `shouldSatisfy` (vault `isInfixOf`)
            again <- descriptorOf dir "wrong-again.pass" "another passphrase"
            write <- either (fail . show) pure (settingsFor vault again)
            thrown <- try (openWriteSigner write)
            case thrown of
                Left (CommandFailure _ why _) -> why `shouldBe` sentence
                Right _ ->
                    expectationFailure
                        "the write commands opened the vault with a wrong passphrase"
    it "leaves a vault already open as it is, with its address" $
        withVault $ \dir vault address -> do
            fd <- descriptorOf dir "reopen.pass" "the right passphrase"
            Right (signer, _) <-
                openSigner 42 (SignerVault vault (Just fd) Nothing Nothing)
            reopened <- openSigner 42 signer
            fmap (bech32Address . snd) reopened `shouldBe` Right address
    describe "the development passphrase of the wallet library" $ do
        it "is the one the settings resolved, on a development network" $
            withVault $ \_ vault address -> do
                opened <-
                    openSigner
                        42
                        (carrying vault "the right passphrase")
                fmap (bech32Address . snd) opened `shouldBe` Right address
        it "reads a non-ASCII passphrase as the library does, UTF-8" $
            withSystemTempDirectory "unicode" $ \dir -> do
                let vault = dir </> "unicode.vault"
                    environment = [("CWT_PASSPHRASE", unicodePassphrase)]
                sealedByLibrary vault environment
                signer <- settingsSigner vault environment
                opened <- openSigner 42 signer
                case opened of
                    Right (SignerVaultOpened _, _) -> pure ()
                    other ->
                        expectationFailure
                            ( "the vault the library sealed did not open: "
                                <> show (fmap fst other)
                            )
        it "control: a single-byte reader of the same variable fails" $
            withSystemTempDirectory "unicode" $ \dir -> do
                let vault = dir </> "unicode.vault"
                    environment = [("CWT_PASSPHRASE", unicodePassphrase)]
                sealedByLibrary vault environment
                signer <- settingsSigner vault environment
                opened <- openSigner 42 (singleByte environment signer)
                opened `shouldSatisfy` isLeft
        it "is refused on a public network, naming the variable" $
            withVault $ \_ vault _ -> do
                refused <-
                    openSigner 1 (carrying vault "the right passphrase")
                fromLeft "" refused
                    `shouldSatisfy` ("CWT_PASSPHRASE" `isInfixOf`)
        it "reads no environment: the process variable is not the choice" $
            withVault $ \_ vault _ ->
                withPassphraseVariable "the right passphrase" $ do
                    refused <-
                        openSigner 42 (carrying vault "another passphrase")
                    refused `shouldSatisfy` isLeft
        it "is fed from the settings' environment by the write reader" $
            withVault $ \_ vault address -> do
                write <-
                    either (fail . show) pure $
                        parseFlagGroup
                            MissingFlag
                            BadValue
                            UnsafeSettings
                            WriteSettings
                            [("CWT_PASSPHRASE", "the right passphrase")]
                            [ ("--koios-url", Just "http://fixture.invalid")
                            , ("--network-magic", Just "42")
                            , ("--signing-key-vault", Just vault)
                            ]
                case write of
                    WriteSettings _ signer _ -> do
                        opened <- openSigner 42 signer
                        fmap (bech32Address . snd) opened
                            `shouldBe` Right address
  where
    sealedByLibrary vault environment = do
        code <-
            runWalletTree
                "singular"
                environment
                [ "wallet"
                , "create"
                , "--out"
                , vault
                , "--network-magic"
                , "42"
                , "--work-factor"
                , "4"
                ]
        code `shouldBe` ExitSuccess
    settingsSigner vault environment =
        either (fail . show) pure $
            parseFlagGroup
                MissingFlag
                BadValue
                UnsafeSettings
                (\_ signer _ -> signer)
                environment
                [ ("--koios-url", Just "http://fixture.invalid")
                , ("--network-magic", Just "42")
                , ("--signing-key-vault", Just vault)
                ]
    -- the variable read one byte to a character, as the old reader did
    singleByte environment = \case
        SignerVault vault descriptor identity _ ->
            SignerVault
                vault
                descriptor
                identity
                ( DevelopmentPassphrase . BC.pack
                    <$> lookup "CWT_PASSPHRASE" environment
                )
        other -> other
    carrying vault value =
        SignerVault
            vault
            Nothing
            Nothing
            (Just (DevelopmentPassphrase (TE.encodeUtf8 (T.pack value))))
    settingsFor vault fd =
        parseFlagGroup
            MissingFlag
            BadValue
            UnsafeSettings
            WriteSettings
            []
            [ ("--koios-url", Just "http://fixture.invalid")
            , ("--network-magic", Just "42")
            , ("--signing-key-vault", Just vault)
            , ("--passphrase-fd", Just (show fd))
            ]

-- | Run an action with the development passphrase variable set to this value.
withPassphraseVariable :: String -> IO a -> IO a
withPassphraseVariable value =
    bracket_
        (setEnv "CWT_PASSPHRASE" value)
        (unsetEnv "CWT_PASSPHRASE")

-- | What a file holds, nothing when it is not there.
contentsOf :: FilePath -> IO String
contentsOf path = do
    there <- doesFileExist path
    if there then readFile path else pure ""

-- | A command at this path that prints its own path when it runs.
pingAt :: IORef [String] -> [String] -> AppCommand
pingAt seen group = commandNamed seen group "ping"

-- | A command of this name in this group that prints its own path when it runs.
commandNamed :: IORef [String] -> [String] -> String -> AppCommand
commandNamed seen group name =
    AppCommand
        { appGroup = group
        , appLeaf =
            Leaf
                { leafName = name
                , leafSummary = "Say where it stands"
                , leafDescription = []
                , leafShape = Each []
                , leafWord = Nothing
                , leafEnvironment = []
                , leafExamples = []
                , leafNotes = []
                }
        , appReading = \_ _ _ ->
            Right $ \_ -> do
                modifyIORef' seen (<> [unwords group])
                putStrLn (unwords group)
                pure ExitSuccess
        }

groupOrder :: Spec
groupOrder = describe "no declared command is unreachable" $ do
    let groups =
            [ AppGroup ["outer"] "Outer commands" ["Outer."]
            , AppGroup ["outer", "inner"] "Inner commands" ["Inner."]
            ]
        declared seen order =
            (application seen)
                { packagedGroups = order groups
                , packagedCommands =
                    [pingAt seen ["outer"], pingAt seen ["outer", "inner"]]
                }
    forM_
        [ ("a parent before its child", id)
        , ("a child before its parent", reverse)
        ]
        $ \(label, order) ->
            it ("runs and lists both commands of a nested group, " <> label) $ do
                seen <- newIORef []
                let app = declared seen order
                (outerCode, outer, _) <- run app [] ["outer", "ping"]
                (innerCode, inner, _) <- run app [] ["outer", "inner", "ping"]
                (outerCode, outer) `shouldBe` (ExitSuccess, "outer\n")
                (innerCode, inner) `shouldBe` (ExitSuccess, "outer inner\n")
                (_, page, _) <- run app [] ["outer", "--help"]
                mapM_
                    (\word -> page `shouldSatisfy` (word `isInfixOf`))
                    ["ping", "inner"]
                (_, innerPage, _) <- run app [] ["outer", "inner", "--help"]
                innerPage `shouldSatisfy` ("ping" `isInfixOf`)
    it "refuses a group whose parent nobody declares" $ do
        seen <- newIORef []
        let orphan =
                (application seen)
                    { packagedGroups = [AppGroup ["outer", "inner"] "Inner" []]
                    }
        refusal (composePackaged orphan)
            `shouldSatisfy` any ("outer" `isInfixOf`)

{- | Every declaration over a small universe of groups and commands, each
declared in two orders: composing refuses it, or each command it declares is
reached by its path and listed in its group's help. The universe holds a path
through a Singular command, through one of the application's commands, through
a group nobody declares, a group Singular owns, a nested group and a top-level
command, so a declaration that composes cannot hide a command.
-}
declarationShapes :: Spec
declarationShapes = describe
    "every declaration is refused, or every command it declares is reachable"
    $ do
        let groupUniverse =
                [ ["outer"]
                , ["outer", "inner"]
                , ["registry"]
                , ["wallet"]
                , ["ghost", "deep"]
                , ["outer", "ping"]
                ]
            commandUniverse =
                [ (["outer"], "ping")
                , (["outer", "inner"], "ping")
                , (["registry"], "ping")
                , (["wallet"], "ping")
                , (["outer", "ping"], "deeper")
                , (["ghost"], "ping")
                , ([], "top")
                ]
            subsets = foldr (\x acc -> acc <> map (x :) acc) [[]]
        it
            "holds for every declaration of the universe, in two orders of its groups"
            $ do
                seen <- newIORef []
                let declarations =
                        [ (groups, commands, order)
                        | groups <- subsets groupUniverse
                        , commands <- subsets commandUniverse
                        , order <- [id, reverse]
                        ]
                    outcome (groups, commands, order) =
                        let app =
                                (application seen)
                                    { packagedGroups =
                                        [AppGroup g (unwords g) [] | g <- order groups]
                                    , packagedCommands =
                                        [commandNamed seen g n | (g, n) <- commands]
                                    }
                        in  case composePackaged app of
                                Left _ -> Nothing
                                Right binary ->
                                    Just
                                        [ (g, n)
                                        | (g, n) <- commands
                                        , not (reachable app binary g n)
                                        ]
                    reachable app binary g n =
                        case readPackaged app binary (noSources []) (g <> [n]) of
                            Right (Applied _, _) ->
                                n
                                    `isInfixOf` helpText (binaryProgram binary) [] g
                            _ -> False
                    outcomes = map outcome declarations
                -- no declaration that composes loses a command
                [ (groups, commands, lost)
                  | ((groups, commands, _), Just lost@(_ : _)) <-
                        zip declarations outcomes
                  ]
                    `shouldBe` []
                -- and the check is not vacuous: many declarations compose, many are refused
                length [() | ((_, _ : _, _), Just _) <- zip declarations outcomes]
                    `shouldSatisfy` (> 20)
                length [() | Nothing <- outcomes] `shouldSatisfy` (> 1000)
        it
            "refuses a command in a group that runs through a Singular command, or through one of its own"
            $ do
                seen <- newIORef []
                let through group =
                        (application seen)
                            { packagedCommands = [commandNamed seen group "ping"]
                            }
                    throughOwn =
                        (application seen)
                            { packagedCommands =
                                [ commandNamed seen ["registry"] "own"
                                , commandNamed seen ["registry", "own"] "deeper"
                                ]
                            }
                refusal (composePackaged (through ["submit"]))
                    `shouldSatisfy` any ("submit" `isInfixOf`)
                refusal (composePackaged throughOwn)
                    `shouldSatisfy` any ("registry own" `isInfixOf`)
                refusal (composePackaged (through ["ghost"]))
                    `shouldSatisfy` any ("ghost" `isInfixOf`)

-- | A development passphrase that is not ASCII.
unicodePassphrase :: String
unicodePassphrase = "pässwörd ünï"
