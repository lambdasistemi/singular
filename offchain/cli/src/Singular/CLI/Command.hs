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
    , StateFoldArgs (..)
    , WalletArgs (..)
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
    , maxKeyBytes
    , keyFlags

      -- * The wallet verbs
    , walletCreateCommand
    , walletCreateCommandFor
    , walletAddressCommand
    , walletAddressCommandFor
    , SignArgs (..)
    , walletSignCommand
    , walletSignCommandFor

      -- * Submitting a signed bundle
    , SubmitArgs (..)

      -- * Checking an unsigned bundle
    , BundleCheckArgs (..)
    ) where

import Cardano.Crypto.DSIGN (Ed25519DSIGN, SignKeyDSIGN)
import Cardano.Ledger.TxIn (TxIn)
import Control.Monad (forM_, unless, when)
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS (length)
import Data.ByteString.Base16 qualified as B16 (decode)
import Data.ByteString.Short qualified as SBS
    ( ShortByteString
    , toShort
    )
import Data.List (partition)
import Data.Maybe (isJust)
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
    , Program (programName)
    , Raw (..)
    , helpText
    , hintLines
    , identityLine
    , readLine
    , refusalAs
    , resolvePath
    )
import Singular.CLI.Passphrase
    ( Confirmation (..)
    , namedSource
    , readPassphrase
    , renderPassphraseRefusal
    , sourceFor
    )
import Singular.CLI.Sign (signBundleFor)
import Singular.CLI.Sources
    ( Sources (sourceConfig, sourceEnvironment)
    , applySources
    , loadSources
    , missingHint
    , noSources
    , sourceConflict
    )
import Singular.CLI.Trace (TraceRequest (..))
import Singular.CLI.Vault
    ( VaultRefusal (..)
    , createVaultFile
    , freshSignKey
    , openVault
    , readVaultFile
    , renderVaultRefusal
    , sealVault
    , vaultPathTaken
    , vaultWorkFactor
    )
import Singular.CLI.Version (releaseVersion)
import Singular.Registry.Deployment (parseOutRef)
import Singular.Registry.LedgerProvider (Asset)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , walletFromSignKey
    )
import System.Exit (ExitCode (..))
import System.IO (hPutStrLn, stderr)
import Text.Read (readMaybe)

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

{- | @wallet create@ and @wallet address@: the vault path, the network
the address is built for, and the passphrase source — the terminal,
absent, or the inherited descriptor named. No flag takes the
passphrase itself.
-}
data WalletArgs = WalletArgs
    { walletVaultPath :: FilePath
    -- ^ The encrypted vault file, created by @wallet create@ alone
    , walletNetworkMagic :: Word32
    -- ^ The network the address is built for
    , walletPassphraseFd :: Maybe Int
    -- ^ @--passphrase-fd N@: the inherited descriptor read for the passphrase
    }
    deriving stock (Eq, Show)

{- | @wallet sign@: the vault, the bundle file, the passphrase source
and the output directory the witness files go to. The network is not
named here: a bundle carries its own network magic, and the vault's
address is derived for it.
-}
data SignArgs = SignArgs
    { signVaultPath :: FilePath
    -- ^ The encrypted vault file the key is opened from
    , signBundlePath :: FilePath
    -- ^ The bundle of unsigned transactions, the command's one argument
    , signPassphraseFd :: Maybe Int
    -- ^ @--passphrase-fd N@: the inherited descriptor read for the passphrase
    , signOutputDir :: Maybe FilePath
    {- ^ @--out DIR@: where the witness files go; the bundle's directory
    when not named
    -}
    }
    deriving stock (Eq, Show)

{- | @submit@: the witness files, the bundle, the node settings and the
receipt file. A directory among the witness paths stands for the
@.witness@ files it holds. No wallet key and no vault: the witnesses
carry every signature the bundle needs.
-}
data SubmitArgs = SubmitArgs
    { submitBundlePath :: FilePath
    -- ^ The bundle of unsigned transactions, the command's one argument
    , submitWitnessPaths :: [FilePath]
    -- ^ @--witnesses@, repeated: witness files or directories, in order
    , submitProvider :: ProviderSettings
    -- ^ The node settings, read exactly as the registry commands read them
    , submitReceipt :: Maybe FilePath
    -- ^ @--receipt FILE@: also write the receipt here
    }
    deriving stock (Eq, Show)

