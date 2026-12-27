{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.CLI.Command
Description : What a @singular@ command line asks for, parsed without effects
License     : Apache-2.0

The registry, wallet and submit commands, read from the command line alone:
no file, node, key or environment is touched here, so every refusal
below happens before anything is read or submitted.

* @registry create@ creates the registry of an application;
* @submit@ sends a bundle its signers witnessed, taking the witness
  files, the bundle and the node settings, and no wallet key or vault.

The create command names the Koios URL, network and signer. Partial settings
and mainnet are refused before file reads or provider effects. Obsolete backend
and socket settings are refused on every command, including --backend koios.
-}
module Singular.CLI.Command
    ( -- * Commands
      Command (..)
    , InspectArgs (..)
    , ProviderSettings (..)
    , StateCreateArgs (..)
    , ContinueArgs (..)
    , StateFoldArgs (..)
    , WriteSettings (..)
    , RegistryAccess (..)
    , Key (..)
    , ApplicationPolicy (..)

      -- * Parsing
    , CLIError (..)
    , parseCommand
    , parseCommandWithEnvironment
    , parseInvocation
    , parseInvocationFrom
    , InvocationBinary (..)
    , singularBinary
    , commandOver
    , readInvocationFrom
    , loadInvocationSourcesFor
    , loadSharedSources
    , loadInvocationSources
    , parseWithGroup
    , renderCLIError
    , renderCLIErrorFor
    , usage
    , singularVersion
    , singularHint
    , binaryHint
    , refusalHint
    , refusalHintFor
    , refuseRetiredEnvironment
    , retiredEnvironment
    , refuseRetiredSettings
    , maxKeyBytes
    , keyFlags

      -- * Checking an unsigned bundle
    , BundleCheckArgs (..)
    ) where

import Cardano.Ledger.TxIn (TxIn)
import Control.Monad (forM_, unless, when)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS (length)
import Data.ByteString.Base16 qualified as B16 (decode)
import Data.ByteString.Short qualified as SBS
    ( ShortByteString
    , toShort
    )
import Data.List (partition)
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as T (pack)
import Data.Text.Encoding qualified as TE (encodeUtf8)
import Data.Version (Version)
import Data.Word (Word32)
import GHC.Generics (Generic)
import Paths_singular_registry qualified as Paths (version)
import Singular.CLI.Declared (saveStateToken)
import Singular.CLI.FlagGroup
    ( Signer (..)
    , commonFlagGroup
    , commonSwitches
    , parseFlagGroup
    , readProviderSettings
    , traceFlags
    , traceRequestFrom
    , vaultRunNeeds
    )
import Singular.CLI.Help (singularHelp, singularProgram)
import Singular.CLI.Inspect (ReaderArgs, readerArgs)
import Singular.CLI.Key (KeyRefusal (..), keyFlags, maxKeyBytes)
import Singular.CLI.Options
    ( Accepted
        ( Accepted
        , acceptedEarly
        , acceptedSwitches
        , acceptedValued
        )
    , Flag (flagName)
    , Leaf (leafName, leafShape)
    , Node (..)
    , Program (programName, programNodes)
    , Raw (..)
    , Refusal (UnknownFlag)
    , helpText
    , hintLines
    , identityLine
    , leafAt
    , readLine
    , refusalAs
    , resolvePath
    , shapeFlags
    )
import Singular.CLI.Sources
    ( Sources (sourceConfig, sourceEnvironment)
    , applySources
    , loadSources
    , missingHint
    , noSources
    , sourceConflict
    )
import Singular.CLI.Trace (TraceRequest (..))
import Singular.CLI.Version (releaseVersion)
import Singular.CLI.WalletMount
    ( sharedEnvironment
    , sharedFlags
    , walletIdentityLine
    )
import Singular.Registry.Deployment (parseOutRef)
import Singular.Registry.LedgerProvider (Asset)
import Singular.Registry.ProviderAddress (shownWord)
import Singular.Registry.ProviderSettings (ProviderSettings (..))

-- | A registry key: the bytes the leaf and the active token are named by.
newtype Key = Key {unKey :: ByteString}
    deriving stock (Eq, Show)

{- | @--application-policy HEX@: the 28-byte policy hash a @registry create@
pins, as parsed bytes. Nothing else carries it: any other command refuses
the flag by name.
-}
newtype ApplicationPolicy = ApplicationPolicy
    { unApplicationPolicy :: SBS.ShortByteString
    }
    deriving stock (Eq, Show)

{- | The node and the wallet a write command funds and signs from, or the
external signer it stages for: one signer names the run.
-}
data WriteSettings = WriteSettings
    { writeProvider :: ProviderSettings
    , writeSigner :: Signer
    -- ^ The key file, or the address with its bundle file; read, never printed
    , writeConfirmTimeout :: Maybe Int
    {- ^ Seconds to wait for each submission to confirm; unset, ten minutes.
    The bound holds even when the node is lost after accepting the
    submission. On expiry the command stops with the submission
    journalled, never resubmitting.
    -}
    }
    deriving stock (Eq, Show)

{- | The registry a command acts on: its state token (@--state-token@, or
@SINGULAR_STATE_TOKEN@), the only name a registry has.
-}
newtype RegistryAccess = RegistryAccess
    { accessToken :: Asset
    }
    deriving stock (Eq, Show)

{- | @registry create@: the registry of an application, made by spending a seed
of the wallet. The state validator is the one the release carries, applied to
the application's policy; the program that hosts the command may fix that
policy itself, as open datum does.
-}
data StateCreateArgs = StateCreateArgs
    { stateCreateStateDir :: Maybe FilePath
    -- ^ Optional state root override; absent, the managed default root applies
    , stateCreateBlueprint :: FilePath
    , stateCreateWrite :: WriteSettings
    , stateCreateSeed :: Maybe TxIn
    -- ^ The wallet output the creation spends; the largest ada-only output when absent
    , stateCreatePolicy :: Maybe ApplicationPolicy
    -- ^ The application's policy, when the program does not fix it
    , stateCreateReceipt :: Maybe FilePath
    }
    deriving stock (Eq, Show)

-- | @fold@: the pending registrations of a registry, folded by this wallet.
data StateFoldArgs = StateFoldArgs
    { stateFoldStateDir :: Maybe FilePath
    , stateFoldAccess :: RegistryAccess
    , stateFoldBlueprint :: FilePath
    , stateFoldWrite :: WriteSettings
    , stateFoldPending :: [TxIn]
    -- ^ An explicit batch; empty discovers requests from public approvals.
    , stateFoldLimit :: Maybe Word32
    -- ^ A cap on the automatic prefix; an explicit batch is never trimmed.
    , stateFoldReceipt :: Maybe FilePath
    }
    deriving stock (Eq, Show)

-- | @registry inspect@: node settings only, never a wallet.
data InspectArgs = InspectArgs
    { inspectStateDir :: Maybe FilePath
    -- ^ Optional state root override; absent, the managed default root applies
    , inspectAccess :: RegistryAccess
    {- ^ The registry, by its state token: required on every command but
    create.
    -}
    , inspectBlueprint :: FilePath
    , inspectProvider :: ProviderSettings
    , inspectKey :: Key
    , inspectOutputsAt :: Maybe String
    {- ^ @--outputs-at@: a public address whose outputs the receipt also lists, read
    from the node apart from any write
    -}
    , inspectWalletAddress :: Maybe String
    {- ^ @--wallet-address@: the caller's public address, locating the managed
    partition whose journal this inspect reconciles. Absent, the inspect is a
    stateless chain read that reconciles no wallet journal. Never a signing key.
    -}
    , inspectReceipt :: Maybe FilePath
    }
    deriving stock (Eq, Show)

-- | @bundle-check@: the unsigned bundle, the chain settings read as @submit@ reads them, and the file the report is also written to (@--receipt@). No key, no vault: it reads and sends nothing.
data BundleCheckArgs = BundleCheckArgs
    { bundleCheckBundlePath :: FilePath
    -- ^ The bundle of unsigned transactions, the command's one argument
    , bundleCheckProvider :: ProviderSettings
    -- ^ The node settings, read exactly as @submit@ reads them
    , bundleCheckReceipt :: Maybe FilePath
    -- ^ @--receipt FILE@: also write the report here
    }
    deriving stock (Eq, Show)