-- | @bundle-check@: the unsigned bundle, the chain settings read as @submit@ reads them, and the file the report is also written to. No key, no vault: it reads and sends nothing.
data BundleCheckArgs = BundleCheckArgs
    { bundleCheckBundlePath :: FilePath
    -- ^ The bundle of unsigned transactions, the command's one argument
    , bundleCheckProvider :: ProviderSettings
    -- ^ The node settings, read exactly as @submit@ reads them
    , bundleCheckReceipt :: Maybe FilePath
    -- ^ @--report FILE@: also write the report here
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
    | WalletCreate WalletArgs
    | WalletAddress WalletArgs
    | WalletSign SignArgs
    | SubmitBundle SubmitArgs
    | BundleCheck BundleCheckArgs
    deriving stock (Eq, Show, Generic)

-- | Why a command line was refused before anything ran.
data CLIError
    = UnknownCommand [String]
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

{- | What a command line read flat asks for. The switches and the repeated
@--witnesses@ are taken out of the flags, which keep their first occurrence
first, as the commands read them.
-}
commandFrom :: [(String, String)] -> Raw -> Either CLIError Command
commandFrom = commandOver (singularProgram singularVersion)

{- | The same over a composed program: the help pages, the version line and the
command a word names are the program's own declarations.
-}
commandOver
    :: Program -> [(String, String)] -> Raw -> Either CLIError Command
commandOver program environment (Raw ws allFlags) = do
    let witnesses = [v | ("--witnesses", Just v) <- allFlags]
        flags =
            [ flag
            | flag@(name, _) <- allFlags
            , name `notElem` ["--witnesses", "--version", "--config"]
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
                            (identityLine program environment <> "\n")
                        )
                else
                    refuseReadSwitches ws flags
                        >> refuseWindows ws flags
                        >> refuseSaveStateToken ws flags
                        >> refuseWitnesses ws witnesses
                        >> refuseReport ws flags
                        >> refuseWalletSettings ws flags
                        >> case ws of
                            [] -> Right askedFor
                            ["wallet"] -> Right askedFor
                            ["wallet", "create"] ->
                                refuseWalletCommandSettings "wallet create" flags
                                    >> (WalletCreate <$> walletArgs flags)
                            ["wallet", "address"] ->
                                refuseWalletCommandSettings "wallet address" flags
                                    >> (WalletAddress <$> walletArgs flags)
                            ["wallet", "sign", bundle] ->
                                refuseWalletCommandSettings "wallet sign" flags
                                    >> (WalletSign <$> signArgs bundle flags)
                            ["wallet", "sign"] ->
                                Left (MissingFlag "BUNDLE")
                            ["submit", bundle] ->
                                SubmitBundle <$> submitArgs bundle witnesses flags
                            ["submit"] ->
                                Left (MissingFlag "BUNDLE")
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
                            _ -> Left (UnknownCommand ws)
  where
    refuseReadSwitches words' flags =
        unless (words' == ["registry", "inspect"]) $
            forM_ ["--json", "--query-work"] $ \flag ->
                when (isJust (lookup flag flags)) $
                    Left (BadValue flag "is an inspect flag")
    -- @--witnesses@ names what @submit@ sends; any other command refuses
    -- it by name rather than ignore it.
    refuseWitnesses words' witnesses =
        when (not (null witnesses) && take 1 words' /= ["submit"]) $
            Left
                ( BadValue
                    "--witnesses"
                    "is a submit flag: only submit reads witness files"
                )
    -- @--report@ names where @bundle-check@ also writes its report; any
    -- other command refuses it by name rather than ignore it.
    refuseReport words' flags =
        when
            (isJust (lookup "--report" flags) && take 1 words' /= ["bundle-check"]) $
            Left
                ( BadValue
                    "--report"
                    "is a bundle-check flag: only bundle-check writes a report"
                )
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
        unless (take 1 words' == ["wallet"]) $ do
            when (isJust (lookup "--out" flags)) $
                Left
                    ( BadValue
                        "--out"
                        "is a wallet flag: only singular wallet commands read it"
                    )
            unless (words' `elem` registryWrites) $
                forM_ ["--vault", "--passphrase-fd"] $ \flag ->
                    when (isJust (lookup flag flags)) $
                        Left
                            ( BadValue
                                flag
                                "is a signer flag: only the wallet commands and the registry writes read it"
                            )
    registryWrites = [["registry", "create"]]
    -- A wallet command takes its own flags and nothing else from
    -- the shared group: every other setting is refused by name rather
    -- than ignored.
    refuseWalletCommandSettings command flags =
        forM_ (commonFlagGroup <> extraValuedFlags) $ \flag ->
            unless (flag `elem` allowed) $
                when (isJust (lookup flag flags)) $
                    Left
                        ( BadValue
                            flag
                            ( "is not accepted by "
                                <> command
                                <> ": "
                                <> taken
                            )
                        )
      where
        (allowed, taken)
            | command == "wallet sign" =
                ( ["--vault", "--passphrase-fd", "--out"]
                , "the network comes from the bundle; it takes the vault, the passphrase descriptor, the output directory and the bundle file"
                )
            | otherwise =
                ( ["--network-magic", "--vault", "--passphrase-fd"]
                , "a wallet command takes only its vault, network magic and passphrase descriptor"
                )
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
        , "--vault"
        , "--passphrase-fd"
        , "--wallet-address"
        , "--bundle"
        , "--wallet-skey"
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
    walletArgs flags = do
        vault <- required "--vault" flags
        magicText <- required "--network-magic" flags
        magic <-
            maybe (Left (BadValue "--network-magic" "not a number")) Right $
                readMaybe magicText
        fd <- case optional "--passphrase-fd" flags of
            Nothing -> Right Nothing
            Just spelling -> case readMaybe spelling of
                Just n | n >= 0 -> Right (Just n)
                _ -> Left (BadValue "--passphrase-fd" "not a descriptor number")
        pure
            WalletArgs
                { walletVaultPath = vault
                , walletNetworkMagic = magic
                , walletPassphraseFd = fd
                }
    signArgs bundle flags = do
        vault <- required "--vault" flags
        fd <- case optional "--passphrase-fd" flags of
            Nothing -> Right Nothing
            Just spelling -> case readMaybe spelling of
                Just n | n >= 0 -> Right (Just n)
                _ -> Left (BadValue "--passphrase-fd" "not a descriptor number")
        pure
            SignArgs
                { signVaultPath = vault
                , signBundlePath = bundle
                , signPassphraseFd = fd
                , signOutputDir = optional "--out" flags
                }
    -- @submit@ takes the node settings and a receipt file and nothing
    -- else from the shared group: no wallet key, no registry setting,
    -- each refused by name rather than ignored.
    submitArgs bundle witnesses flags = do
        forM_ (commonFlagGroup <> extraValuedFlags <> ["--preview"]) $ \flag ->
            unless (flag `elem` submitTakes) $
                when (isJust (lookup flag flags)) $
                    Left
                        ( BadValue
                            flag
                            ( if flag == "--wallet-skey"
                                then
                                    "is not accepted by submit: it takes no wallet key and no vault, the witnesses carry every signature"
                                else
                                    "is not accepted by submit: it takes the witnesses, the bundle, the node settings and a receipt file"
                            )
                        )
        when (null witnesses) $ Left (MissingFlag "--witnesses")
        settings <- readProviderSettings MissingFlag BadValue flags
        when (providerMagic settings == 764824073) $
            Left (UnsafeSettings "mainnet is not supported")
        pure
            SubmitArgs
                { submitBundlePath = bundle
                , submitWitnessPaths = witnesses
                , submitProvider = settings
                , submitReceipt = optional "--receipt" flags
                }
    submitTakes =
        [ "--koios-url"
        , "--koios-token-file"
        , "--network-time"
        , "--network-magic"
        , "--receipt"
        ]
    -- @bundle-check@ takes the node settings and a report file and nothing
    -- else from the shared group: no wallet key, no vault, no witnesses.
    bundleCheckArgs bundle flags = do
        forM_ (commonFlagGroup <> extraValuedFlags <> ["--preview"]) $ \flag ->
            unless (flag `elem` bundleCheckTakes) $
                when (isJust (lookup flag flags)) $
                    Left
                        ( BadValue
                            flag
                            ( if flag == "--wallet-skey"
                                then
                                    "is not accepted by bundle-check: it takes no wallet key and no vault, it reads the chain and signs nothing"
                                else
                                    "is not accepted by bundle-check: it takes the bundle, the node settings and a report file"
                            )
                        )
        settings <- readProviderSettings MissingFlag BadValue flags
        pure
            BundleCheckArgs
                { bundleCheckBundlePath = bundle
                , bundleCheckProvider = settings
                , bundleCheckReceipt = optional "--report" flags
                }
    bundleCheckTakes =
        [ "--koios-url"
        , "--koios-token-file"
        , "--network-time"
        , "--network-magic"
        , "--report"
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
an application policy, the wallet commands name an output directory and
@bundle-check@ names a report file.
-}
extraValuedFlags :: [String]
extraValuedFlags = ["--application-policy", "--out", "--report"]

renderCLIError :: CLIError -> String
renderCLIError = renderCLIErrorFor "singular"

{- | A refusal said in a program's own name: the one sentence that names the
program says it, every other is the same as Singular's.
-}
renderCLIErrorFor :: String -> CLIError -> String
renderCLIErrorFor program = \case
    RemovedSetting name ->
        name
            <> " was removed: singular uses Koios through --koios-url and optional --koios-token-file"
    UnknownCommand ws ->
        "not a command " <> program <> " supports: " <> unwords ws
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

-- * The wallet verbs

-- | The enterprise address of a key on a network, as one printed line.
addressOf :: Word32 -> SignKeyDSIGN Ed25519DSIGN -> String
addressOf magic key =
    bech32Address (walletAddr (walletFromSignKey magic key))

{- | @wallet create@: draw a fresh signing key, seal it into a new
vault with the passphrase asked twice (echo off on a terminal, one
line from a descriptor, or the variable on a development network), and
print the key's enterprise address on one standard output line. Every
refusal names its cause on standard error, prints nothing on standard
output, and removes any file this run made.
-}
walletCreateCommand :: WalletArgs -> IO ExitCode
walletCreateCommand = walletCreateCommandFor "singular"

-- | 'walletCreateCommand' in a program of this name: a refusal's line starts with it.
walletCreateCommandFor :: String -> WalletArgs -> IO ExitCode
walletCreateCommandFor program WalletArgs{..} =
    vaultPathTaken walletVaultPath >>= \case
        True ->
            walletRefused
                program
                (renderVaultRefusal (VaultPathExists walletVaultPath))
        False ->
            sourceFor walletNetworkMagic walletPassphraseFd >>= \case
                Left refusal -> walletRefused program (renderPassphraseRefusal refusal)
                Right source ->
                    readPassphrase AskTwice source >>= \case
                        Left refusal -> walletRefused program (renderPassphraseRefusal refusal)
                        Right passphrase -> do
                            key <- freshSignKey
                            sealed <- sealVault vaultWorkFactor passphrase key
                            case sealed of
                                Left refusal -> walletRefused program (renderVaultRefusal refusal)
                                Right bytes ->
                                    createVaultFile walletVaultPath bytes >>= \case
                                        Left refusal -> walletRefused program (renderVaultRefusal refusal)
                                        Right () -> do
                                            putStrLn (addressOf walletNetworkMagic key)
                                            pure ExitSuccess

{- | @wallet address@: open the vault with the passphrase asked once,
and print exactly the address @wallet create@ printed for the same
network.
-}
walletAddressCommand :: WalletArgs -> IO ExitCode
walletAddressCommand = walletAddressCommandFor "singular"

-- | 'walletAddressCommand' in a program of this name.
walletAddressCommandFor :: String -> WalletArgs -> IO ExitCode
walletAddressCommandFor program WalletArgs{..} =
    sourceFor walletNetworkMagic walletPassphraseFd >>= \case
        Left refusal -> walletRefused program (renderPassphraseRefusal refusal)
        Right source ->
            readVaultFile walletVaultPath >>= \case
                Left refusal -> walletRefused program (renderVaultRefusal refusal)
                Right bytes ->
                    readPassphrase AskOnce source >>= \case
                        Left refusal -> walletRefused program (renderPassphraseRefusal refusal)
                        Right passphrase -> case openVault passphrase bytes of
                            Left _ ->
                                walletRefused
                                    program
                                    ( "cannot open vault "
                                        <> walletVaultPath
                                        <> ": wrong passphrase, corrupt file, or not a singular vault"
                                    )
                            Right key -> do
                                putStrLn (addressOf walletNetworkMagic key)
                                pure ExitSuccess

{- | @wallet sign@: witness a bundle of unsigned transactions from the
vault, offline — one witness file per transaction, named by its
identity and created exclusively. See "Singular.CLI.Sign".
-}
walletSignCommand :: SignArgs -> IO ExitCode
walletSignCommand = walletSignCommandFor "singular"

-- | 'walletSignCommand' in a program of this name.
walletSignCommandFor :: String -> SignArgs -> IO ExitCode
walletSignCommandFor program SignArgs{..} = do
    source <- namedSource signPassphraseFd
    signBundleFor
        program
        signBundlePath
        signVaultPath
        source
        signOutputDir

{- | One line on standard error naming the cause, nothing on standard
output, exit 1. No refusal names the passphrase or the key.
-}
walletRefused :: String -> String -> IO ExitCode
walletRefused program line = do
    hPutStrLn stderr (program <> ": " <> line)
    pure (ExitFailure 1)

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
        , binaryValued = group <> ["--witnesses", "--config"]
        , binarySwitches =
            commonSwitches
                <> ["--version", "--json", "--query-work", flagName saveStateToken]
        , binaryRetiredEnvironment = ["SINGULAR_NODE_SOCKET"]
        }

{- | Read a command line flat over the flags a binary accepts. The reading is the library's; what a flag means, and which command refuses it, is the
binary's command reading.
-}
readLineFor :: InvocationBinary -> [String] -> Either CLIError Raw
readLineFor binary =
    first
        (refusalAs RemovedSetting BadValue (programName (binaryProgram binary)))
        . readLine
            Accepted
                { acceptedValued = binaryValued binary
                , acceptedEarly = []
                , acceptedSwitches = binarySwitches binary
                }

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
        Right raw -> loadSources (binaryProgram binary) environment raw
        Left _ -> pure (noSources environment)