{- | @registry continue@: a run saved as a bundle, gone on with by the vault
that signed for it.
-}
data ContinueArgs = ContinueArgs
    { continueStateDir :: Maybe FilePath
    -- ^ Optional state root override; absent, the managed default root applies
    , continueBundleHash :: Text
    -- ^ The whole hash of the saved bundle
    , continueWrite :: WriteSettings
    , continueReceipt :: Maybe FilePath
    }
    deriving stock (Eq, Show)

-- | One parsed command line.
data Command
    = {- | A help page or the version line, to print as it stands: the command
      line asked for it, so nothing else runs
      -}
      Help String
    | RegistryInspect ReaderArgs
    | StateCreate StateCreateArgs
    | RegistryContinue ContinueArgs
    | BundleCheck BundleCheckArgs
    deriving stock (Eq, Show, Generic)

-- | Why a command line was refused before anything ran.
data CLIError
    = -- | the words, each as 'shownWord' repeats it
      UnknownCommand [String]
    | RemovedSetting String
    | MissingFlag String
    | BadValue String String
    | -- | the key reader's named reason
      KeyRefused KeyRefusal
    | UnsafeSettings String
    | SigningKeyNotAccepted
    | PreviewTakesNoKey
    | {- | A recognised constraint the command does not enforce: refused with
      its name and the command, before any key is read or anything written
      -}
      UnsupportedFlag String String
    | -- | the settings the config file or the environment give cannot be used, said in one sentence
      ConfigRefused String
    deriving stock (Eq, Show)

-- | Parse a command line.
parseCommand :: [String] -> Either CLIError Command
parseCommand = parseWith []

-- | Parse a command line with its environment.
parseWith :: [(String, String)] -> [String] -> Either CLIError Command
parseWith = parseWithGroup (commonFlagGroup <> extraValuedFlags)

{- | Parse a command line with its environment over an explicit flag group:
the command line is read over exactly these valued flags. The exported
parser applies this to the common group plus this binary's extras.
-}
parseWithGroup
    :: [String] -> [(String, String)] -> [String] -> Either CLIError Command
parseWithGroup group environment args =
    readFlags group args
        >>= commandFrom environment
            . applySources
                (singularProgram singularVersion)
                (noSources environment)

{- | Read a command line over the valued flags a binary owns, with the
switches every binary reads. The reading is the library's; what a flag
means, and which command refuses it, is the command's.
-}
readFlags :: [String] -> [String] -> Either CLIError Raw
readFlags group = readLineFor (singularBinaryOver group)

{- | What a command line read flat asks for. The switches and
the configuration files are taken out of the flags, which keep their first
occurrence first, as the commands read them.
-}
commandFrom :: [(String, String)] -> Raw -> Either CLIError Command
commandFrom = commandOver (singularProgram singularVersion)

{- | The same over a composed program: the help pages, the version line and the
command a word names are the program's own declarations.
-}
commandOver
    :: Program -> [(String, String)] -> Raw -> Either CLIError Command
commandOver program environment (Raw ws allFlags) = do
    let flags =
            [ flag
            | flag@(name, _) <- allFlags
            , name `notElem` ["--version", "--config", "--wallet-config"]
            ]
        helpAsked = "--help" `elem` map fst flags
        askedFor =
            Help
                ( helpText
                    program
                    environment
                    (fst (resolvePath program ws))
                )
    if helpAsked
        then Right askedFor
        else
            if any ((== "--version") . fst) allFlags
                then
                    Right
                        ( Help
                            ( identityLine program environment
                                <> "\n"
                                <> walletIdentityLine
                                <> "\n"
                            )
                        )
                else
                    refuseReadSwitches ws flags
                        >> refuseWindows ws flags
                        >> refuseSaveStateToken ws flags
                        >> refuseWalletSettings ws flags
                        >> case ws of
                            [] -> Right askedFor
                            ["bundle-check", bundle] ->
                                BundleCheck <$> bundleCheckArgs bundle flags
                            ["bundle-check"] ->
                                Left (MissingFlag "BUNDLE")
                            ["registry"] -> Right askedFor
                            ["registry", "inspect"] ->
                                RegistryInspect
                                    <$> readerArgs MissingFlag BadValue KeyRefused environment flags
                            ["registry", "create"] ->
                                refuseOutside "registry create" stateCreateAllowed flags
                                    >> (StateCreate <$> stateCreateArgs flags)
                            ["registry", "continue", hash] ->
                                refuseOutside "registry continue" continueAllowed flags
                                    >> ( RegistryContinue
                                            <$> continueArgs hash flags
                                       )
                            ["registry", "continue"] ->
                                Left (MissingFlag "BUNDLE_HASH")
                            _ -> Left (UnknownCommand (map shownWord ws))
  where
    refuseReadSwitches words' flags =
        unless (words' == ["registry", "inspect"]) $
            forM_ ["--json", "--query-work"] $ \flag ->
                when (isJust (lookup flag flags)) $
                    Left (BadValue flag "is an inspect flag")
    -- @--save-state-token@ keeps the name of the registry a create makes; any
    -- other command refuses it by name rather than ignore it.
    refuseSaveStateToken words' flags =
        when
            ( isJust (lookup saveSwitch flags)
                && words' /= ["registry", "create"]
            )
            $ Left
                ( BadValue
                    saveSwitch
                    "is a create flag: only create keeps the registry's name"
                )
    saveSwitch = flagName saveStateToken
    -- It is judged before anything else of the create is: a preview creates
    -- nothing and an external signer's registry does not exist until its bundle
    -- is submitted, so neither has a name to keep. The file is the one the
    -- settings are read from.
    refuseWindows words' flags =
        unless (words' == ["registry", "create"]) $
            forM_ ["--process-time", "--retract-time"] $ \flag ->
                when (isJust (lookup flag flags)) $
                    Left
                        ( BadValue
                            flag
                            "is a registry create flag: windows are fixed for the life of a registry"
                        )
    -- @--bundle@ is where a write's run goes for signing elsewhere; a
    -- command that writes nothing refuses it by name rather than ignore it.
    refuseWalletSettings words' flags =
        unless (signs words')
            $ forM_
                [ "--signing-key"
                , "--signing-key-vault"
                , "--vault-identity"
                , "--passphrase-fd"
                ]
            $ \flag ->
                when (isJust (lookup flag flags)) $
                    Left
                        ( BadValue
                            flag
                            "is a signer flag: only the registry writes read it"
                        )
    -- the commands that sign
    signs = \case
        ["registry", "create"] -> True
        "registry" : "continue" : _ -> True
        _ -> False
    -- it takes the vault of the run and no other signer
    continueAllowed =
        [ "--state-dir"
        , "--receipt"
        , "--koios-url"
        , "--network-magic"
        , "--koios-token-file"
        , "--network-time"
        , "--signing-key-vault"
        , "--vault-identity"
        , "--passphrase-fd"
        , "--confirm-timeout"
        , "--trace"
        , "--trace-to"
        , "--trace-format"
        ]
    continueArgs hash flags = do
        either (Left . UnsafeSettings) pure (vaultRunNeeds flags)
        settings <-
            parseFlagGroup
                MissingFlag
                BadValue
                UnsafeSettings
                WriteSettings
                environment
                flags
        pure
            ContinueArgs
                { continueStateDir = optional "--state-dir" flags
                , continueBundleHash = T.pack hash
                , continueWrite = settings
                , continueReceipt = optional "--receipt" flags
                }
    -- @--application-policy@ pins what @registry create@ boots; any other
    -- command refuses it by name rather than ignore it.
    applicationPolicyFrom flags = case optional "--application-policy" flags of
        Nothing -> Right Nothing
        Just spelling -> case parseApplicationPolicy (T.pack spelling) of
            Right pinned -> Right (Just pinned)
            Left why -> Left (BadValue "--application-policy" why)
    parseApplicationPolicy spelling = case B16.decode (TE.encodeUtf8 spelling) of
        Left _ ->
            Left "is not hex: give 56 hex characters (a 28-byte policy hash)"
        Right bytes
            | BS.length bytes == 28 ->
                Right (ApplicationPolicy (SBS.toShort bytes))
            | otherwise ->
                Left
                    ( "is "
                        <> show (BS.length bytes)
                        <> " bytes, not 28: give 56 hex characters (a 28-byte policy hash)"
                    )
    stateCreateAllowed =
        [ "--state-dir"
        , "--blueprint"
        , "--seed"
        , "--application-policy"
        , "--receipt"
        ]
            <> stateWriteFlags
    stateWriteFlags =
        [ "--koios-url"
        , "--network-magic"
        , "--koios-token-file"
        , "--network-time"
        , "--signing-key-vault"
        , "--vault-identity"
        , "--passphrase-fd"
        , "--wallet-address"
        , "--bundle"
        , "--signing-key"
        , "--confirm-timeout"
        , "--trace"
        , "--trace-to"
        , "--trace-format"
        ]
    refuseOutside command allowed flags =
        forM_ flags $ \(flag, _) ->
            unless (flag `elem` allowed) $
                Left $
                    if flag `elem` ["--fund-input", "--max-outlay"]
                        then
                            BadValue
                                flag
                                ( "is not accepted by "
                                    <> command
                                    <> ": the builders choose the funding, so there is no funding choice and no spending limit"
                                )
                        else BadValue flag ("is not accepted by " <> command)
    stateCreateArgs flags = do
        let dir = optional "--state-dir" flags
        bp <- required "--blueprint" flags
        policy <-
            applicationPolicyFrom flags >>= \case
                Nothing -> Left (MissingFlag "--application-policy")
                Just pinned -> Right pinned
        settings <-
            parseFlagGroup
                MissingFlag
                BadValue
                UnsafeSettings
                WriteSettings
                environment
                flags
        seeded <- case optional "--seed" flags of
            Nothing -> Right Nothing
            Just s -> case parseOutRef (T.pack s) of
                Right i -> Right (Just i)
                Left err -> Left (BadValue "--seed" err)
        pure
            StateCreateArgs
                { stateCreateStateDir = dir
                , stateCreateBlueprint = bp
                , stateCreateWrite = settings
                , stateCreateSeed = seeded
                , stateCreatePolicy = Just policy
                , stateCreateReceipt = optional "--receipt" flags
                }
    -- @bundle-check@ takes the node settings and a report file and nothing
    -- else from the shared group: no wallet key, no vault, no witnesses.
    bundleCheckArgs bundle flags = do
        forM_ (commonFlagGroup <> extraValuedFlags <> ["--preview"]) $ \flag ->
            unless (flag `elem` bundleCheckTakes) $
                when (isJust (lookup flag flags)) $
                    Left
                        ( BadValue
                            flag
                            ( if flag == "--signing-key"
                                then
                                    "is not accepted by bundle-check: it takes no wallet key and no vault, it reads the chain and signs nothing"
                                else
                                    "is not accepted by bundle-check: it takes the bundle, the node settings and a receipt file"
                            )
                        )
        settings <- readProviderSettings MissingFlag BadValue flags
        pure
            BundleCheckArgs
                { bundleCheckBundlePath = bundle
                , bundleCheckProvider = settings
                , bundleCheckReceipt = optional "--receipt" flags
                }
    bundleCheckTakes =
        [ "--koios-url"
        , "--koios-token-file"
        , "--network-time"
        , "--network-magic"
        , "--receipt"
        ]
    required name flags = case lookup name flags of
        Just (Just v) -> Right v
        _ -> Left (MissingFlag name)
    optional name flags = case lookup name flags of
        Just (Just v) -> Just v
        _ -> Nothing

{- | The packaged entry point also refuses obsolete environment settings
before any token/key file is read or any provider effect is run.
-}
parseCommandWithEnvironment
    :: [(String, String)] -> [String] -> Either CLIError Command
parseCommandWithEnvironment environment args =
    refuseObsoleteEnvironment environment >> parseWith environment args

refuseObsoleteEnvironment :: [(String, String)] -> Either CLIError ()
refuseObsoleteEnvironment = refuseRetiredEnvironment (binaryRetiredEnvironment singularBinary)

{- | A whole command line: the command, and the tracing it asks for with
@--trace@, @--trace-to@ and @--trace-format@. Every command takes the three.
-}
parseInvocation
    :: [(String, String)]
    -> [String]
    -> Either CLIError (Command, TraceRequest)
parseInvocation = parseInvocationFrom . noSources

{- | The same over the settings the environment and the config file give: a
setting the command line leaves out is read from the environment, then from
the file. A file that cannot be used is refused for a command that runs, and
ignored for a request for help.
-}
parseInvocationFrom
    :: Sources
    -> [String]
    -> Either CLIError (Command, TraceRequest)
parseInvocationFrom sources =
    readInvocationFrom
        singularBinary
        (commandFrom (sourceEnvironment sources))
        ( \case
            Help _ -> True
            _ -> False
        )
        sources

-- | The settings the environment and the config file give for a command line.
loadInvocationSources :: [(String, String)] -> [String] -> IO Sources
loadInvocationSources = loadInvocationSourcesFor singularBinary

-- | The valued flags a whole command line carries.
invocationFlags :: [String]
invocationFlags = commonFlagGroup <> extraValuedFlags <> traceFlags

{- | The valued flags this binary owns beyond the common group: create pins
an application policy.
-}
extraValuedFlags :: [String]
extraValuedFlags = ["--application-policy"]

renderCLIError :: CLIError -> String
renderCLIError = renderCLIErrorFor "singular"

{- | A refusal said in a program's own name: the one sentence that names the
program says it, every other is the same as Singular's.
-}
renderCLIErrorFor :: String -> CLIError -> String
renderCLIErrorFor program = \case
    RemovedSetting "--wallet-skey" ->
        "--wallet-skey was removed: the payment key file is a setting of the wallet library, given as --signing-key FILE, as CWT_SIGNING_KEY, or in the wallet configuration file"
    RemovedSetting "SINGULAR_WALLET_SKEY" ->
        "SINGULAR_WALLET_SKEY was removed: the payment key file is a setting of the wallet library, given as --signing-key FILE, as CWT_SIGNING_KEY, or in the wallet configuration file"
    RemovedSetting name
        | name == "SINGULAR_NODE_SOCKET" || take 2 name == "--" ->
            name
                <> " was removed: singular uses Koios through --koios-url and optional --koios-token-file"
        | otherwise ->
            name
                <> " was removed: the network and the Koios provider come from the wallet settings, as --koios-url, --koios-token-file, --network-magic and --network-time, or CWT_KOIOS_URL, CWT_KOIOS_TOKEN_FILE, CWT_NETWORK_MAGIC and CWT_NETWORK_TIME, or the wallet configuration file"
    UnknownCommand ws ->
        "not a command "
            <> program
            <> " supports: "
            <> unwords ws
    MissingFlag name -> "missing " <> name
    BadValue name why -> name <> " " <> why
    KeyRefused KeyEmpty ->
        "--key is empty: a registry key is 1 to "
            <> show maxKeyBytes
            <> " bytes"
    KeyRefused KeyNotHex -> "--key-hex is not base16 bytes"
    KeyRefused (KeyTooLong n) ->
        "--key names "
            <> show n
            <> " bytes; a registry key is at most "
            <> show maxKeyBytes
            <> " bytes"
    UnsafeSettings why -> why
    SigningKeyNotAccepted ->
        "inspect takes no signing key: it reads, and never funds or submits"
    PreviewTakesNoKey ->
        "--preview takes no signing key: name the caller with --wallet-address; a preview reads, and never signs or submits"
    UnsupportedFlag flag command ->
        flag
            <> " is not accepted by `registry "
            <> command
            <> "`: only fold, reclaim and reject enforce it, and a constraint the command does not enforce is refused, never ignored"
    ConfigRefused why -> why

-- | The overview of the supported commands: the page `singular --help` prints.
usage :: String
usage = singularHelp singularVersion [] []

-- | The version the program was built as.
singularVersion :: Version
singularVersion = releaseVersion Paths.version

{- | What a refused command line adds below the refusal: the nearest command
when a word was mistyped, the usage of the command it was heading for and
where its help is.
-}
singularHint :: [String] -> [String]
singularHint = binaryHint singularBinary

{- | The same for a binary: the nearest command of its program, the usage of
the command the line was heading for and where its help is.
-}
binaryHint :: InvocationBinary -> [String] -> [String]
binaryHint binary line =
    hintLines
        (binaryProgram binary)
        (either (const line) rawWords (readLineFor binary line))

{- | What a refusal says below its line: for a missing standing setting, the
three ways to give it.
-}
refusalHint :: CLIError -> [String]
refusalHint = refusalHintFor (singularProgram singularVersion)

-- | The same over a composed program.
refusalHintFor :: Program -> CLIError -> [String]
refusalHintFor program = \case
    MissingFlag name -> missingHint program name
    _ -> []

{- | What a registry binary tells the shared invocation reader about itself: its program (the standing settings its commands declare, which the
environment and the file may give), the valued flags and the switches it reads, and the environment variables it has retired (each refused by name
as a removed setting).
-}
data InvocationBinary = InvocationBinary
    { binaryProgram :: Program
    , binaryValued :: [String]
    -- ^ every valued flag the binary reads, its tracing flags and its configuration file flag included
    , binarySwitches :: [String]
    , binaryRetiredEnvironment :: [String]
    }

-- | Singular's own binary, as the shared reader reads it.
singularBinary :: InvocationBinary
singularBinary = singularBinaryOver invocationFlags

-- | Singular's binary over an explicit group of valued flags.
singularBinaryOver :: [String] -> InvocationBinary
singularBinaryOver group =
    InvocationBinary
        { binaryProgram = singularProgram singularVersion
        , binaryValued = group <> ["--config", "--wallet-config"]
        , binarySwitches =
            commonSwitches
                <> ["--version", "--json", "--query-work", flagName saveStateToken]
        , binaryRetiredEnvironment = retiredEnvironment
        }

{- | Read a command line flat over the flags a binary accepts. The reading is the library's; what a flag means, and which command refuses it, is the
binary's command reading.
-}
readLineFor :: InvocationBinary -> [String] -> Either CLIError Raw
readLineFor binary line =
    either (Left . refused) Right $
        readLine
            Accepted
                { acceptedValued = binaryValued binary
                , acceptedEarly = []
                , acceptedSwitches = binarySwitches binary
                }
            line
  where
    program = binaryProgram binary
    refused refusal = case (refusal, unknownCommand) of
        (UnknownFlag _, Just word) -> UnknownCommand [shownWord word]
        _ -> refusalAs RemovedSetting BadValue (programName program) refusal
    -- a flag the program does not read, on a line whose first word is no
    -- command of it, is a line for a command it does not have: it is
    -- refused as that command, not as the flag
    unknownCommand = case wordsOf line of
        word : _ | word `notElem` map nodeName' (programNodes program) -> Just word
        _ -> Nothing
    wordsOf = \case
        [] -> []
        flag : rest
            | flag `elem` binaryValued binary -> wordsOf (drop 1 rest)
            | take 1 flag == "-" -> wordsOf rest
            | otherwise -> flag : rest
    nodeName' = \case
        Group name _ _ _ -> name
        Runs leaf -> leafName leaf

-- | The first retired environment variable a binary names that the environment has, refused by name as a removed setting.
refuseRetiredEnvironment
    :: [String] -> [(String, String)] -> Either CLIError ()
refuseRetiredEnvironment retired environment =
    forM_ retired $ \name ->
        when (isJust (lookup name environment)) $
            Left (RemovedSetting name)

{- | The shared invocation reader: a whole command line of a registry binary, in the order Singular's own binary reads it. The line is read over the
flags the binary accepts; the settings the environment and the file give are checked for a conflict with the line and added to it; the tracing
values are judged; a retired environment variable is refused by name; then the binary's own command reading decides what the line means. A file that
cannot be used is refused for a command that runs and ignored for a request for help.
-}
readInvocationFrom
    :: InvocationBinary
    -> (Raw -> Either CLIError a)
    -- ^ the binary's own command reading, over the line the sources filled and the tracing flags taken out
    -> (a -> Bool)
    -- ^ whether what it read is a request for help
    -> Sources
    -> [String]
    -> Either CLIError (a, TraceRequest)
readInvocationFrom binary decide isHelp sources args = do
    raw <- readLineFor binary args
    mapM_
        (Left . ConfigRefused)
        (sourceConflict program sources raw)
    let filled = applySources program sources raw
        (tracing, rest) =
            partition ((`elem` traceFlags) . fst) (rawFlags filled)
    request <-
        traceRequestFrom BadValue [(name, v) | (name, Just v) <- tracing]
    refuseRetiredEnvironment
        (binaryRetiredEnvironment binary)
        (sourceEnvironment sources)
    value <- case (decide filled{rawFlags = rest}, sourceConfig sources) of
        (Right asked, _) | isHelp asked -> Right asked
        (_, Left why) -> Left (ConfigRefused why)
        (result, Right _) -> result
    pure (value, request)
  where
    program = binaryProgram binary

{- | The settings the environment and the file give for a command line: the line is read first to find the file, and no file is loaded for a line that
is not read.
-}
loadInvocationSourcesFor
    :: InvocationBinary -> [(String, String)] -> [String] -> IO Sources
loadInvocationSourcesFor binary environment args =
    case readLineFor binary args of
        Right raw -> loadSharedSources (binaryProgram binary) environment raw
        Left _ -> pure (noSources environment)

{- | The settings the environment and the files give for a line that was read:
the program's own file, and the wallet library's shared settings, which its
own parser reads from the flags, the variables and the wallet configuration
file and which are said again as the variables of the shared settings.
-}
loadSharedSources
    :: Program -> [(String, String)] -> Raw -> IO Sources
loadSharedSources program environment raw = do
    sources <- loadSources program environment raw
    let path = fst (resolvePath program (rawWords raw))
    shared <-
        if takesSharedSettings program path
            then
                sharedEnvironment
                    (programName program)
                    environment
                    (rawFlags raw)
                    (takesSigner program path)
            else pure (Right [])
    pure $ case shared of
        Right said ->
            sources
                { sourceEnvironment =
                    said
                        <> filter
                            ((`notElem` map fst said) . fst)
                            (sourceEnvironment sources)
                }
        Left why -> sources{sourceConfig = Left why}

{- | The environment variables the program has retired, each refused by name
when set: the node socket, and every name the network and the Koios provider
were read from before the wallet library's shared settings took them over.
The shared settings are @CWT_KOIOS_URL@, @CWT_KOIOS_TOKEN_FILE@,
@CWT_NETWORK_MAGIC@ and @CWT_NETWORK_TIME@. The vault
and its passphrase moved the same way: @CWT_SIGNING_KEY_VAULT@ and
@CWT_PASSPHRASE@.
-}
retiredEnvironment :: [String]
retiredEnvironment =
    [ "SINGULAR_NODE_SOCKET"
    , "SINGULAR_KOIOS_URL"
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

{- | The retired settings that are still set, for a command line that is not
read by the program's own reader: the retired variables of the environment
and the retired keys of @singular.json@, or of the file the variable
@SINGULAR_CONFIG@ names, each refused by name. The wallet commands are read by
the wallet library, and the refusal applies to every command of the program.
-}
refuseRetiredSettings
    :: [(String, String)] -> IO (Either CLIError ())
refuseRetiredSettings environment =
    case refuseRetiredEnvironment retiredEnvironment environment of
        Left refused -> pure (Left refused)
        Right () -> do
            sources <-
                loadSources
                    (singularProgram singularVersion)
                    environment
                    (Raw [] [])
            -- a file that cannot be read cannot be trusted to hold no retired
            -- key: it is refused whole
            pure $ case sourceConfig sources of
                Left why -> Left (ConfigRefused why)
                Right _ -> Right ()

{- | Whether a command reads the shared settings of the wallet library: it
declares one of the flags they own.
-}
takesSigner :: Program -> [String] -> Bool
takesSigner program path = case leafAt program path of
    Just leaf ->
        any
            ((== "--signing-key-vault") . flagName)
            (shapeFlags (leafShape leaf))
    Nothing -> False

takesSharedSettings :: Program -> [String] -> Bool
takesSharedSettings program path = case leafAt program path of
    Just leaf ->
        any
            ((`elem` sharedFlags) . flagName)
            (shapeFlags (leafShape leaf))
    Nothing -> False
