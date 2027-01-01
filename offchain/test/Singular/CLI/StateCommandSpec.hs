{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.StateCommandSpec
Description : As the creator of a registry I create it with one command, and an interrupted command keeps its transaction
License     : Apache-2.0

As the owner of an application I run @singular registry create@ with the policy of
my application and a wallet of mine. The first registry of the application
publishes the state script as a reference script and creates the registry's
state in a second transaction; a later registry finds the live copy and
creates in one. The command prints the registry it made and the transactions it
sent.

If the node's answer is lost, or I cancel the command, the transaction it
prepared keeps its identity in the journal, the next command observes it once
when the chain holds it, and nothing is sent again on its own.

The rows run the packaged command line through the in-process rig: a chain
fixture applies what is submitted, and the validators are accept-all programs,
so what is established here is what the command builds, sends and records; that
the compiled validators accept it is the builders' own rows and the devnet
journey.
-}
module Singular.CLI.StateCommandSpec (spec) where

import Cardano.Crypto.Hash (Blake2b_256, hashToBytes, hashWith)
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.PParams (ppMaxTxExUnitsL, ppMaxTxSizeL)
import Cardano.Ledger.Api.Tx
    ( bodyTxL
    , isValidTxL
    , mkBasicTx
    , txIdTx
    , witsTxL
    )
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , feeTxBodyL
    , inputsTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    , referenceInputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( addrTxOutL
    , coinTxOutL
    , mkBasicTxOut
    , referenceScriptTxOutL
    , valueTxOutL
    )
import Cardano.Ledger.Api.Tx.Wits (scriptTxWitsL)
import Cardano.Ledger.BaseTypes
    ( Inject (..)
    , Network (Testnet)
    , StrictMaybe (..)
    , TxIx (..)
    )
import Cardano.Ledger.Binary (decCBOR, decodeFullAnnotator)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (eraProtVerHigh, extractHash, hashScript)
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.Plutus.ExUnits (ExUnits (..))
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Ledger.Val ((<->))
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , Producer (..)
    , decodeBundle
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( TextEnvelope (..)
    , decodeTransactionEnvelope
    )
import Control.Concurrent
    ( MVar
    , ThreadId
    , myThreadId
    , newEmptyMVar
    , putMVar
    , readMVar
    , takeMVar
    , threadDelay
    )
import Control.Concurrent.Async (async, cancel, race, waitCatch)
import Control.Exception
    ( AsyncException (..)
    , ExceptionWithContext (..)
    , IOException
    , SomeException
    , annotateIO
    , bracket
    , fromException
    , throw
    , throwIO
    , throwTo
    , try
    , tryWithContext
    )
import Control.Exception.Context (getExceptionAnnotations)
import Control.Monad (forM, forM_, void, when, (>=>))
import Control.Tracer (Tracer (..), nullTracer)
import Crypto.Hash qualified as Hash (Digest, SHA256, hash)
import Data.Aeson qualified as Aeson
    ( Key
    , KeyValue ((.=))
    , Value (Array, Bool, Null, Number, Object, String)
    , decodeStrict
    , encode
    , object
    , toJSON
    )
import Data.Aeson.KeyMap qualified as KeyMap (insert, lookup)
import Data.Bifunctor qualified as Bifunctor (first)
import Data.ByteArray.Encoding qualified as Encoding
    ( Base (Base64)
    , convertToBase
    )
import Data.ByteString qualified as BS
    ( ByteString
    , appendFile
    , breakSubstring
    , concat
    , drop
    , hGetSome
    , isInfixOf
    , isPrefixOf
    , null
    , readFile
    , replicate
    , split
    , takeWhile
    , writeFile
    )
import Data.ByteString.Base16 qualified as B16 (decode, encode)
import Data.ByteString.Lazy qualified as LBS (fromStrict, toStrict)
import Data.ByteString.Short qualified as SBS (fromShort)
import Data.Char (isDigit)
import Data.Either (isLeft)
import Data.Foldable (toList)
import Data.IORef
    ( IORef
    , modifyIORef'
    , newIORef
    , readIORef
    , writeIORef
    )
import Data.List (find, isInfixOf, isPrefixOf, sort)
import Data.Map.Strict qualified as Map
    ( delete
    , elems
    , empty
    , fromList
    , insert
    , keys
    , lookup
    , member
    , singleton
    , toList
    , union
    )
import Data.Maybe (fromJust, fromMaybe, isJust, mapMaybe)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
    ( breakOn
    , count
    , drop
    , dropWhileEnd
    , intercalate
    , isInfixOf
    , isPrefixOf
    , isSuffixOf
    , length
    , lines
    , map
    , null
    , pack
    , replace
    , replicate
    , splitOn
    , stripPrefix
    , stripSuffix
    , unlines
    , unpack
    )
import Data.Text.Encoding qualified as TE (decodeUtf8, encodeUtf8)
import Data.Text.IO qualified as TIO
import Data.Version (makeVersion)
import Lens.Micro ((%~), (&), (.~), (^.))
import Lockness.Submit qualified as L
import Network.HTTP.Types (status500)
import Network.Wai (rawPathInfo, responseLBS)
import Network.Wai.Handler.Warp (testWithApplication)
import Singular.CLI (runHosted)
import Singular.CLI.Command
    ( CLIError (..)
    , Command (..)
    , StateCreateArgs (..)
    , WriteSettings (..)
    , parseCommand
    )
import Singular.CLI.CommandRunSpec
    ( Rig (..)
    , Run (..)
    , capabilities
    , captured
    , commandLine
    , elementsAt
    , envOf
    , evidenceOf
    , externalArgs
    , factRecordingEnv
    , outcomeOf
    , policyArgs
    , readWallet
    , runVia
    , runViaHost
    , shouldCarryEvidence
    , standInHost
    , standInScript
    , submissionsOf
    , textAt
    , valueAt
    , withRigOf
    )
import Singular.CLI.Failure (CommandFailure (..), OfACreation (..))
import Singular.CLI.Finish (finish)
import Singular.CLI.FlagGroup (OpenedVault (..), Signer (..))
import Singular.CLI.Inspect (Inspection (..), neutralInspection)
import Singular.CLI.ManagedState (managedDir, walletPartition)
import Singular.CLI.Options (Leaf (..), Shape (..))
import Singular.CLI.Packaged
    ( AppCommand (..)
    , AppGroup (..)
    , Packaged (..)
    , neutralPackaged
    )
import Singular.CLI.Promise (Promise (..))
import Singular.CLI.Receipt
    ( JournalEntry (..)
    , OutcomeClass (..)
    , bodiesDir
    , exitCodeOf
    , journalPath
    , readJournal
    )
import Singular.CLI.Registry (registryFields)
import Singular.CLI.RelaySpec (relayAnswer, validationAnswer)
import Singular.CLI.Root (runSingularVia)
import Singular.CLI.Session
    ( Env (..)
    , serviceEnv
    , txIdHex
    , withOpenedSigner
    , withTerminalNotice
    , withWrite
    )
import Singular.CLI.State (Host (..), neutralHost, runStateCreate)
import Singular.CLI.Steps (observeOutput, sendStep)
import Singular.CLI.Stop (creationSeeds)
import Singular.CLI.Trace (renderJsonLine)
import Singular.CLI.Trace qualified as Trace
import Singular.Provider.Lockness (locknessLedgerProvider)
import Singular.Reader qualified as R
import Singular.Registry.Blueprint (loadBlueprint)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Confirmation
    ( ConfirmationRuntime (..)
    , confirmTransaction
    , newIOConfirmationRuntime
    )
import Singular.Registry.Deployment (parseOutRef, renderOutRef)
import Singular.Registry.Evidence
    ( Evidenced (..)
    , NoWitness
    , SessionBinding (Unbound)
    , SessionId (SessionId)
    , unverifiedVerifier
    )
import Singular.Registry.Ledger (ConwayEra, Root (..), TxOut)
import Singular.Registry.LedgerProvider
    ( OutputQuery (..)
    , ReadFailure (..)
    , Session
    , WithheldText (..)
    )
import Singular.Registry.LedgerProvider qualified as Cage
    ( LedgerProvider (acquire, submitTx)
    , Session (outputs, protocolParameters)
    , SubmitResult
        ( SubmitAccepted
        , SubmitFailed
        , SubmitUncertain
        , SubmitWrongNetwork
        )
    , TipObservation (observedSlot)
    )
import Singular.Registry.LedgerProvider qualified as LP
    ( Network (Network)
    )
import Singular.Registry.LocknessKoios (withLocknessKoios)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.RawChainFixture
    ( ChainFacts (csPParams, csUTxO)
    , RawChain
    , advanceChain
    , chainNow
    , fundOutputs
    , jumpChainTo
    , newRawChain
    , rawChainProvider
    , recordTransaction
    )
import Singular.Registry.ServiceEvidence (serviceSource)
import Singular.Registry.SessionEvidence
    ( FactRecord (..)
    , observeProvider
    )
import Singular.Registry.SessionIO qualified as SessionIO
    ( tip
    , withLatest
    )
import Singular.Registry.Signing (SignedTx, signedTx)
import Singular.Registry.SyntheticLedger (unitProgram)
import Singular.Registry.TimeSource (networkDataFile)
import Singular.Registry.TrieState
    ( RegistryIdentity (..)
    , StatePolicyId (..)
    )
import Singular.Registry.TxBuilder.Internal
    ( addrFromKeyHashBytes
    , computeScriptHash
    , emptyRoot
    , scriptFromBytes
    , scriptHashBytes
    )
import Singular.Registry.TxBuilder.Publication (selectFunding)
import Singular.Registry.WaitTypes (WaitFailure (..), WaitStage (..))
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , parseSignKey
    , walletFromSignKey
    )
import Singular.State.Assemble (inlineDatumOf, readOutputs)
import Singular.State.Preimage (locatorTokenName, stateTokenName)
import Singular.State.Records (stateDatum)
import Singular.State.Script
    ( ScriptSource (..)
    , StateScript (..)
    , stateAddress
    , statePolicy
    , stateScriptFromBlueprint
    )
import Singular.State.StateWorld (hourPastTip, validityOf)
import Singular.Testing.FakeService
    ( Scene
    , Seen (..)
    , replayFixtures
    , respond
    , withFakeService
    )
import Singular.Testing.Recorded (loadFixtureSet)
import System.Directory
    ( createDirectory
    , createDirectoryIfMissing
    , doesDirectoryExist
    , doesFileExist
    , getPermissions
    , listDirectory
    , renameFile
    , setOwnerReadable
    , setPermissions
    )
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO
    ( IOMode (WriteMode)
    , hClose
    , hFlush
    , openFile
    , stderr
    , stdout
    )
import System.Posix.IO
    ( OpenFileFlags (..)
    , OpenMode (WriteOnly)
    , closeFd
    , defaultFileFlags
    , dup
    , dupTo
    , fdToHandle
    , openFd
    , stdError
    , stdOutput
    )
import System.Posix.Terminal (openPseudoTerminal)
import System.Timeout (timeout)
import Test.Hspec
    ( Expectation
    , Spec
    , anyErrorCall
    , describe
    , expectationFailure
    , it
    , shouldBe
    , shouldContain
    , shouldNotBe
    , shouldNotContain
    , shouldNotSatisfy
    , shouldReturn
    , shouldSatisfy
    , shouldThrow
    )

spec :: Spec
spec = describe "singular registry create" $ do
    parserRows
    creationRows
    interruptionRows
    evidenceRows
    stagedRefusalRows
    vaultNoticeRows
    costRows
    unsettledRows
    vaultStopRows

-- ---------------------------------------------------------
-- The command line
-- ---------------------------------------------------------

-- | The settings every row of the parser gives.
node :: [String]
node =
    [ "--blueprint"
    , "plutus.json"
    , "--koios-url"
    , "http://koios.example"
    , "--network-magic"
    , "42"
    ]

keyFile :: [String]
keyFile = ["--signing-key", "alice.skey"]

vaultFile :: [String]
vaultFile = ["--signing-key-vault", "alice.vault"]

stateCreate :: [String] -> [String]
stateCreate rest = ["registry", "create"] <> node <> policyArgs <> rest

-- | The constructor a command line is read as, or why it is refused.
reading :: [String] -> Either CLIError String
reading = fmap (concat . take 1 . words . show) . parseCommand

{- | What a refusal is about: its kind and the flag it names, so that two
commands refuse one mistake alike whatever their sentences say.
-}
aboutRefusal :: Either CLIError a -> Maybe (String, String)
aboutRefusal = \case
    Right _ -> Nothing
    Left e -> Just $ case e of
        MissingFlag flag -> ("missing", flag)
        BadValue flag _ -> ("bad value", flag)
        UnsupportedFlag flag _ -> ("unsupported", flag)
        UnsafeSettings _ -> ("unsafe settings", "")
        other -> (concat (take 1 (words (show other))), "")

parserRows :: Spec
parserRows = describe "the command line" $ do
    it "reads a line with the policy of the application and one signer" $ do
        reading (stateCreate keyFile) `shouldBe` Right "StateCreate"
        reading (stateCreate vaultFile) `shouldBe` Right "StateCreate"
        reading
            ( stateCreate
                ["--wallet-address", aWalletAddress, "--bundle", "run.bundle"]
            )
            `shouldBe` Right "StateCreate"
    it
        "takes the seed to spend, and a seed that is no output reference is refused"
        $ do
            reading
                (stateCreate (keyFile <> ["--seed", replicate 64 'a' <> "#1"]))
                `shouldBe` Right "StateCreate"
            aboutRefusal (reading (stateCreate (keyFile <> ["--seed", "alice"])))
                `shouldBe` Just ("bad value", "--seed")
    it
        "names the policy of the application when it is missing or is no 28-byte hash"
        $ do
            aboutRefusal (reading (["registry", "create"] <> node <> keyFile))
                `shouldBe` Just ("missing", "--application-policy")
            aboutRefusal
                ( reading
                    ( ["registry", "create"]
                        <> node
                        <> ["--application-policy", "abcd"]
                        <> keyFile
                    )
                )
                `shouldBe` Just ("bad value", "--application-policy")
    it "names the blueprint when it is missing" $
        aboutRefusal
            ( reading
                ( ["registry", "create"]
                    <> [ "--koios-url"
                       , "http://koios.example"
                       , "--network-magic"
                       , "42"
                       ]
                    <> policyArgs
                    <> keyFile
                )
            )
            `shouldBe` Just ("missing", "--blueprint")
    it "refuses two signers, naming the conflicting vault" $
        aboutRefusal (reading (stateCreate (keyFile <> vaultFile)))
            `shouldBe` Just ("bad value", "--signing-key-vault")
    it "refuses a setting the command does not take, naming it"
        $ forM_
            [ (["--fund-input", replicate 64 'b' <> "#0"], "--fund-input")
            , (["--max-outlay", "5000000"], "--max-outlay")
            , (["--process-time", "600000"], "--process-time")
            , (["--retract-time", "300000"], "--retract-time")
            , (["--preview"], "--preview")
            ,
                ( ["--state-token", replicate 56 'a' <> "." <> replicate 64 'b']
                , "--state-token"
                )
            , (["--registry", "singular_devnet1xyz"], "--registry")
            ]
        $ \(setting, flag) ->
            fmap snd (aboutRefusal (reading (stateCreate (keyFile <> setting))))
                `shouldBe` Just flag
    it "refuses the retired state group and command" $
        map
            (fmap fst . aboutRefusal . reading)
            [["state"], ["state", "create"]]
            `shouldBe` replicate 2 (Just "UnknownCommand")
    it
        "is a group of the program: the group page, and no command of another group"
        $ do
            reading ["registry"] `shouldBe` Right "Help"
            reading ["registry", "create", "--help"] `shouldBe` Right "Help"
            aboutRefusal (reading ["fold"])
                `shouldBe` Just ("UnknownCommand", "")

-- ---------------------------------------------------------
-- The rig
-- ---------------------------------------------------------

{- | The validator of the registry the commands name, as an accept-all program:
the state validator takes its context alone. The
commands of the registry read no other validator of the blueprint.
-}
stateBlueprint :: Aeson.Value
stateBlueprint =
    Aeson.object
        [ "preamble"
            Aeson..= Aeson.object
                [ "title" Aeson..= ("synthetic" :: Text)
                , "plutusVersion" Aeson..= ("v3" :: Text)
                ]
        , "validators"
            Aeson..= [validator "singular_state.singular_state.spend" 1]
        , "definitions" Aeson..= Aeson.object []
        ]
  where
    validator :: Text -> Int -> Aeson.Value
    validator title arity =
        let code = unitProgram arity
        in  Aeson.object
                [ "title" Aeson..= title
                , "redeemer"
                    Aeson..= Aeson.object ["schema" Aeson..= Aeson.object []]
                , "hash"
                    Aeson..= TE.decodeUtf8
                        (B16.encode (scriptHashBytes (computeScriptHash code)))
                , "compiledCode"
                    Aeson..= TE.decodeUtf8 (B16.encode (SBS.fromShort code))
                ]

withStateRig :: (Rig -> IO a) -> IO a
withStateRig = withRigOf stateBlueprint pure

-- | The policy of the application the rows pin: the stand-in script of the rows.
applicationPolicy :: PolicyID
applicationPolicy = PolicyID (hashScript standInScript)

-- | The state validator the rig's blueprint yields: the same for every application.
stateScriptOf :: Rig -> IO StateScript
stateScriptOf rig = do
    blueprint <- loadBlueprint (rigBlueprint rig) >>= either fail pure
    script <-
        either
            fail
            pure
            (stateScriptFromBlueprint blueprint)
    pure (StateScript script Attached)

-- | A view of the chain as it stands.
viewing :: Rig -> (Session NoWitness IO -> IO a) -> IO a
viewing rig = SessionIO.withLatest (rawChainProvider (rigChain rig))

outputsFor :: Rig -> OutputQuery -> IO [(TxIn, TxOut ConwayEra)]
outputsFor rig query =
    viewing rig $ \session ->
        readOutputs session query >>= either (fail . show) pure

{- | The environment of the rig, and what it was asked to submit, signed, in the
order it was asked.
-}
recordingEnv :: Rig -> IO (Env, IO [ConwayTx])
recordingEnv rig = answeringWith rig (const Nothing)

{- | The environment of the rig whose node answers the submissions the rule
names otherwise: the rule gives the number of the submission, counted from one,
and says whether the node applied it before it stopped answering.
-}
answeringWith
    :: Rig
    -> (Int -> Maybe Bool)
    -> IO (Env, IO [ConwayTx])
answeringWith rig rule = do
    sent <- newIORef []
    count <- newIORef (0 :: Int)
    let caps = capabilities rig
        watching =
            caps
                { capSubmit = \signed -> do
                    modifyIORef' sent (<> [signedTx signed])
                    modifyIORef' count (+ 1)
                    here <- readIORef count
                    case rule here of
                        Nothing -> capSubmit caps signed
                        Just applies -> do
                            when applies (void (capSubmit caps signed))
                            pure (Cage.SubmitFailed "the node did not answer")
                }
    pure
        ( (envOf rig){envWrites = \_ k -> k watching}
        , readIORef sent
        )

{- | An environment whose second submission is applied by the node and
answered as given.
-}
answeringSecondAs
    :: Rig -> Cage.SubmitResult -> IO (Env, IO [ConwayTx])
answeringSecondAs rig answerGiven =
    answeringSecondBy rig (const (pure answerGiven))

{- | An environment whose second submission is applied by the node and
answered by this function of the signed bytes.
-}
answeringSecondBy
    :: Rig
    -> (SignedTx -> IO Cage.SubmitResult)
    -> IO (Env, IO [ConwayTx])
answeringSecondBy rig answering = do
    sent <- newIORef []
    let caps = capabilities rig
        watching =
            caps
                { capSubmit = \signed -> do
                    before <- readIORef sent
                    modifyIORef' sent (<> [signedTx signed])
                    answer <- capSubmit caps signed
                    case (before, answer) of
                        (_ : _, Cage.SubmitAccepted _) -> answering signed
                        _ -> pure answer
                }
    pure
        ( (envOf rig){envWrites = \_ k -> k watching}
        , readIORef sent
        )

{- | What the shipping provider answers when the chain service refuses a
submission with these bytes.
-}
refusedByTheService
    :: BS.ByteString -> SignedTx -> IO Cage.SubmitResult
refusedByTheService body = Cage.submitTx provider network
  where
    network = LP.Network 42
    provider =
        locknessLedgerProvider
            network
            (fail "a submission reads no network time")
            (error "a submission reads nothing from the chain")
            (L.Submitter (const (pure (L.Rejected body))))

{- | The node's verdict naming two failures, with words of its own that no
command may repeat.
-}
markedRefusal :: BS.ByteString
markedRefusal =
    "{\"tag\":\"TxSubmitFail\",\"contents\":{\"tag\":\
    \\"TxCmdTxSubmitValidationError\",\"contents\":\
    \\"ConwayUtxowFailure (BadInputsUTxO MARKED-BY-THE-SERVICE)\"}}"

{- | An environment whose submissions go to the chain service at this address,
through the provider the program opens for it, and what it was asked to
submit.
-}
submittingThrough :: Rig -> Text -> IO (Env, IO [ConwayTx])
submittingThrough rig url = do
    sent <- newIORef []
    address <-
        maybe (fail "no address") pure (providerAddress (T.unpack url))
    let caps = capabilities rig
        watching =
            caps
                { capSubmit = \signed -> do
                    modifyIORef' sent (<> [signedTx signed])
                    withLocknessKoios
                        (ProviderSettings address 42 Nothing Nothing)
                        (\ledger -> Cage.submitTx ledger (LP.Network 42) signed)
                        >>= either (fail . T.unpack) pure
                }
    pure
        ( (envOf rig){envWrites = \_ k -> k watching}
        , readIORef sent
        )

runState :: Rig -> Env -> FilePath -> String -> [String] -> IO Run
runState rig env dir label extra =
    runVia
        rig
        env
        dir
        label
        (["registry", "create"] <> policyArgs <> extra)

-- | Outputs of the wallet other than the one its funding takes.
spareSeeds :: Rig -> IO [TxIn]
spareSeeds rig = do
    held <- readWallet rig
    let funding = either (const Nothing) (Just . fst) (selectFunding Nothing held)
    pure [i | (i, _) <- held, Just i /= funding]

-- | The journal of the creations of the application by the rig's wallet.
creationJournal :: Rig -> FilePath -> StateScript -> IO [JournalEntry]
creationJournal rig dir script =
    readJournal
        ( managedDir
            (rigDir rig </> dir)
            42
            (statePolicy script, AssetName mempty)
            (walletPartition (rigWallet rig))
        )

-- | The registry a seed creates, as a state token.
tokenOfSeed :: StateScript -> TxIn -> (PolicyID, AssetName)
tokenOfSeed script seed =
    ( statePolicy script
    , stateTokenName seed (applicationBytes applicationPolicy)
    )
  where
    applicationBytes (PolicyID hash) = scriptHashBytes hash

hexOf :: BS.ByteString -> Text
hexOf = TE.decodeUtf8 . B16.encode

spellToken :: (PolicyID, AssetName) -> Text
spellToken (PolicyID policy, AssetName name) =
    hexOf (scriptHashBytes policy) <> "." <> hexOf (SBS.fromShort name)

holdsToken :: (PolicyID, AssetName) -> TxOut ConwayEra -> Bool
holdsToken (policy, name) out =
    let MaryValue _ (MultiAsset assets) = out ^. valueTxOutL
    in  assets == Map.singleton policy (Map.singleton name 1)

{- | The capabilities of the rig whose node, asked who carries a script, also
names this output, which carries another script: a provider that lies.
-}
lyingAbout
    :: Rig
    -> ScriptHash
    -> (TxIn, TxOut ConwayEra)
    -> Capabilities NoWitness IO
lyingAbout rig hash extra =
    (capabilities rig)
        { capReads =
            (network, observeProvider unverifiedVerifier (\_ -> pure ()) lying)
        }
  where
    (network, provider) = rawChainProvider (rigChain rig)
    lying =
        provider
            { Cage.acquire = \requested action ->
                Cage.acquire provider requested $ \session ->
                    action
                        session
                            { Cage.outputs = \query -> do
                                answer <- Cage.outputs session query
                                pure $ case (query, answer) of
                                    (CarryingReferenceScript asked, Right (Evidenced found w))
                                        | asked == hash -> Right (Evidenced (extra : found) w)
                                    _ -> answer
                            }
            }

-- ---------------------------------------------------------
-- Creating a registry
-- ---------------------------------------------------------

creationRows :: Spec
creationRows = describe "creating a registry" $ do
    it
        "refuses in the program that composes no application, before it publishes or sends anything, and says what creates a registry"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            (env, sent) <- recordingEnv rig
            r <-
                runViaHost
                    neutralHost
                    rig
                    env
                    "alice"
                    "neutral"
                    ( ["registry", "create"]
                        <> policyArgs
                        <> ["--seed", T.unpack (renderOutRef seed)]
                    )
            outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
            fromMaybe "" (textAt "reason" (runReceipt r))
                `shouldSatisfy` T.isInfixOf "registry creation needs an application"
            fromMaybe "" (textAt "reason" (runReceipt r))
                `shouldSatisfy` T.isInfixOf "nothing was published or sent"
            sent `shouldReturn` []

    it
        "publishes the state script and creates the state from a seed of the wallet, in two transactions"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            seed : _ <- spareSeeds rig
            (env, sent) <- recordingEnv rig
            r <-
                runState
                    rig
                    env
                    "alice"
                    "create"
                    ["--seed", T.unpack (renderOutRef seed)]
            runExit r `shouldBe` ExitSuccess
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            textAt "command" (runReceipt r) `shouldBe` Just "registry create"
            let hash = hexOf (scriptHashBytes (hashScript (ssScript script)))
            rows <-
                maybe
                    (fail "no scripts receipt")
                    pure
                    (elementsAt "scripts" (runReceipt r))
            length rows `shouldBe` 1
            [row] <- pure rows
            textAt "script" row `shouldBe` Just "state"
            textAt "hash" row `shouldBe` Just hash
            valueAt "published" row `shouldBe` Just (Aeson.Bool True)
            textAt "outcome" row `shouldBe` Just "published"
            valueAt "discovery" row
                `shouldBe` Just (discovery "no live copy" [])
            let token = tokenOfSeed script seed
            textAt "stateToken" (runReceipt r) `shouldBe` Just (spellToken token)
            textAt "seed" (runReceipt r) `shouldBe` Just (renderOutRef seed)
            valueAt "registry" (runReceipt r)
                `shouldBe` lookup "registry" (registryFields 42 token)
            -- two transactions, the publication first, each named by the receipt
            let named = [(step, tx) | (step, tx, _, _) <- submissionsOf (runReceipt r)]
            map fst named `shouldBe` ["publish-scripts", "create"]
            transactions <- sent
            map txIdHex transactions `shouldBe` map snd named
            -- the state: one output at the script's address, the token alone, the empty root
            states <- outputsFor rig (HoldingAsset token)
            case states of
                [(ref, out)] -> do
                    out ^. addrTxOutL `shouldBe` stateAddress Testnet script
                    holdsToken token out `shouldBe` True
                    inlineDatumOf out `shouldBe` Just (stateDatum emptyRoot)
                    textAt "stateOutput" (runReceipt r) `shouldBe` Just (renderOutRef ref)
                _ ->
                    expectationFailure "the registry's state is not exactly one output"
            -- the seed is spent
            held <- readWallet rig
            map fst held `shouldNotContain` [seed]
            -- the script is a live reference script of the wallet, and the creation uses it
            copies <-
                outputsFor
                    rig
                    (CarryingReferenceScript (hashScript (ssScript script)))
            case (copies, transactions) of
                ([(copy, _)], [_, creation]) -> do
                    textAt "reference" row `shouldBe` Just (renderOutRef copy)
                    toList (creation ^. bodyTxL . referenceInputsTxBodyL)
                        `shouldContain` [copy]
                    toList (creation ^. bodyTxL . inputsTxBodyL) `shouldContain` [seed]
                    -- only the application stand-in travels in the witness set
                    Map.keys (creation ^. witsTxL . scriptTxWitsL)
                        `shouldBe` [hashScript standInScript]
                _ -> expectationFailure "no single live copy, or not two transactions"
            -- the journal says each transaction was prepared, confirmed and observed
            entries <- creationJournal rig "alice" script
            [ (journalStep e, journalEvent e)
              | e <- entries
              , journalEvent e `elem` ["prepared", "confirmed", "observed"]
              ]
                `shouldBe` [ ("publish-scripts", "prepared")
                           , ("publish-scripts", "confirmed")
                           , ("publish-scripts", "observed")
                           , ("create", "prepared")
                           , ("create", "confirmed")
                           , ("create", "observed")
                           ]

    it "creates a later registry in one transaction, from the live copy" $
        withStateRig $ \rig -> do
            script <- stateScriptOf rig
            first : second : _ <- spareSeeds rig
            (env, sent) <- recordingEnv rig
            r1 <-
                runState
                    rig
                    env
                    "alice"
                    "first"
                    ["--seed", T.unpack (renderOutRef first)]
            outcomeOf (runReceipt r1) `shouldBe` Just "success"
            already <- length <$> sent
            r2 <-
                runState
                    rig
                    env
                    "alice"
                    "second"
                    ["--seed", T.unpack (renderOutRef second)]
            outcomeOf (runReceipt r2) `shouldBe` Just "success"
            transactions <- sent
            length transactions - already `shouldBe` 1
            [step | (step, _, _, _) <- submissionsOf (runReceipt r2)]
                `shouldBe` ["create"]
            textAt "stateToken" (runReceipt r2)
                `shouldBe` Just (spellToken (tokenOfSeed script second))
            textAt "stateToken" (runReceipt r2)
                `shouldNotBe` textAt "stateToken" (runReceipt r1)
            copies <-
                outputsFor
                    rig
                    (CarryingReferenceScript (hashScript (ssScript script)))
            case (copies, drop already transactions) of
                ([(copy, _)], [creation]) -> do
                    let hash = hexOf (scriptHashBytes (hashScript (ssScript script)))
                    rows <-
                        maybe
                            (fail "no scripts receipt")
                            pure
                            (elementsAt "scripts" (runReceipt r2))
                    rows
                        `shouldBe` [ Aeson.object
                                        [ "script" Aeson..= ("state" :: Text)
                                        , "hash" Aeson..= hash
                                        , "reference" Aeson..= renderOutRef copy
                                        , "published" Aeson..= False
                                        , "outcome" Aeson..= ("reused" :: Text)
                                        , "discovery"
                                            Aeson..= discovery "live copy" [candidate copy (Just hash) hash "genuine"]
                                        ]
                                   ]
                    toList (creation ^. bodyTxL . referenceInputsTxBodyL)
                        `shouldContain` [copy]
                    -- only the application stand-in travels in the witness set
                    Map.keys (creation ^. witsTxL . scriptTxWitsL)
                        `shouldBe` [hashScript standInScript]
                _ -> expectationFailure "not one live copy and one transaction"

    it
        "never reuses a reference output that carries another script, whatever the node says"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            seed : _ <- spareSeeds rig
            impostorAt <-
                either fail pure (parseOutRef (T.pack (replicate 64 '7' <> "#0")))
            let impostor =
                    mkBasicTxOut
                        (walletAddr (rigWallet rig))
                        (inject (Coin 50_000_000))
                        & referenceScriptTxOutL
                            .~ SJust (scriptFromBytes "impostor" (unitProgram 5))
                liar =
                    lyingAbout rig (hashScript (ssScript script)) (impostorAt, impostor)
                lying = (envOf rig){envWrites = \_ k -> k liar, envReads = \_ k -> k liar}
            r <-
                runState
                    rig
                    lying
                    "alice"
                    "impostor"
                    ["--seed", T.unpack (renderOutRef seed)]
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            [step | (step, _, _, _) <- submissionsOf (runReceipt r)]
                `shouldBe` ["publish-scripts", "create"]
            rows <-
                maybe
                    (fail "no scripts receipt")
                    pure
                    (elementsAt "scripts" (runReceipt r))
            let expected = hexOf (scriptHashBytes (hashScript (ssScript script)))
                found =
                    hexOf
                        ( scriptHashBytes
                            (hashScript (scriptFromBytes "impostor" (unitProgram 5)))
                        )
            map (textAt "outcome") rows `shouldBe` [Just "published"]
            map (valueAt "discovery") rows
                `shouldBe` [ Just
                                ( discovery
                                    "no live copy"
                                    [candidate impostorAt (Just found) expected "foreign"]
                                )
                           ]

    it
        "records a candidate that carries no reference script without reusing it"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            seed : _ <- spareSeeds rig
            [(ref, out)] <- take 1 <$> readWallet rig
            let caps = lyingAbout rig (hashScript (ssScript script)) (ref, out)
                env = (envOf rig){envWrites = \_ k -> k caps, envReads = \_ k -> k caps}
                expected = hexOf (scriptHashBytes (hashScript (ssScript script)))
            r <-
                runState
                    rig
                    env
                    "alice"
                    "no carried script"
                    ["--seed", T.unpack (renderOutRef seed)]
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            rows <-
                maybe
                    (fail "no scripts receipt")
                    pure
                    (elementsAt "scripts" (runReceipt r))
            map (textAt "outcome") rows `shouldBe` [Just "published"]
            map (valueAt "discovery") rows
                `shouldBe` [ Just
                                (discovery "no live copy" [candidate ref Nothing expected "foreign"])
                           ]

    it
        "keeps every foreign candidate visible when it reuses a genuine copy"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            first : second : _ <- spareSeeds rig
            r1 <-
                runState
                    rig
                    (envOf rig)
                    "alice"
                    "publish"
                    ["--seed", T.unpack (renderOutRef first)]
            outcomeOf (runReceipt r1) `shouldBe` Just "success"
            [(copy, out)] <-
                outputsFor
                    rig
                    (CarryingReferenceScript (hashScript (ssScript script)))
            foreignAt <-
                either fail pure (parseOutRef (T.pack (replicate 64 '7' <> "#0")))
            let foreignScript = scriptFromBytes "foreign" (unitProgram 5)
                foreignOut = out & referenceScriptTxOutL .~ SJust foreignScript
                caps =
                    lyingAbout rig (hashScript (ssScript script)) (foreignAt, foreignOut)
                env = (envOf rig){envWrites = \_ k -> k caps, envReads = \_ k -> k caps}
                hash = hexOf (scriptHashBytes (hashScript (ssScript script)))
                found = hexOf (scriptHashBytes (hashScript foreignScript))
            r2 <-
                runState
                    rig
                    env
                    "fresh"
                    "reuse with foreign"
                    ["--seed", T.unpack (renderOutRef second)]
            outcomeOf (runReceipt r2) `shouldBe` Just "success"
            [step | (step, _, _, _) <- submissionsOf (runReceipt r2)]
                `shouldBe` ["create"]
            rows <-
                maybe
                    (fail "no scripts receipt")
                    pure
                    (elementsAt "scripts" (runReceipt r2))
            map (textAt "reference") rows `shouldBe` [Just (renderOutRef copy)]
            map (textAt "outcome") rows `shouldBe` [Just "reused"]
            map (valueAt "discovery") rows
                `shouldBe` [ Just
                                ( discovery
                                    "live copy"
                                    [ candidate foreignAt (Just found) hash "foreign"
                                    , candidate copy (Just hash) hash "genuine"
                                    ]
                                )
                           ]

    it
        "takes the largest output of the wallet for the seed when none is named"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            (env, sent) <- recordingEnv rig
            r <- runState rig env "alice" "default seed" []
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            named <-
                maybe
                    (fail "no seed in the receipt")
                    (either fail pure . parseOutRef)
                    (textAt "seed" (runReceipt r))
            textAt "stateToken" (runReceipt r)
                `shouldBe` Just (spellToken (tokenOfSeed script named))
            transactions <- sent
            case reverse transactions of
                creation : _ ->
                    toList (creation ^. bodyTxL . inputsTxBodyL) `shouldContain` [named]
                [] -> expectationFailure "nothing was submitted"
            states <- outputsFor rig (HoldingAsset (tokenOfSeed script named))
            length states `shouldBe` 1

    it
        "writes its whole run as one bundle for a signer elsewhere, and sends nothing"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            seed : _ <- spareSeeds rig
            (env, sent) <- recordingEnv rig
            let bundlePath = rigDir rig </> "state-create.bundle"
            r <-
                runState
                    rig
                    env
                    "bob"
                    "external signer"
                    ( ["--seed", T.unpack (renderOutRef seed)]
                        <> externalArgs rig bundlePath
                    )
            runExit r `shouldBe` ExitFailure 19
            outcomeOf (runReceipt r) `shouldBe` Just "waiting-for-signatures"
            sent `shouldReturn` []
            doesFileExist bundlePath `shouldReturn` True
            bytes <- BS.readFile bundlePath
            case decodeBundle bytes of
                Right bundle -> do
                    bundleCommand bundle `shouldBe` "registry create"
                    length (bundleTransactions bundle) `shouldBe` 2
                Left refusal -> expectationFailure (show refusal)
            -- nothing of the registry is on the chain
            states <- outputsFor rig (HoldingAsset (tokenOfSeed script seed))
            states `shouldSatisfy` null

    it
        "words each effect of a staged body as what its output should be once \
        \on the chain"
        $ withStateRig
        $ \rig -> do
            let bundlePath = rigDir rig </> "worded.bundle"
            r <- stagedCreate rig bundlePath
            runExit r `shouldBe` ExitFailure 19
            bytes <- BS.readFile bundlePath
            bundle <- either (fail . show) pure (decodeBundle bytes)
            let effects =
                    concatMap
                        bundleTxEffects
                        (bundleTransactions bundle)
            effects `shouldSatisfy` (not . null)
            effects
                `shouldSatisfy` all
                    ( T.isPrefixOf
                        "once on the chain, its first output should "
                    )

    it
        "writes a version 2 bundle carrying exactly the transactions that made what its own transactions use"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            (env, _) <- recordingEnv rig
            let bundlePath = rigDir rig </> "offline.bundle"
            r <-
                runState
                    rig
                    env
                    "bob"
                    "external signer"
                    ( ["--seed", T.unpack (renderOutRef seed)]
                        <> externalArgs rig bundlePath
                    )
            runExit r `shouldBe` ExitFailure 19
            bytes <- BS.readFile bundlePath
            bundle <- either (fail . show) pure (decodeBundle bytes)
            bodies <-
                either
                    fail
                    pure
                    ( traverse
                        (decodeTransactionEnvelope . bundleTxEnvelope)
                        (toList (bundleTransactions bundle))
                    )
            let identityOf' tx =
                    let TxId h = txIdTx tx in hashToBytes (extractHash h)
                used tx =
                    [ i
                    | TxIn i _ <-
                        toList (tx ^. bodyTxL . inputsTxBodyL)
                            <> toList (tx ^. bodyTxL . collateralInputsTxBodyL)
                            <> toList (tx ^. bodyTxL . referenceInputsTxBodyL)
                    ]
                own = map identityOf' bodies
                expected =
                    Set.toList
                        ( Set.fromList
                            [hashToBytes (extractHash h) | tx <- bodies, TxId h <- used tx]
                            `Set.difference` Set.fromList own
                        )
            -- the offline check of the pinned wallet tools reads this file
            offline <- lookupEnv "SINGULAR_BUNDLE_OFFLINE_DIR"
            forM_ offline $ \dir ->
                BS.writeFile (dir </> "state-create.bundle") bytes
            fmap (sort . map producerIdentity) (bundleProducers bundle)
                `shouldBe` Just expected

    it
        "ends a run whose producing transaction the provider does not hold, naming it, and writes no bundle"
        $ withStateRig
        $ \rig -> do
            -- an output the chain has live whose transaction no block holds
            let unheld =
                    either
                        error
                        id
                        ( parseOutRef
                            (T.pack (replicate 64 'e') <> "#0")
                        )
            advanceChain (rigChain rig) $ \facts ->
                facts
                    { csUTxO =
                        Map.insert
                            unheld
                            ( mkBasicTxOut
                                (walletAddr (rigWallet rig))
                                (MaryValue (Coin 2_000_000_000) mempty)
                            )
                            (csUTxO facts)
                    }
            (env, sent) <- recordingEnv rig
            let bundlePath = rigDir rig </> "unheld.bundle"
            r <-
                runState
                    rig
                    env
                    "bob"
                    "external signer"
                    ( ["--seed", T.unpack (renderOutRef unheld)]
                        <> externalArgs rig bundlePath
                    )
            runExit r `shouldBe` ExitFailure 10
            outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
            fromMaybe "" (textAt "reason" (runReceipt r))
                `shouldSatisfy` T.isInfixOf (T.pack (replicate 64 'e'))
            doesFileExist bundlePath `shouldReturn` False
            sent `shouldReturn` []

-- ---------------------------------------------------------
-- A staged run that refuses after staging
-- ---------------------------------------------------------

{- | The whole reason of a staged run that stopped with one body staged: what
a staged run says of its bodies, then the command's own cause. Every row
compares the whole of it, so no other claim about a body can ride along.
-}
stagedReason :: Text -> Text -> Text
stagedReason command cause =
    command
        <> " stopped after staging 1 unsigned transaction(s), before its bundle"
        <> " was written: none was signed, sent or confirmed, and no bundle file"
        <> " was written: "
        <> cause

{- | The commands' own causes, written here: execution units over the limit
of 'withTightUnits', and a payer 'withLowFunds' cannot fund the creation
with.
-}
unitsCause :: Text
unitsCause = "the execution memory 100 exceeds the limit 1"

{- | The sentence for 'withLowFunds', with the figures the receipt carries: the
wallet's address, what it may spend and what the payment lacks.
-}
fundsCause :: Aeson.Value -> IO Text
fundsCause receipt = do
    address <-
        maybe (fail "no wallet address") pure (textAt "walletAddress" receipt)
    outputs <- numberAt "walletOutputs" receipt
    total <- numberAt "walletLovelace" receipt
    largest <- numberAt "walletLargestLovelace" receipt
    short <- numberAt "shortfallLovelace" receipt
    funding <- numberAt "fundingLovelace" receipt
    pure $
        "the wallet at "
            <> address
            <> " is too small: the payment is "
            <> shown short
            <> " lovelace short. It may spend "
            <> shown outputs
            <> (if outputs == 1 then " ada-only output" else " ada-only outputs")
            <> " holding "
            <> shown total
            <> " lovelace together, the largest "
            <> shown largest
            <> ". Add at least "
            <> shown short
            <> " lovelace: a transaction is funded from one output, so send \
               \one holding at least "
            <> shown (funding + short)
            <> "; the fee and the change may ask for a little more"
  where
    shown = T.pack . show

-- | A whole number a receipt carries under this name.
numberAt :: Aeson.Key -> Aeson.Value -> IO Integer
numberAt name receipt = case valueAt name receipt of
    Just (Aeson.Number n) -> pure (round n)
    other -> fail ("no number: " <> show other)

{- | A rig whose protocol allows a script almost no execution units: the
publications, which run no script, build, and the creation that follows
them does not.
-}
withTightUnits :: (Rig -> IO a) -> IO a
withTightUnits use = withStateRig $ \rig -> do
    advanceChain (rigChain rig) $ \facts ->
        facts
            { csPParams =
                csPParams facts & ppMaxTxExUnitsL .~ ExUnits 1 1
            }
    use rig

-- | A state create of its first spare seed, signing with the rig's key file.
keyFileCreate :: Rig -> IO Run
keyFileCreate rig = do
    seed : _ <- spareSeeds rig
    (env, _) <- recordingEnv rig
    runState
        rig
        env
        "alice"
        "key file"
        ["--seed", T.unpack (renderOutRef seed)]

-- | The same create for a signer elsewhere, writing this bundle.
stagedCreate :: Rig -> FilePath -> IO Run
stagedCreate rig bundlePath = do
    seed : _ <- spareSeeds rig
    (env, _) <- recordingEnv rig
    runState
        rig
        env
        "bob"
        "staged"
        ( ["--seed", T.unpack (renderOutRef seed)]
            <> externalArgs rig bundlePath
        )

-- | How many bodies a staged receipt lists as staged.
stagedCount :: Aeson.Value -> Maybe Int
stagedCount = fmap length . elementsAt "staged"

{- | What the command prints when its standard output is a terminal: the
summary lines, never the receipt.
-}
atTerminal :: IO a -> IO (a, BS.ByteString)
atTerminal act = do
    (master, slave) <- openPseudoTerminal
    result <-
        bracket
            (hFlush stdout >> dup stdOutput)
            ( \saved -> do
                hFlush stdout
                _ <- dupTo saved stdOutput
                closeFd saved
                closeFd slave
            )
            (\_ -> dupTo slave stdOutput >> act)
    handle <- fdToHandle master
    let drain seen =
            try @IOException (BS.hGetSome handle 4096) >>= \case
                Right chunk
                    | not (BS.null chunk) -> drain (seen <> chunk)
                _ -> pure seen
    printed <- drain mempty
    hClose handle
    pure (result, printed)

-- | Text only the provider wrote, in a refusal it answers after a body is staged.
stagedMarker :: BS.ByteString
stagedMarker = "SYNTHETIC-BODY-MARKER-STAGED-5e1f20"

{- | What a run with a spoiled journal left: what it refused with, whether
anything asked the provider's own endpoint (where a signed bundle is sent),
the bundles saved in its folder and what was submitted through the
capabilities.
-}
data SpoiledRun = SpoiledRun String Bool [FilePath] [ConwayTx]

{- | A run that builds one transaction, staged for this signer, and then finds
its journal no journal: every later read of it fails, and it can still be
written.
-}
runWithSpoiledJournal :: Rig -> Signer -> IO SpoiledRun
runWithSpoiledJournal rig signer = do
    (env, sent) <- recordingEnv rig
    (input, held) : _ <- readWallet rig
    let dir = rigDir rig </> "spoiled"
        asked = rigDir rig </> "asked"
        fee = Coin 1_000_000
        body =
            mkBasicTxBody
                & inputsTxBodyL .~ Set.singleton input
                & outputsTxBodyL
                    .~ StrictSeq.singleton
                        ( mkBasicTxOut
                            (walletAddr (rigWallet rig))
                            ((held ^. valueTxOutL) <-> inject fee)
                        )
                & feeTxBodyL .~ fee
        endpoint request answer = do
            BS.appendFile asked (rawPathInfo request <> "\n")
            answer (responseLBS status500 [] "")
        absent = HoldsToken applicationPolicy (AssetName "absent")
    stopped <-
        testWithApplication (pure endpoint) $ \port ->
            try
                $ withWrite
                    env
                    dir
                    "probe"
                    WriteSettings
                        { writeProvider =
                            ProviderSettings
                                ( fromJust
                                    (providerAddress ("http://127.0.0.1:" <> show port))
                                )
                                42
                                Nothing
                                Nothing
                        , writeSigner = signer
                        , writeConfirmTimeout = Nothing
                        }
                $ \wc -> do
                    _ <-
                        sendStep wc "probe" ["wallet"] (const absent) $ \_ ->
                            pure (mkBasicTx body, ())
                    BS.writeFile (journalPath dir) "no journal line\n"
                    pure (Aeson.object [])
    refused <- case stopped of
        Right printed -> fail ("not refused: " <> show printed)
        Left (why :: SomeException) -> pure (show why)
    wrote <- doesDirectoryExist (bodiesDir dir)
    saved <-
        if wrote
            then filter ("bundle-" `isPrefixOf`) <$> listDirectory (bodiesDir dir)
            else pure []
    SpoiledRun refused <$> doesFileExist asked <*> pure saved <*> sent

-- | The session the fixture's one recorded fact names.
recordedSession :: BS.ByteString
recordedSession = "recorded-session-of-the-staged-run"

{- | The folders under this one that a run has taken as its own: those that
hold its lock.
-}
sessionDirectories :: FilePath -> IO [FilePath]
sessionDirectories dir = do
    there <- doesDirectoryExist dir
    if not there
        then pure []
        else do
            names <- listDirectory dir
            below <- forM names $ \name -> sessionDirectories (dir </> name)
            pure ([dir | ".lock" `elem` names] <> concat below)

{- | An environment whose provider refuses the protocol parameters, in words
of its own, once the run has staged a body; it runs the given action just
before it refuses.
-}
refusingParametersOnceStaged
    :: Rig -> IO () -> IO (Env, IO [ConwayTx])
refusingParametersOnceStaged rig atRefusal = do
    armed <- newIORef False
    (env, sent) <- recordingEnv rig
    let noting = Tracer $ \case
            Trace.Trace _ (Trace.How (Trace.Staged _ _)) ->
                modifyIORef' armed (const True)
            _ -> pure ()
        refusing session =
            session
                { Cage.protocolParameters = do
                    refused <- readIORef armed
                    if refused
                        then do
                            atRefusal
                            pure . Left . ProviderUnavailable . WithheldText $
                                TE.decodeUtf8 stagedMarker
                        else Cage.protocolParameters session
                }
        wrapped caps =
            let (network, provider) = capReads caps
            in  caps
                    { capFacts =
                        pure
                            [ FactRecord
                                (SessionId (TE.decodeUtf8 recordedSession))
                                (LP.Network 42)
                                Unbound
                                "protocolParameters"
                                Aeson.Null
                                "accepted"
                                Nothing
                                False
                            ]
                    , capReads =
                        ( network
                        , provider
                            { Cage.acquire = \requested action ->
                                Cage.acquire provider requested (action . refusing)
                            }
                        )
                    }
    pure
        ( env
            { envTracer = envTracer env <> noting
            , envWrites = \settings k ->
                envWrites env settings (k . wrapped)
            }
        , sent
        )

{- | A rig whose wallet holds two small ADA-only outputs: enough to build
the publication, not the creation after it. The first is the seed.
-}
withLowFunds :: (Rig -> TxIn -> IO a) -> IO a
withLowFunds use = withStateRig $ \rig -> do
    let owner = walletAddr (rigWallet rig)
        holding coin = mkBasicTxOut owner (MaryValue (Coin coin) mempty)
        reference index =
            either error id $
                parseOutRef (T.pack (replicate 64 'e') <> "#" <> index)
    advanceChain (rigChain rig) $ \facts ->
        facts
            { csUTxO =
                Map.insert
                    (reference "1")
                    (holding 3_000_000)
                    (Map.singleton (reference "0") (holding 2_000_000))
            }
    use rig (reference "0")

-- | A state create spending this seed, with these signer settings.
createSpending :: Rig -> TxIn -> [String] -> IO Run
createSpending rig seed signer = do
    (env, _) <- recordingEnv rig
    runState
        rig
        env
        "bob"
        "low funds"
        (["--seed", T.unpack (renderOutRef seed)] <> signer)

-- | The trace's refusal lines.
refusalLines :: Run -> [BS.ByteString]
refusalLines r =
    [ line
    | line <- map renderJsonLine (runEvents r)
    , "\"refused\"" `BS.isInfixOf` line
    ]

{- | What the command writes on standard error while it runs, beside what
the action returns.
-}
withErrorsCaptured :: FilePath -> IO a -> IO (a, BS.ByteString)
withErrorsCaptured path act = do
    result <-
        bracket
            ( do
                hFlush stderr
                saved <- dup stdError
                file <-
                    openFd
                        path
                        WriteOnly
                        defaultFileFlags{creat = Just 0o600, trunc = True}
                _ <- dupTo file stdError
                closeFd file
                pure saved
            )
            ( \saved -> do
                hFlush stderr
                _ <- dupTo saved stdError
                closeFd saved
            )
            (const act)
    (,) result <$> BS.readFile path

{- | A state create of this seed for a signer elsewhere, run at a terminal:
its exit, what it printed there, what it wrote on standard error and the
receipt file it was asked for.
-}

{- | What a run that builds before it sends will cost, in its receipt and its
trace, before anything is signed.
-}
costRows :: Spec
costRows = describe "the cost, said before anything is sent" $ do
    it
        "puts the cost of an unsigned export in its receipt, as it traced it"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            before <- readWallet rig
            (env, _) <- recordingEnv rig
            let logPath = rigDir rig </> "cost.events"
                bundlePath = rigDir rig </> "cost.bundle"
            BS.writeFile logPath ""
            r <-
                runState
                    rig
                    env{envTracer = eventsTo logPath}
                    "bob"
                    "staged"
                    ( ["--seed", T.unpack (renderOutRef seed)]
                        <> externalArgs rig bundlePath
                    )
            runExit r `shouldBe` ExitFailure 19
            bytes <- BS.readFile bundlePath
            bundle <- either (fail . show) pure (decodeBundle bytes)
            bodies <-
                either fail pure $
                    traverse
                        (decodeTransactionEnvelope . bundleTxEnvelope)
                        (toList (bundleTransactions bundle))
            let budget = valueAt "bundle" (runReceipt r) >>= valueAt "budget"
                fees = sum [unCoin (tx ^. bodyTxL . feeTxBodyL) | tx <- bodies]
                -- what the wallet holds before and after the bodies, walked
                -- as the ledger would apply them
                address = walletAddr (rigWallet rig)
                ofWallet out =
                    out ^. addrTxOutL == address
                        && out ^. referenceScriptTxOutL == SNothing
                applied held tx =
                    Map.union
                        ( Map.fromList
                            [ (TxIn (txIdTx tx) (TxIx ix), out)
                            | (ix, out) <-
                                zip [0 ..] (toList (tx ^. bodyTxL . outputsTxBodyL))
                            , ofWallet out
                            ]
                        )
                        (foldr Map.delete held (tx ^. bodyTxL . inputsTxBodyL))
                start = Map.fromList (filter (ofWallet . snd) before)
                total held = sum [unCoin (out ^. coinTxOutL) | out <- Map.elems held]
                leaves = total start - total (foldl applied start bodies) - fees
            traced <- tracedCost logPath
            budget `shouldBe` traced
            (budget >>= valueAt "signatures")
                `shouldBe` Just (Aeson.toJSON (length bodies))
            (budget >>= valueAt "fees") `shouldBe` Just (Aeson.toJSON fees)
            (budget >>= valueAt "leavesWallet")
                `shouldBe` Just (Aeson.toJSON leaves)
    it
        "keeps the saved bundle and its cost when the file was taken meanwhile"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            (env, _) <- recordingEnv rig
            let bundlePath = rigDir rig </> "taken.bundle"
                -- another writer takes the path while the cost is said
                taking =
                    env{envSigningNotice = \_ -> BS.writeFile bundlePath "taken"}
            r <-
                runState
                    rig
                    taking
                    "bob"
                    "taken"
                    ( ["--seed", T.unpack (renderOutRef seed)]
                        <> externalArgs rig bundlePath
                    )
            outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
            BS.readFile bundlePath `shouldReturn` "taken"
            let summary = valueAt "bundle" (runReceipt r)
            (summary >>= valueAt "budget") `shouldSatisfy` isJust
            (summary >>= valueAt "saved") `shouldSatisfy` isJust
            (summary >>= valueAt "written") `shouldBe` Nothing
    it "traces the cost before it signs or asks the provider" $
        withStateRig $ \rig -> do
            body <- payingItself rig
            (ended, events) <-
                probeRun rig "ordered" (vaultOf rig) [pure body]
            map (BS.takeWhile (/= 32)) (take 2 events)
                `shouldBe` ["cost", "signed"]
            events `shouldSatisfy` elem "told signed"
            traced <- tracedCost (rigDir rig </> "ordered.events")
            case ended of
                Left why
                    | Just (CommandFailure _ _ fields) <- fromException why ->
                        ( lookup "bundle" fields >>= \case
                            Aeson.Object b -> KeyMap.lookup "budget" b
                            _ -> Nothing
                        )
                            `shouldBe` traced
                other -> expectationFailure ("not refused: " <> show other)
    it "reckons the signer's wallet, though another owns the first input" $
        withStateRig $ \rig -> do
            (input, held) : _ <- readWallet rig
            other <- otherWallet
            let theirs =
                    mkBasicTxOut (walletAddr other) (inject (Coin 5_000_000))
                fund k =
                    fundOutputs (rigChain rig) k [theirs] >>= \case
                        [ref] | ref < input -> pure ref
                        _ -> fund (k + 1)
                fee = Coin 1_000_000
            first <- fund 100
            let body =
                    mkBasicTx $
                        mkBasicTxBody
                            & inputsTxBodyL .~ Set.fromList [first, input]
                            & outputsTxBodyL
                                .~ StrictSeq.fromList
                                    [ mkBasicTxOut
                                        (walletAddr (rigWallet rig))
                                        ((held ^. valueTxOutL) <-> inject fee)
                                    , theirs
                                    ]
                            & feeTxBodyL .~ fee
                signer =
                    SignerExternal
                        (T.pack (bech32Address (walletAddr (rigWallet rig))))
                        (rigDir rig </> "payer.bundle")
            Set.findMin (body ^. bodyTxL . inputsTxBodyL) `shouldBe` first
            (ended, _) <- probeRun rig "payer" signer [pure body]
            case ended of
                Right receipt ->
                    ( valueAt "bundle" receipt
                        >>= valueAt "budget"
                        >>= valueAt "leavesWallet"
                    )
                        `shouldBe` Just (Aeson.toJSON (0 :: Int))
                Left why -> expectationFailure ("refused: " <> show why)
    it "shows no cost and sends nothing when a later build fails" $
        withStateRig $ \rig -> do
            body <- payingItself rig
            (ended, events) <-
                probeRun
                    rig
                    "late"
                    (vaultOf rig)
                    [pure body, throwIO (userError "no second body")]
            ended `shouldSatisfy` isLeft
            events `shouldBe` []
    it "says no signature it did not make" $
        withStateRig $ \rig -> do
            body <- payingItself rig
            let broken =
                    (rigWallet rig)
                        { walletSignBody = \_ -> error "no signature"
                        }
            (ended, events) <-
                probeRun
                    rig
                    "broken"
                    (SignerVaultOpened (OpenedVault broken))
                    [pure body]
            ended `shouldSatisfy` isLeft
            filter ("signed" `BS.isPrefixOf`) events `shouldBe` []
            events `shouldSatisfy` elem "not signed"
            events `shouldSatisfy` notElem "told signed"
            filter ("asked " `BS.isPrefixOf`) events `shouldBe` []
    it
        "refuses a run that spends an output the view does not hold, as it \
        \builds, before any cost is said"
        $ withStateRig
        $ \rig -> do
            (TxIn made _, _) : _ <- readWallet rig
            body <- payingItself rig
            let missing =
                    body
                        & bodyTxL . inputsTxBodyL
                            %~ Set.insert (TxIn made (TxIx 7))
            (ended, events) <-
                probeRun rig "missing" (vaultOf rig) [pure missing]
            events `shouldBe` []
            case ended of
                Left why
                    | Just (CommandFailure ClientRefusal said _) <-
                        fromException why ->
                        said `shouldSatisfy` isInfixOf "does not hold"
                other -> expectationFailure ("not refused: " <> show other)

-- | The rig's wallet as a vault already opened.
vaultOf :: Rig -> Signer
vaultOf = SignerVaultOpened . OpenedVault . rigWallet

-- | A wallet that is not the rig's.
otherWallet :: IO Wallet
otherWallet =
    either
        (fail . ("the other key: " <>))
        (pure . walletFromSignKey 42)
        (parseSignKey (B16.encode (BS.replicate 32 122)))

-- | A body that pays the rig wallet's first output back to it, less a fee of 1.
payingItself :: Rig -> IO ConwayTx
payingItself rig = do
    (input, held) : _ <- readWallet rig
    let fee = Coin 1_000_000
    pure . mkBasicTx $
        mkBasicTxBody
            & inputsTxBodyL .~ Set.singleton input
            & outputsTxBodyL
                .~ StrictSeq.singleton
                    ( mkBasicTxOut
                        (walletAddr (rigWallet rig))
                        ((held ^. valueTxOutL) <-> inject fee)
                    )
            & feeTxBodyL .~ fee

{- | A tracer that appends one line for each cost said and each signature made,
to the file the provider's endpoint of 'probeRun' also writes.
-}
eventsTo :: FilePath -> Tracer IO Trace.Trace
eventsTo path = Tracer $ \case
    Trace.Trace _ (Trace.How (Trace.Costed _ cost)) ->
        said ("cost " <> LBS.toStrict (Aeson.encode cost))
    Trace.Trace _ (Trace.How (Trace.Tx (Trace.TxSigned _ _ _ _ ended))) ->
        said $ case ended of
            Trace.Done -> "signed"
            Trace.FailedWith _ -> "not signed"
    _ -> pure ()
  where
    said line = BS.appendFile path (line <> "\n")

-- | The cost the first such line of the file carries.
tracedCost :: FilePath -> IO (Maybe Aeson.Value)
tracedCost path = do
    held <- BS.readFile path
    pure $ case filter ("cost " `BS.isPrefixOf`) (BS.split 10 held) of
        line : _ -> Aeson.decodeStrict (BS.drop 5 line)
        [] -> Nothing

{- | A run that stages these bodies, in order, for this signer, with the
provider's endpoint answering nothing it asks: what the run ended with, and
the costs, signatures and requests in the order they happened.
-}
probeRun
    :: Rig
    -> FilePath
    -> Signer
    -> [IO ConwayTx]
    -> IO (Either SomeException Aeson.Value, [BS.ByteString])
probeRun rig name signer builds = do
    (env, _) <- recordingEnv rig
    let dir = rigDir rig </> name
        logPath = rigDir rig </> (name <> ".events")
        endpoint request answer = do
            BS.appendFile logPath ("asked " <> rawPathInfo request <> "\n")
            answer (responseLBS status500 [] "")
        absent = HoldsToken applicationPolicy (AssetName "absent")
    BS.writeFile logPath ""
    ended <-
        testWithApplication (pure endpoint) $ \port ->
            try
                $ withWrite
                    env
                        { envTracer = eventsTo logPath
                        , envSigningNotice = told logPath
                        }
                    dir
                    "probe"
                    WriteSettings
                        { writeProvider =
                            ProviderSettings
                                ( fromJust
                                    (providerAddress ("http://127.0.0.1:" <> show port))
                                )
                                42
                                Nothing
                                Nothing
                        , writeSigner = signer
                        , writeConfirmTimeout = Nothing
                        }
                $ \wc -> do
                    forM_ builds $ \build ->
                        void . sendStep wc "probe" ["wallet"] (const absent) $
                            \_ -> (,()) <$> build
                    pure (Aeson.object [])
    held <- BS.readFile logPath
    pure (ended, filter (not . BS.null) (BS.split 10 held))
  where
    -- of what a person is told, each signature
    told path make = do
        said <- make
        forM_ said $ \line ->
            when (": signed" `T.isSuffixOf` line) $
                BS.appendFile path "told signed\n"

vaultNoticeRows :: Spec
vaultNoticeRows = describe "a run that signs from a vault" $ do
    let notice =
            "1 transaction, 1 signature; nothing is sent yet; the saved \
            \bundle is unsigned"
    it "says each signature it makes, with --trace how" $
        withStateRig $ \rig -> do
            (said, built) <- vaultRunAtTerminal rig ["--trace", "how"]
            built `shouldBe` True
            said
                `shouldSatisfy` any
                    ( \line ->
                        BS.isInfixOf "sign " line
                            && BS.isInfixOf "fee 1.000000 tADA" line
                    )
                    . BS.split 10
    it
        "ends a refused signing with a receipt naming the saved bundle, \
        \with nothing sent"
        $ withStateRig
        $ \rig -> do
            (refused, saved, asked) <- refusedSigning rig
            saved `shouldSatisfy` ((== 1) . length)
            asked `shouldBe` False
            case refused of
                CommandFailure ClientRefusal _ fields -> do
                    lookup "cause" fields
                        `shouldBe` Just (Aeson.String "signing-refused")
                    lookup "submissions" fields
                        `shouldBe` Just (Aeson.toJSON ([] :: [Aeson.Value]))
                    ( lookup "bundle" fields >>= \case
                            Aeson.Object bundle -> KeyMap.lookup "saved" bundle
                            _ -> Nothing
                        )
                        `shouldSatisfy` \case
                            Just (Aeson.String path) ->
                                any ((`T.isSuffixOf` path) . T.pack) saved
                            _ -> False
                other -> expectationFailure ("not refused for the signing: " <> show other)
    it
        "ends a signing that raises with a receipt naming the saved bundle, \
        \with nothing sent and none of the signer's words"
        $ withStateRig
        $ \rig -> do
            body <- payingItself rig
            let broken =
                    (rigWallet rig)
                        { walletSignBody = \_ -> error "a-word-of-the-signer"
                        }
                receiptPath = rigDir rig </> "receipt.json"
            code <- finish nullTracer "probe" (Just receiptPath) $ do
                (ended, _) <-
                    probeRun
                        rig
                        "raising"
                        (SignerVaultOpened (OpenedVault broken))
                        [pure body]
                either throwIO pure ended
            code `shouldBe` exitCodeOf ClientRefusal
            written <- BS.readFile receiptPath
            written
                `shouldNotSatisfy` BS.isInfixOf "a-word-of-the-signer"
            receipt <- case Aeson.decodeStrict written of
                Just (Aeson.Object o) -> pure o
                _ -> fail "the receipt is not a JSON object"
            KeyMap.lookup "reason" receipt
                `shouldBe` Just (Aeson.String "signing failed; nothing was sent")
            KeyMap.lookup "cause" receipt
                `shouldBe` Just (Aeson.String "signing-refused")
            KeyMap.lookup "submissions" receipt
                `shouldBe` Just (Aeson.toJSON ([] :: [Aeson.Value]))
            bundle <- case KeyMap.lookup "bundle" receipt of
                Just (Aeson.Object o) -> pure o
                _ -> fail "the receipt names no bundle"
            KeyMap.lookup "budget" bundle `shouldSatisfy` isJust
            saved <- case KeyMap.lookup "saved" bundle of
                Just (Aeson.String path) -> BS.readFile (T.unpack path)
                _ -> fail "the receipt names no saved bundle"
            KeyMap.lookup "hash" bundle
                `shouldBe` Just
                    ( Aeson.String . TE.decodeUtf8 . B16.encode . hashToBytes $
                        hashWith @Blake2b_256 id saved
                    )
            events <-
                BS.split 10 <$> BS.readFile (rigDir rig </> "raising.events")
            events `shouldSatisfy` elem "not signed"
            events `shouldSatisfy` notElem "signed"
            events `shouldSatisfy` notElem "told signed"
            filter ("asked " `BS.isPrefixOf`) events `shouldBe` []
    it "lets a cancellation raised while signing pass untouched" $
        withStateRig $ \rig -> do
            body <- payingItself rig
            let cancelled =
                    (rigWallet rig)
                        { walletSignBody = \_ -> throw UserInterrupt
                        }
            (ended, events) <-
                probeRun
                    rig
                    "cancelled"
                    (SignerVaultOpened (OpenedVault cancelled))
                    [pure body]
            either fromException (const Nothing) ended
                `shouldBe` Just UserInterrupt
            events `shouldSatisfy` elem "not signed"
            events `shouldSatisfy` notElem "signed"
            filter ("asked " `BS.isPrefixOf`) events `shouldBe` []
    it "says before it sends, at a terminal with no trace option" $
        withStateRig $ \rig -> do
            (said, built) <- vaultRunAtTerminal rig []
            built `shouldBe` True
            said `shouldSatisfy` BS.isInfixOf notice
            said
                `shouldSatisfy` BS.isInfixOf
                    "fees 1.000000 ADA; 0.000000 ADA leaves your wallet"
            said `shouldSatisfy` BS.isInfixOf "1/1 probe "
            let (before, after) = BS.breakSubstring ": signed" said
            before `shouldSatisfy` BS.isInfixOf notice
            after `shouldSatisfy` (not . BS.null)
    it "says none of it when standard error is redirected" $
        withStateRig $ \rig -> do
            (said, built) <- signingRun rig (vaultOf rig) False []
            built `shouldBe` True
            said `shouldNotSatisfy` BS.isInfixOf "nothing is sent yet"
            said `shouldNotSatisfy` BS.isInfixOf ": signed"
    it "on an export at a terminal, says the cost and no signature" $
        withStateRig $ \rig -> do
            let elsewhere' =
                    SignerExternal
                        (T.pack (bech32Address (walletAddr (rigWallet rig))))
                        (rigDir rig </> "exported.bundle")
            (said, built) <- signingRun rig elsewhere' True []
            built `shouldBe` True
            said `shouldSatisfy` BS.isInfixOf notice
            said `shouldNotSatisfy` BS.isInfixOf ": signed"
    it "says what is left when the send does not go through" $
        withStateRig $ \rig -> do
            (said, _) <- vaultRunAtTerminal rig []
            said
                `shouldSatisfy` BS.isInfixOf
                    "Running the command again is a new job"
    forM_
        [ ("--trace off", const ["--trace", "off"])
        , ("--trace-format json", const ["--trace-format", "json"])
        ,
            ( "--trace-to file:"
            , \rig -> ["--trace-to", "file:" <> rigDir rig </> "trace.log"]
            )
        ]
        $ \(label, asked) ->
            it ("does not say it with " <> label) $
                withStateRig $ \rig -> do
                    (said, built) <- vaultRunAtTerminal rig (asked rig)
                    built `shouldBe` True
                    said
                        `shouldNotSatisfy` BS.isInfixOf "nothing is sent yet"
                    said `shouldNotSatisfy` BS.isInfixOf ": signed"
                    said
                        `shouldNotSatisfy` BS.isInfixOf
                            "Running the command again"

{- | A packaged command that builds one transaction and signs it from the
rig's vault wallet, run through the entry point with these trace options and a
pseudo-terminal as its standard error: what the terminal received, and whether
the run saved its bundle, the step before it signs.
-}
vaultRunAtTerminal :: Rig -> [String] -> IO (BS.ByteString, Bool)
vaultRunAtTerminal rig = signingRun rig (vaultOf rig) True

{- | The same run for this signer, with a terminal or a file as its standard
error: what that received, and whether the run saved its bundle.
-}
signingRun
    :: Rig -> Signer -> Bool -> [String] -> IO (BS.ByteString, Bool)
signingRun rig signer atTerminal' options = do
    (input, held) : _ <- readWallet rig
    let dir = rigDir rig </> "notice"
        fee = Coin 1_000_000
        body =
            mkBasicTxBody
                & inputsTxBodyL .~ Set.singleton input
                & outputsTxBodyL
                    .~ StrictSeq.singleton
                        ( mkBasicTxOut
                            (walletAddr (rigWallet rig))
                            ((held ^. valueTxOutL) <-> inject fee)
                        )
                & feeTxBodyL .~ fee
        endpoint _ answer = answer (responseLBS status500 [] "")
        absent = HoldsToken applicationPolicy (AssetName "absent")
    let saidPath = rigDir rig </> "said"
    (far, errors) <-
        if atTerminal'
            then do
                (master, slave) <- openPseudoTerminal
                (,) . Just <$> fdToHandle master <*> fdToHandle slave
            else (,) Nothing <$> openFile saidPath WriteMode
    testWithApplication (pure endpoint) $ \port -> do
        let settings =
                WriteSettings
                    { writeProvider =
                        ProviderSettings
                            ( fromJust
                                (providerAddress ("http://127.0.0.1:" <> show port))
                            )
                            42
                            Nothing
                            Nothing
                    , writeSigner = signer
                    , writeConfirmTimeout = Nothing
                    }
            -- the send is bounded: what is read here is said before it
            sign env = do
                _ <-
                    timeout 30_000_000
                        . try @SomeException
                        $ withWrite env dir "probe" settings
                        $ \wc -> do
                            _ <-
                                sendStep wc "probe" ["wallet"] (const absent) $ \_ ->
                                    pure (mkBasicTx body, ())
                            pure (Aeson.object [])
                pure ExitSuccess
        _ <-
            runSingularVia
                (\tracer -> (envOf rig){envTracer = tracer})
                (signingApplication sign)
                (Just errors)
                []
                (["stand", "sign"] <> options)
        pure ()
    hClose errors
    said <- case far of
        Nothing -> BS.readFile saidPath
        Just terminal -> do
            let drain seen =
                    try @IOException (BS.hGetSome terminal 4096) >>= \case
                        Right chunk
                            | not (BS.null chunk) -> drain (seen <> chunk)
                        _ -> pure seen
            seen <- drain mempty
            hClose terminal
            pure seen
    wrote <- doesDirectoryExist (bodiesDir dir)
    saved <-
        if wrote
            then filter ("bundle-" `isPrefixOf`) <$> listDirectory (bodiesDir dir)
            else pure []
    pure (said, not (null saved))

{- | A run that builds one transaction and signs it from a vault whose key is
not the one its address names: the refusal it ends with, the bundles saved in
its folder and whether anything asked the provider's endpoint, where a signed
bundle is sent.
-}
refusedSigning :: Rig -> IO (CommandFailure, [FilePath], Bool)
refusedSigning rig = do
    (env, _) <- recordingEnv rig
    (input, held) : _ <- readWallet rig
    other <-
        either
            (fail . ("the other key: " <>))
            (pure . walletFromSignKey 42)
            (parseSignKey (B16.encode (BS.replicate 32 122)))
    let dir = rigDir rig </> "refused-signing"
        asked = rigDir rig </> "asked"
        fee = Coin 1_000_000
        body =
            mkBasicTxBody
                & inputsTxBodyL .~ Set.singleton input
                & outputsTxBodyL
                    .~ StrictSeq.singleton
                        ( mkBasicTxOut
                            (walletAddr (rigWallet rig))
                            ((held ^. valueTxOutL) <-> inject fee)
                        )
                & feeTxBodyL .~ fee
        endpoint request answer = do
            BS.appendFile asked (rawPathInfo request <> "\n")
            answer (responseLBS status500 [] "")
        absent = HoldsToken applicationPolicy (AssetName "absent")
        wallet =
            (rigWallet rig){walletSignBody = walletSignBody other}
    stopped <-
        testWithApplication (pure endpoint) $ \port ->
            try @CommandFailure
                $ withWrite
                    env
                    dir
                    "probe"
                    WriteSettings
                        { writeProvider =
                            ProviderSettings
                                ( fromJust
                                    (providerAddress ("http://127.0.0.1:" <> show port))
                                )
                                42
                                Nothing
                                Nothing
                        , writeSigner = SignerVaultOpened (OpenedVault wallet)
                        , writeConfirmTimeout = Nothing
                        }
                $ \wc -> do
                    _ <-
                        sendStep wc "probe" ["wallet"] (const absent) $ \_ ->
                            pure (mkBasicTx body, ())
                    pure (Aeson.object [])
    refused <- case stopped of
        Right printed -> fail ("not refused: " <> show printed)
        Left why -> pure why
    saved <-
        filter ("bundle-" `isPrefixOf`) <$> listDirectory (bodiesDir dir)
    reached <- doesFileExist asked
    pure (refused, saved, reached)

-- | An application whose one command is this run.
signingApplication :: (Env -> IO ExitCode) -> Packaged
signingApplication sign =
    neutralPackaged
        { packagedName = "standin"
        , packagedSummary = "A stand-in application."
        , packagedVersion = makeVersion [1]
        , packagedFooter = []
        , packagedGroups =
            [ AppGroup
                ["stand"]
                "Commands of the stand-in"
                ["The stand-in's own commands."]
            ]
        , packagedCommands =
            [ AppCommand
                { appGroup = ["stand"]
                , appLeaf =
                    Leaf
                        { leafName = "sign"
                        , leafSummary = "Sign one transaction from a vault"
                        , leafDescription = ["Builds one transaction and signs it."]
                        , leafShape = Each []
                        , leafWord = Nothing
                        , leafEnvironment = []
                        , leafExamples = []
                        , leafNotes = []
                        }
                , appReading = \_ _ _ -> pure sign
                }
            ]
        }

createAtTerminal
    :: Rig
    -> Env
    -> TxIn
    -> IO (ExitCode, Text, BS.ByteString, BS.ByteString)
createAtTerminal rig env seed = do
    let receiptPath = rigDir rig </> "terminal-receipt.json"
    command <-
        either (fail . show) pure $
            parseCommand
                ( commandLine
                    rig
                    "bob"
                    ( ["registry", "create"]
                        <> policyArgs
                        <> ["--seed", T.unpack (renderOutRef seed)]
                        <> externalArgs rig (rigDir rig </> "terminal.bundle")
                        <> ["--receipt", receiptPath]
                    )
                )
    ((code, printed), errors) <-
        withErrorsCaptured (rigDir rig </> "terminal.stderr") $
            atTerminal (runHosted standInHost "singular" env command)
    written <- BS.readFile receiptPath
    pure (code, TE.decodeUtf8 printed, errors, written)

stagedRefusalRows :: Spec
stagedRefusalRows = describe "a staged run that refuses after staging" $ do
    it
        "gives the command's reason in the receipt, with the key-file run's class, and claims nothing landed"
        $ withTightUnits
        $ \rig -> withTightUnits $ \other -> do
            signed <- keyFileCreate other
            fromMaybe "" (textAt "reason" (runReceipt signed))
                `shouldSatisfy` T.isInfixOf unitsCause
            let bundlePath = rigDir rig </> "tight.bundle"
            staged <- stagedCreate rig bundlePath
            textAt "reason" (runReceipt staged)
                `shouldBe` Just (stagedReason "registry create" unitsCause)
            stagedCount (runReceipt staged) `shouldBe` Just 1
            outcomeOf (runReceipt staged) `shouldBe` Just "client-refusal"
            runExit staged `shouldBe` ExitFailure 10
            valueAt "submissions" (runReceipt staged) `shouldBe` Nothing
            valueAt "submitted" (runReceipt staged) `shouldBe` Nothing
            doesFileExist bundlePath `shouldReturn` False
    it "says the command's reason on a terminal" $
        withTightUnits $
            \rig -> do
                seed : _ <- spareSeeds rig
                (env, _) <- recordingEnv rig
                (code, shown, _, _) <- createAtTerminal rig env seed
                code `shouldBe` ExitFailure 10
                shown
                    `shouldSatisfy` T.isInfixOf
                        ("reason: " <> stagedReason "registry create" unitsCause)
    it
        "keeps the reason when the payer cannot fund the step after the staged publication"
        $ withLowFunds
        $ \rig spend -> withLowFunds $ \other spendOther -> do
            signed <- createSpending other spendOther []
            short <- numberAt "shortfallLovelace" (runReceipt signed)
            short `shouldSatisfy` (> 0)
            textAt "shortfall" (runReceipt signed) `shouldBe` Just "payment"
            numberAt "fundingLovelace" (runReceipt signed)
                `shouldReturn` 2_000_000
            textAt "walletAddress" (runReceipt signed)
                `shouldBe` Just
                    (T.pack (bech32Address (walletAddr (rigWallet other))))
            signedCause <- fundsCause (runReceipt signed)
            fromMaybe "" (textAt "reason" (runReceipt signed))
                `shouldSatisfy` T.isInfixOf signedCause
            staged <-
                createSpending
                    rig
                    spend
                    (externalArgs rig (rigDir rig </> "low.bundle"))
            textAt "walletAddress" (runReceipt staged)
                `shouldBe` Just
                    (T.pack (bech32Address (walletAddr (rigWallet rig))))
            stagedSaid <- fundsCause (runReceipt staged)
            textAt "reason" (runReceipt staged)
                `shouldBe` Just (stagedReason "registry create" stagedSaid)
            numberAt "shortfallLovelace" (runReceipt staged)
                `shouldReturn` short
            stagedCount (runReceipt staged) `shouldBe` Just 1
            outcomeOf (runReceipt staged) `shouldBe` Just "client-refusal"
    -- The account of this failure is written for the key-file path: there the
    -- step it names was confirmed, is kept in the journal and is never sent
    -- again. None of that is so of a staged body.
    it
        "keeps the reason of a read-back failure and none of its claims that the step was confirmed, journalled or sent"
        $ withStateRig
        $ \rig -> do
            (env, sent) <- recordingEnv rig
            (input, held) : _ <- readWallet rig
            let owner = walletAddr (rigWallet rig)
                fee = Coin 1_000_000
                body =
                    mkBasicTxBody
                        & inputsTxBodyL .~ Set.singleton input
                        & outputsTxBodyL
                            .~ StrictSeq.singleton
                                (mkBasicTxOut owner ((held ^. valueTxOutL) <-> inject fee))
                        & feeTxBodyL .~ fee
                settings =
                    WriteSettings
                        { writeProvider =
                            ProviderSettings
                                (fromJust (providerAddress "http://fixture.invalid"))
                                42
                                Nothing
                                Nothing
                        , writeSigner =
                            SignerExternal
                                (T.pack (bech32Address owner))
                                (rigDir rig </> "probe.bundle")
                        , writeConfirmTimeout = Nothing
                        }
                absent = HoldsToken applicationPolicy (AssetName "absent")
            stopped <-
                try $
                    withWrite env (rigDir rig </> "probe") "probe" settings $ \wc -> do
                        (confirmed, ()) <-
                            sendStep wc "probe" ["wallet"] (const absent) $ \_ ->
                                pure (mkBasicTx body, ())
                        _ <- observeOutput wc "probe" confirmed 0 absent
                        pure Aeson.Null
            case stopped of
                Right printed -> expectationFailure ("not refused: " <> show printed)
                Left (CommandFailure c why fields) -> do
                    c `shouldBe` Partial
                    T.pack why
                        `shouldBe` stagedReason "probe" "probe output 0 is not live as built"
                    map fst fields `shouldContain` ["staged"]
            sent `shouldReturn` []
    it
        "says what the provider refused and carries none of the text it wrote, on every surface"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            (env, sent) <- refusingParametersOnceStaged rig (pure ())
            (code, shown, errors, written) <- createAtTerminal rig env seed
            events <- map renderJsonLine <$> readIORef (rigEvents rig)
            forM_ ([TE.encodeUtf8 shown, errors, written] <> events) $ \said ->
                said `shouldNotSatisfy` BS.isInfixOf stagedMarker
            events `shouldSatisfy` (not . null)
            let expected = stagedReason "registry create" withheldRefusal
            shown `shouldSatisfy` T.isInfixOf ("reason: " <> expected)
            case Aeson.decodeStrict written of
                Nothing -> expectationFailure "the receipt file is no document"
                Just receipt -> do
                    textAt "reason" receipt `shouldBe` Just expected
                    stagedCount receipt `shouldBe` Just 1
            code `shouldBe` ExitFailure 10
            sent `shouldReturn` []
    it
        "keeps the refusal, the staged list and the evidence when the journal cannot be read after it"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            let state = rigDir rig </> "bob"
                spoil dirs =
                    forM_ dirs $ \dir ->
                        BS.writeFile (journalPath dir) "no journal line\n"
            (env, sent) <-
                refusingParametersOnceStaged rig $
                    sessionDirectories state >>= spoil
            (code, _, _, written) <- createAtTerminal rig env seed
            spoiled <- sessionDirectories state
            spoiled `shouldSatisfy` (not . null)
            forM_ spoiled $ \dir ->
                readJournal dir `shouldThrow` anyErrorCall
            case Aeson.decodeStrict written of
                Nothing -> expectationFailure "the receipt file is no document"
                Just receipt -> do
                    textAt "reason" receipt
                        `shouldBe` Just
                            (stagedReason "registry create" withheldRefusal)
                    stagedCount receipt `shouldBe` Just 1
                    valueAt "sessionEvidence" receipt
                        `shouldSatisfy` maybe
                            False
                            (BS.isInfixOf recordedSession . LBS.toStrict . Aeson.encode)
                    valueAt "journalUnread" receipt `shouldSatisfy` isJust
            code `shouldBe` ExitFailure 10
            sent `shouldReturn` []
    -- The build succeeds; only the journal is spoiled, so the run must stop
    -- before its bundle is signed, sent or written.
    it
        "refuses a vault run whose journal cannot be read, before anything is signed or sent"
        $ withStateRig
        $ \rig -> do
            SpoiledRun refused requests saved sent <-
                runWithSpoiledJournal rig $
                    SignerVaultOpened (OpenedVault (rigWallet rig))
            refused `shouldSatisfy` isInfixOf "journal line does not decode"
            requests `shouldBe` False
            saved `shouldBe` []
            sent `shouldBe` []
    it
        "refuses a run for a signer elsewhere whose journal cannot be read, and writes no bundle file"
        $ withStateRig
        $ \rig -> do
            let bundlePath = rigDir rig </> "spoiled.bundle"
            SpoiledRun refused requests saved sent <-
                runWithSpoiledJournal rig $
                    SignerExternal
                        (T.pack (bech32Address (walletAddr (rigWallet rig))))
                        bundlePath
            refused `shouldSatisfy` isInfixOf "journal line does not decode"
            doesFileExist bundlePath `shouldReturn` False
            requests `shouldBe` False
            saved `shouldBe` []
            sent `shouldBe` []
    -- A standing assertion, not one seen red: the trace carries a refusal's
    -- kind and never its reason text.
    it
        "writes the key-file run's refusal line in the trace, and no line says a staged body landed"
        $ withTightUnits
        $ \rig -> withTightUnits $ \other -> do
            signed <- keyFileCreate other
            staged <- stagedCreate rig (rigDir rig </> "trace.bundle")
            refusalLines staged `shouldSatisfy` ((== 1) . length)
            refusalLines staged `shouldBe` refusalLines signed
            forM_ (runEvents staged) $ \event ->
                forM_ ["tx-signed", "tx-submitted", "tx-confirmed"] $ \name ->
                    renderJsonLine event
                        `shouldNotSatisfy` BS.isInfixOf name
    -- A standing assertion: before anything is staged the reason is untouched.
    it "leaves a refusal before anything is staged as the key-file run's" $
        withStateRig $
            \rig -> withStateRig $ \other -> do
                forM_ [rig, other] $ \each ->
                    advanceChain (rigChain each) $ \facts ->
                        facts
                            { csPParams = csPParams facts & ppMaxTxSizeL .~ 100
                            }
                signed <- keyFileCreate other
                staged <- stagedCreate rig (rigDir rig </> "first.bundle")
                textAt "reason" (runReceipt staged)
                    `shouldBe` textAt "reason" (runReceipt signed)
                textAt "reason" (runReceipt staged) `shouldSatisfy` (/= Nothing)
                valueAt "staged" (runReceipt staged) `shouldBe` Nothing
                runExit staged `shouldBe` runExit signed

-- ---------------------------------------------------------
-- Interrupted commands
-- ---------------------------------------------------------

-- | The provider's discovery evidence, distinct from the final source.
discovery :: Text -> [Aeson.Value] -> Aeson.Value
discovery status candidates =
    Aeson.object
        [ "status" Aeson..= status
        , "candidates" Aeson..= candidates
        ]

candidate :: TxIn -> Maybe Text -> Text -> Text -> Aeson.Value
candidate ref found expected verdict =
    Aeson.object
        [ "reference" Aeson..= renderOutRef ref
        , "foundHash" Aeson..= found
        , "expectedHash" Aeson..= expected
        , "verdict" Aeson..= verdict
        ]

interruptionRows :: Spec
interruptionRows = describe "an interrupted creation" $ do
    it
        "keeps the transaction when the node's answer is lost after it took it, and the next command observes it once and sends nothing again"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            first : second : _ <- spareSeeds rig
            -- the publication is submission one, the creation is submission two
            (env, sent) <-
                answeringWith rig (\n -> if n == 2 then Just True else Nothing)
            r <-
                runState
                    rig
                    env
                    "alice"
                    "lost answer"
                    ["--seed", T.unpack (renderOutRef first)]
            runExit r `shouldBe` ExitFailure 15
            outcomeOf (runReceipt r) `shouldBe` Just "partial"
            transactions <- sent
            length transactions `shouldBe` 2
            let lostTx = txIdHex (transactions !! 1)
            lookup
                "create"
                [(s, t) | (s, t, _, _) <- submissionsOf (runReceipt r)]
                `shouldBe` Just lostTx
            entries <- creationJournal rig "alice" script
            [ journalTxId e
              | e <- entries
              , journalStep e == "create"
              , journalEvent e == "prepared"
              ]
                `shouldBe` [lostTx]
            -- the next creation, of another registry, finds the chain holds it
            (env2, sent2) <- recordingEnv rig
            r2 <-
                runState
                    rig
                    env2
                    "alice"
                    "next"
                    ["--seed", T.unpack (renderOutRef second)]
            outcomeOf (runReceipt r2) `shouldBe` Just "success"
            later <- creationJournal rig "alice" script
            length
                [ e | e <- later, journalTxId e == lostTx, journalEvent e == "observed"
                ]
                `shouldBe` 1
            length
                [ e | e <- later, journalTxId e == lostTx, journalEvent e == "prepared"
                ]
                `shouldBe` 1
            submitted <- sent2
            map txIdHex submitted `shouldNotContain` [lostTx]
            length submitted `shouldBe` 1
            states <- outputsFor rig (HoldingAsset (tokenOfSeed script first))
            length states `shouldBe` 1

    it
        "keeps the transaction when the node never saw it, and the next command is refused naming it and sends nothing"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            first : second : _ <- spareSeeds rig
            (env, sent) <-
                answeringWith rig (\n -> if n == 2 then Just False else Nothing)
            r <-
                runState
                    rig
                    env
                    "alice"
                    "never saw"
                    ["--seed", T.unpack (renderOutRef first)]
            outcomeOf (runReceipt r) `shouldBe` Just "partial"
            transactions <- sent
            let lostTx = txIdHex (transactions !! 1)
            (env2, sent2) <- recordingEnv rig
            r2 <-
                runState
                    rig
                    env2
                    "alice"
                    "refused"
                    ["--seed", T.unpack (renderOutRef second)]
            outcomeOf (runReceipt r2) `shouldBe` Just "partial"
            runExit r2 `shouldBe` ExitFailure 15
            fromMaybe "" (textAt "reason" (runReceipt r2))
                `shouldSatisfy` T.isInfixOf lostTx
            sent2 `shouldReturn` []
            entries <- creationJournal rig "alice" script
            [ journalTxId e
              | e <- entries
              , journalEvent e == "prepared"
              , journalStep e == "create"
              ]
                `shouldBe` [lostTx]
            states <- outputsFor rig (HoldingAsset (tokenOfSeed script first))
            states `shouldSatisfy` null

    it
        "reports the provider's uncertain outcome as a submission that may or may not have been accepted, never as a ledger refusal"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            first : _ <- spareSeeds rig
            (env, sent) <-
                answeringSecondAs
                    rig
                    (Cage.SubmitUncertain "refused after 2 attempts: BadInputsUTxO")
            r <-
                runState
                    rig
                    env
                    "alice"
                    "uncertain"
                    ["--seed", T.unpack (renderOutRef first)]
            runExit r `shouldBe` ExitFailure 15
            outcomeOf (runReceipt r) `shouldBe` Just "partial"
            _ : created : _ <- sent
            let createdTx = txIdHex created
            fromMaybe "" (textAt "reason" (runReceipt r))
                `shouldSatisfy` ( \reason ->
                                    all
                                        (`T.isInfixOf` reason)
                                        [createdTx, "may or may not", "BadInputsUTxO"]
                                )
            entries <- creationJournal rig "alice" script
            [ journalEvent e
              | e <- entries
              , journalStep e == "create"
              , journalTxId e == createdTx
              ]
                `shouldBe` ["prepared", "submit-unknown"]
            -- the trace says the outcome is not known, in its verdict and its words
            let refusals =
                    [ (k, Trace.renderText t)
                    | t@(Trace.Trace _ (Trace.What (Trace.Refused k _))) <- runEvents r
                    ]
                verdicts =
                    [ Trace.submitVerdict x
                    | Trace.Trace _ (Trace.How (Trace.Tx x@Trace.TxSubmitted{})) <-
                        runEvents r
                    ]
            map fst refusals `shouldBe` [Trace.OutcomeNotKnown]
            [ T.isInfixOf "outcome is not known" line
              | (_, Just line) <- refusals
              ]
                `shouldBe` [True]
            [ T.isInfixOf "refused" line
              | (_, Just line) <- refusals
              ]
                `shouldBe` [False]
            drop (length verdicts - 1) verdicts `shouldBe` [Trace.SubmitNotKnown]

    it
        "keeps the chain service's words out of the receipt, the journal and the trace of a refused submission, and names the failures"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            first : _ <- spareSeeds rig
            (env, _) <-
                answeringSecondBy rig (refusedByTheService markedRefusal)
            r <-
                runState
                    rig
                    env
                    "alice"
                    "refused"
                    ["--seed", T.unpack (renderOutRef first)]
            entries <- creationJournal rig "alice" script
            let surfaces =
                    [ ("receipt", LBS.toStrict (Aeson.encode (runReceipt r)))
                    , ("journal", TE.encodeUtf8 (T.pack (show entries)))
                    ,
                        ( "trace"
                        , BS.concat (map renderJsonLine (runEvents r))
                        )
                    ]
            forM_ surfaces $ \(surface, bytes) -> do
                (surface, "MARKED" `BS.isInfixOf` bytes)
                    `shouldBe` (surface :: String, False)
            forM_ (take 2 surfaces) $ \(surface, bytes) ->
                (surface, "BadInputsUTxO" `BS.isInfixOf` bytes)
                    `shouldBe` (surface, True)

    it "prints none of the chain service's words at a terminal" $
        withStateRig $ \rig -> do
            first : _ <- spareSeeds rig
            (env, _) <-
                answeringSecondBy rig (refusedByTheService markedRefusal)
            let receiptPath = rigDir rig </> "refused-receipt.json"
            command <-
                either (fail . show) pure $
                    parseCommand
                        ( commandLine
                            rig
                            "alice"
                            ( ["registry", "create"]
                                <> policyArgs
                                <> ["--seed", T.unpack (renderOutRef first)]
                                <> ["--receipt", receiptPath]
                            )
                        )
            ((_, printed), errors) <-
                withErrorsCaptured (rigDir rig </> "refused.stderr") $
                    atTerminal
                        (runHosted standInHost "singular" env command)
            let shown = printed <> errors
            ("MARKED" `BS.isInfixOf` shown) `shouldBe` False
            ("BadInputsUTxO" `BS.isInfixOf` shown) `shouldBe` True

    it
        "journals a redirected submission once as prepared and once as not known, and sends it no further"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            first : _ <- spareSeeds rig
            withFakeService (\_ _ -> respond 200 [] "{}") $ \elsewhere followed ->
                withFakeService
                    ( \_ _ ->
                        respond
                            307
                            [("location", elsewhere <> "/submittx")]
                            ""
                    )
                    $ \url asked -> do
                        (env, sent) <- submittingThrough rig url
                        r <-
                            runState
                                rig
                                env
                                "alice"
                                "redirected"
                                ["--seed", T.unpack (renderOutRef first)]
                        runExit r `shouldBe` ExitFailure 15
                        outcomeOf (runReceipt r) `shouldBe` Just "partial"
                        [transaction] <- sent
                        let identity = txIdHex transaction
                        fromMaybe "" (textAt "reason" (runReceipt r))
                            `shouldSatisfy` ( \reason ->
                                                all
                                                    (`T.isInfixOf` reason)
                                                    [ identity
                                                    , "may or may not"
                                                    , "redirect"
                                                    ]
                                            )
                        entries <- creationJournal rig "alice" script
                        [ journalEvent e
                          | e <- entries
                          , journalTxId e == identity
                          ]
                            `shouldBe` ["prepared", "submit-unknown"]
                        [ (tx, met, observed)
                          | (_, tx, met, observed) <- submissionsOf (runReceipt r)
                          ]
                            `shouldBe` [(identity, Just "unknown", False)]
                        [ Trace.submitVerdict x
                          | Trace.Trace _ (Trace.How (Trace.Tx x@Trace.TxSubmitted{})) <-
                                runEvents r
                          ]
                            `shouldBe` [Trace.SubmitNotKnown]
                        [ k
                          | Trace.Trace _ (Trace.What (Trace.Refused k _)) <-
                                runEvents r
                          ]
                            `shouldBe` [Trace.OutcomeNotKnown]
                        map seenPath <$> asked `shouldReturn` ["/submittx"]
                        map seenPath <$> followed `shouldReturn` []

    forM_
        [
            ( "ends partial, not known, when the service's relay cannot reach its node"
            , relayAnswer
            , "partial"
            , ["prepared", "submit-unknown"]
            , "unknown"
            )
        ,
            ( "control: is a ledger refusal when the service's node judged it"
            , validationAnswer
            , "ledger-refusal"
            , ["prepared", "rejected"]
            , "rejected"
            )
        ]
        $ \(name, answer, outcome, journalled, met) ->
            it name $ withStateRig $ \rig -> do
                script <- stateScriptOf rig
                first : _ <- spareSeeds rig
                withFakeService
                    ( \_ _ ->
                        respond
                            400
                            [("content-type", "application/json")]
                            answer
                    )
                    $ \url asked -> do
                        (env, sent) <- submittingThrough rig url
                        r <-
                            runState
                                rig
                                env
                                "alice"
                                "answered 400"
                                ["--seed", T.unpack (renderOutRef first)]
                        outcomeOf (runReceipt r) `shouldBe` Just outcome
                        [transaction] <- sent
                        [ (tx, reported)
                          | (_, tx, reported, _) <- submissionsOf (runReceipt r)
                          ]
                            `shouldBe` [(txIdHex transaction, Just met)]
                        entries <- creationJournal rig "alice" script
                        [ journalEvent e
                          | e <- entries
                          , journalTxId e == txIdHex transaction
                          ]
                            `shouldBe` journalled
                        map seenPath <$> asked `shouldReturn` ["/submittx"]

    it
        "ends the transaction an hour past the tip, and declares it excluded once the tip reaches that bound, so the next command goes on"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            first : _ <- spareSeeds rig
            (env, sent) <-
                answeringWith rig (\n -> if n == 2 then Just False else Nothing)
            r <-
                runState
                    rig
                    env
                    "alice"
                    "never saw"
                    ["--seed", T.unpack (renderOutRef first)]
            outcomeOf (runReceipt r) `shouldBe` Just "partial"
            lost <- (!! 1) <$> sent
            -- The lost body was never applied: the tip is where it was built.
            (_, later) <- viewing rig hourPastTip
            let lostTx = txIdHex lost
                bound = snd (validityOf lost)
                excluded =
                    length
                        . filter
                            ( \e ->
                                journalTxId e == lostTx
                                    && journalEvent e == "excluded"
                            )
                        <$> creationJournal rig "alice" script
            -- A body with no bound is never beyond it: jump far past the hour.
            forM_ bound $ \upper -> do
                jumpChainTo (rigChain rig) (SlotNo (unSlotNo upper - 1))
                (envBefore, sentBefore) <- recordingEnv rig
                stopped <-
                    runState
                        rig
                        envBefore
                        "alice"
                        "before the bound"
                        ["--seed", T.unpack (renderOutRef first)]
                outcomeOf (runReceipt stopped) `shouldBe` Just "partial"
                sentBefore `shouldReturn` []
                excluded `shouldReturn` 0
            jumpChainTo
                (rigChain rig)
                (fromMaybe (SlotNo (unSlotNo later + 100_000)) bound)
            (envAfter, _) <- recordingEnv rig
            next <-
                runState
                    rig
                    envAfter
                    "alice"
                    "at the bound"
                    ["--seed", T.unpack (renderOutRef first)]
            outcomeOf (runReceipt next) `shouldBe` Just "success"
            excluded `shouldReturn` 1
            bound `shouldBe` Just later

    it
        "keeps the transaction when the command is cancelled while it sends, and nothing is sent again"
        $ withStateRig
        $ \rig -> do
            script <- stateScriptOf rig
            first : second : _ <- spareSeeds rig
            reached <- newEmptyMVar
            count <- newIORef (0 :: Int)
            let caps = capabilities rig
                stalling =
                    caps
                        { capSubmit = \signed -> do
                            modifyIORef' count (+ 1)
                            here <- readIORef count
                            if here == 2
                                then do
                                    putMVar reached (signedTx signed)
                                    threadDelay maxBound
                                    capSubmit caps signed
                                else capSubmit caps signed
                        }
                env = (envOf rig){envWrites = \_ k -> k stalling}
            running <-
                async
                    ( runState
                        rig
                        env
                        "alice"
                        "cancelled"
                        ["--seed", T.unpack (renderOutRef first)]
                    )
            reachedOrEnded <- race (takeMVar reached) (waitCatch running)
            held <- case reachedOrEnded of
                Left signed -> pure signed
                Right ended ->
                    fail
                        ( "the command ended before it sent its creation: "
                            <> either show (const "with a receipt") ended
                        )
            cancel running
            _ <- waitCatch running
            let cancelledTx = txIdHex held
            entries <- creationJournal rig "alice" script
            [ journalTxId e
              | e <- entries
              , journalStep e == "create"
              , journalEvent e == "prepared"
              ]
                `shouldBe` [cancelledTx]
            (env2, sent2) <- recordingEnv rig
            r2 <-
                runState
                    rig
                    env2
                    "alice"
                    "after cancel"
                    ["--seed", T.unpack (renderOutRef second)]
            outcomeOf (runReceipt r2) `shouldBe` Just "partial"
            fromMaybe "" (textAt "reason" (runReceipt r2))
                `shouldSatisfy` T.isInfixOf cancelledTx
            sent2 `shouldReturn` []

-- | The address of a payment key, produced from its hash, never typed.
aWalletAddress :: String
aWalletAddress =
    bech32Address (addrFromKeyHashBytes Testnet (BS.replicate 28 0x5a))

-- ---------------------------------------------------------
-- The session evidence in the staged receipt
-- ---------------------------------------------------------

evidenceRows :: Spec
evidenceRows = describe "the receipt of a staged create carries the session evidence" $ do
    it
        "after a bundle written for a signer elsewhere: the sessions the run observed, with their facts as recorded"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            (env, recorded) <- factRecordingEnv rig
            r <-
                runState
                    rig
                    env
                    "bob"
                    "evidence success"
                    ( ["--seed", T.unpack (renderOutRef seed)]
                        <> externalArgs rig (rigDir rig </> "evidence.bundle")
                    )
            outcomeOf (runReceipt r) `shouldBe` Just "waiting-for-signatures"
            facts <- recorded
            facts `shouldSatisfy` (not . null)
            shouldCarryEvidence
                (valueAt "sessionEvidence" (runReceipt r))
                (evidenceOf facts [])
            map factVerdict facts `shouldSatisfy` all (== "Unverified")
            forM_ ["bundle", "command", "expected", "outcome"] $ \field ->
                valueAt field (runReceipt r) `shouldSatisfy` (/= Nothing)
    it
        "after a refusal that follows reads: the evidence observed up to the refusal"
        $ withStateRig
        $ \rig -> do
            (env, recorded) <- factRecordingEnv rig
            r <-
                runState
                    rig
                    env
                    "bob"
                    "evidence refusal"
                    ( ["--seed", replicate 64 'a' <> "#1"]
                        <> externalArgs rig (rigDir rig </> "refused.bundle")
                    )
            outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
            textAt "reason" (runReceipt r) `shouldSatisfy` (/= Nothing)
            facts <- recorded
            facts `shouldSatisfy` (not . null)
            shouldCarryEvidence
                (valueAt "sessionEvidence" (runReceipt r))
                (evidenceOf facts [])
    it
        "as null, and not as an empty list of facts, when the run recorded no fact"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            (env, _) <- recordingEnv rig
            r <-
                runState
                    rig
                    env
                    "bob"
                    "evidence none"
                    ( ["--seed", T.unpack (renderOutRef seed)]
                        <> externalArgs rig (rigDir rig </> "none.bundle")
                    )
            outcomeOf (runReceipt r) `shouldBe` Just "waiting-for-signatures"
            valueAt "sessionEvidence" (runReceipt r) `shouldBe` Just Aeson.Null
    it
        "as null when the command refuses before it acquires a session: the neutral program composes no application and cannot make a creation"
        $ withStateRig
        $ \rig -> do
            (env, _) <- recordingEnv rig
            r <-
                runViaHost
                    neutralHost
                    rig
                    env
                    "registry"
                    "no session"
                    ( ["registry", "create"]
                        <> policyArgs
                        <> externalArgs rig (rigDir rig </> "no-session.bundle")
                    )
            outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
            maybe "" T.unpack (textAt "reason" (runReceipt r))
                `shouldContain` "needs an application"
            valueAt "sessionEvidence" (runReceipt r) `shouldBe` Just Aeson.Null
    it
        "keeps every field the receipt had, for a bundle and for a refusal: the evidence is an added field"
        $ withStateRig
        $ \rig -> do
            seed : _ <- spareSeeds rig
            (env, _) <- recordingEnv rig
            bundled <-
                runState
                    rig
                    env
                    "bob"
                    "fields success"
                    ( ["--seed", T.unpack (renderOutRef seed)]
                        <> externalArgs rig (rigDir rig </> "fields.bundle")
                    )
            runExit bundled `shouldBe` ExitFailure 19
            forM_ ["bundle", "command", "expected", "outcome"] $ \field ->
                valueAt field (runReceipt bundled) `shouldSatisfy` (/= Nothing)
            refused <-
                runState
                    rig
                    env
                    "alice"
                    "fields refusal"
                    ( ["--seed", replicate 64 'a' <> "#1"]
                        <> externalArgs rig (rigDir rig </> "fields-refused.bundle")
                    )
            outcomeOf (runReceipt refused) `shouldBe` Just "client-refusal"
            forM_ ["command", "outcome", "reason"] $ \field ->
                valueAt field (runReceipt refused) `shouldSatisfy` (/= Nothing)
    describe
        "after a refusal at the startup read of the ordinary write environment"
        $ do
            it
                "the command ends as node-unavailable and its receipt names the read the provider refused"
                $ withStateRig
                $ \rig -> forM_
                    (startupAnswers <> [answer | (answer, _, _) <- refusedTwoXx])
                    $ \answer -> do
                        startup <- refusedAtStartup rig answer
                        startupExit startup `shouldBe` ExitFailure 12
                        outcomeOf (startupReceipt startup)
                            `shouldBe` Just "node-unavailable"
                        session <- startupSession startup
                        case [ source
                             | source <- fromMaybe [] (elementsAt "rawSources" session)
                             , textAt "call" source == Just "protocol-parameters"
                             ] of
                            [source] -> do
                                textAt "outcome" source `shouldBe` Just "refused"
                                textAt "reason" source `shouldBe` Just "unavailable"
                                -- the bytes of the answer are not observable
                                forM_ ["result", "bodyHex", "headers", "bytes"] $
                                    \field -> valueAt field source `shouldBe` Nothing
                            other ->
                                fail
                                    ( "not one record of the startup read: "
                                        <> show (length other)
                                    )
            it
                "the evidence is of the session the provider opened: its identity, binding and network"
                $ withStateRig
                $ \rig -> forM_ startupAnswers $ \answer -> do
                    startup <- refusedAtStartup rig answer
                    (opened, binding) <- case openedSessions startup of
                        [one] -> pure one
                        other ->
                            fail
                                ( "the provider opened "
                                    <> show (length other)
                                    <> " sessions, not one"
                                )
                    session <- startupSession startup
                    textAt "session" session `shouldBe` Just opened
                    (valueAt "binding" session >>= textAt "kind")
                        `shouldBe` Just binding
                    valueAt "networkMagic" session
                        `shouldBe` Just (Aeson.toJSON servedMagic)
                    forM_ (fromMaybe [] (elementsAt "facts" session)) $ \fact -> do
                        textAt "session" fact `shouldBe` Just opened
                        valueAt "binding" fact
                            `shouldBe` valueAt "binding" session
                    forM_ (fromMaybe [] (elementsAt "rawSources" session)) $ \source ->
                        textAt "session" source `shouldBe` Just opened
            it
                "the evidence's facts are the reads the session made, and a refusal is stated by its kind alone, whatever the service answered"
                $ withStateRig
                $ \rig -> forM_ startupAnswers $ \answer -> do
                    startup <- refusedAtStartup rig answer
                    (opened, _) <- case openedSessions startup of
                        [one] -> pure one
                        other ->
                            fail
                                ( "the provider opened "
                                    <> show (length other)
                                    <> " sessions, not one"
                                )
                    session <- startupSession startup
                    -- the provider's own account of the session's reads, as the
                    -- narrated trace wrote them while the command ran
                    read' <- case failedReads opened startup of
                        [one] -> pure one
                        other ->
                            fail
                                ( "not one failed provider read in the session: "
                                    <> show (length other)
                                )
                    textAt "name" read' `shouldBe` Just "protocolParameters"
                    textAt "errorClass" read' `shouldBe` Just "ProviderUnavailable"
                    textAt "refusal" read' `shouldBe` Just withheldRefusal
                    case fromMaybe [] (elementsAt "facts" session) of
                        [fact] -> do
                            textAt "query" fact
                                `shouldBe` lookup "protocolParameters" factLabels
                            textAt "verdict" fact `shouldBe` Just "Refused"
                            valueAt "value" fact
                                `shouldBe` Just
                                    (Aeson.object ["refusal" Aeson..= withheldRefusal])
                        other ->
                            fail
                                ( "not one fact of the session: "
                                    <> show (length other)
                                )
            it
                "the public trace and receipt carry the kind of a refusal and none of the text the service sent, whether the status refuses the answer or the client does"
                $ withStateRig
                $ \rig ->
                    forM_
                        ( [ (startupAnswers !! 1, marker403)
                          , (serverFailing, marker500)
                          ]
                            <> [(answer, marker) | (answer, _, marker) <- refusedTwoXx]
                        )
                        $ \(answer, marker) -> do
                            startup <- refusedAtStartup rig answer
                            startupExit startup `shouldBe` ExitFailure 12
                            -- everything public the command wrote: the receipt as printed,
                            -- and every line of the narrated trace
                            absentFromPublic startup marker
                            maybe "" T.unpack (textAt "reason" (startupReceipt startup))
                                `shouldContain` T.unpack withheldRefusal
            it
                "an unreadable token file ends the command as node-unavailable, naming the failure and none of the file's path or the exception's text"
                $ withStateRig
                $ \rig -> do
                    let unreadable =
                            rigDir rig
                                </> T.unpack (TE.decodeUtf8 markerTokenPath)
                                </> "token"
                    startup <-
                        refusedAtStartupWith
                            rig
                            ["--koios-token-file", unreadable]
                            startupShape
                    startupExit startup `shouldBe` ExitFailure 12
                    outcomeOf (startupReceipt startup)
                        `shouldBe` Just "node-unavailable"
                    absentFromPublic startup markerTokenPath
                    maybe "" T.unpack (textAt "reason" (startupReceipt startup))
                        `shouldContain` "the token file (not shown) cannot be read"
            it
                "a time source that cannot be read leaves the public evidence the class of its failure and none of the path or the exception's text"
                $ withStateRig
                $ \rig -> do
                    let missing =
                            rigDir rig </> T.unpack (TE.decodeUtf8 markerTimePath)
                    startup <-
                        refusedAtStartupWith
                            rig
                            ["--network-time", missing]
                            startupShape
                    absentFromPublic startup markerTimePath
                    refusals <- timeSourceRefusals startup
                    refusals `shouldSatisfy` ((== 1) . length)
                    forM_ refusals $ \refusal ->
                        refusal `shouldSatisfy` T.isPrefixOf "BackendReadFailure"
            it
                "a time source whose manifest is no document leaves the public evidence the class of its failure and none of the file's text"
                $ withStateRig
                $ \rig -> do
                    let directory = rigDir rig </> "time-garbled"
                    createDirectoryIfMissing True directory
                    BS.writeFile
                        (directory </> "time-manifest.json")
                        (markerManifest <> " is not a document")
                    BS.writeFile (directory </> "shelley-genesis.json") ""
                    BS.writeFile (directory </> "era-history.cbor") ""
                    startup <-
                        refusedAtStartupWith
                            rig
                            ["--network-time", directory]
                            startupShape
                    absentFromPublic startup markerManifest
                    refusals <- timeSourceRefusals startup
                    refusals `shouldSatisfy` ((== 1) . length)
                    forM_ refusals $ \refusal ->
                        refusal `shouldSatisfy` T.isPrefixOf "NetworkTimeRefusal"
    describe
        "after a protocol parameters read that succeeds and a time source that is read and then refused"
        $ do
            forM_ rejectedSources $ \(title, rejection) ->
                it title $ withStateRig $ \rig -> do
                    packaged <- networkDataFile "preprod"
                    let directory = rigDir rig </> "time-rejected"
                    createDirectoryIfMissing True directory
                    forM_ timeFiles $ \name ->
                        BS.readFile (packaged </> name)
                            >>= BS.writeFile (directory </> name)
                    rejected <- rejection directory
                    startup <- startedOverRecording rig ["--network-time", directory]
                    startupExit startup `shouldBe` ExitFailure 12
                    outcomeOf (startupReceipt startup)
                        `shouldBe` Just "node-unavailable"
                    -- nothing of the rejected files, in any form the evidence
                    -- could take, is in the receipt as printed or in any trace line
                    forM_ rejected $ \bytes -> do
                        absentFromPublic startup bytes
                        absentFromPublic startup (base64 bytes)
                    -- the read of the protocol parameters did succeed, and it is
                    -- still on record
                    sources <- allRawSources startup
                    [ textAt "outcome" source
                      | source <- sources
                      , textAt "call" source == Just "protocol-parameters"
                      ]
                        `shouldBe` [Just "answered"]
                    -- the refusal is the class, and the source is not published
                    [textAt "kind" source | source <- sources]
                        `shouldNotSatisfy` elem (Just "raw-time")
                    timeSourceRefusals startup `shouldReturn` ["NetworkTimeRefusal"]
            it "keeps the raw time of a source that validates" $ withStateRig $ \rig -> do
                packaged <- networkDataFile "preprod"
                startup <- startedOverRecording rig ["--network-time", packaged]
                sources <- allRawSources startup
                genesis <- BS.readFile (packaged </> "shelley-genesis.json")
                eras <- BS.readFile (packaged </> "era-history.cbor")
                case [source | source <- sources, textAt "kind" source == Just "raw-time"] of
                    source : _ -> do
                        textAt "genesisHex" source
                            `shouldBe` Just (TE.decodeUtf8 (B16.encode genesis))
                        textAt "eraHistoryCbor" source
                            `shouldBe` Just (TE.decodeUtf8 (B16.encode eras))
                    [] -> expectationFailure "a source that validates published no raw time"

-- | What a command publishes of a read the provider refused as unavailable.
withheldRefusal :: Text
withheldRefusal = "ProviderUnavailable <not published>"

{- | How the service answers the startup read of the protocol parameters: a
well-formed answer of another shape, and an error body. They leave different
refusals.
-}
startupAnswers :: [(Int, BS.ByteString)]
startupAnswers =
    [ startupShape
    , (403, "<html>" <> marker403 <> " the service says no</html>")
    ]

-- | A well-formed answer of another shape than the protocol parameters.
startupShape :: (Int, BS.ByteString)
startupShape = (200, "[{\"not\":\"protocol parameters\"}]")

{- | Answers of status 2xx that the client refuses, each with the safe reason
its refusal keeps and the text it carries: a body that is no document, a
partial answer to a request that does not page, and a document of another
shape.
-}
refusedTwoXx :: [((Int, BS.ByteString), Text, BS.ByteString)]
refusedTwoXx =
    [
        ( (200, "<html>" <> marker200 <> "</html>")
        , "Undecodable"
        , marker200
        )
    ,
        ( (206, "[{\"not\":\"" <> marker206 <> "\"}]")
        , "IncompletePage PageCutOff"
        , marker206
        )
    ,
        ( (200, "[{\"not\":\"" <> markerShape <> "\"}]")
        , "Undecodable"
        , markerShape
        )
    ]

{- | A failing service. The transport retries it before it gives up, so it
answers in seconds: it is run once, by the example that needs a server error.
-}
serverFailing :: (Int, BS.ByteString)
serverFailing = (500, "{\"detail\":\"" <> marker500 <> "\"}")

-- | Harmless synthetic text the service sends in its refusals.
marker403
    , marker500
    , marker200
    , marker206
    , markerShape
        :: BS.ByteString
marker403 = "SYNTHETIC-BODY-MARKER-403-9f31c2"
marker500 = "SYNTHETIC-BODY-MARKER-500-ab47d0"
marker200 = "SYNTHETIC-BODY-MARKER-200-61c0e8"
marker206 = "SYNTHETIC-BODY-MARKER-206-3d9b54"
markerShape = "SYNTHETIC-BODY-MARKER-SHAPE-7e2a19"

-- | Harmless synthetic text in a local path and in a local file's content.
markerTokenPath, markerTimePath, markerManifest :: BS.ByteString
markerTokenPath = "SYNTHETIC-PATH-MARKER-TOKEN-c41f07"
markerTimePath = "SYNTHETIC-PATH-MARKER-TIME-92be6d"
markerManifest = "SYNTHETIC-MANIFEST-d57a30"

-- | The network magic the loopback service serves and the command is told.
servedMagic :: Int
servedMagic = 42

{- | The label a receipt gives the fact of a provider read, by the name of the
call the provider traces for it.
-}
factLabels :: [(Text, Text)]
factLabels = [("protocolParameters", "Protocol parameters")]

{- | The ordinary staged create over the shipping provider environment and a
loopback server that answers the startup read with a status and a body, with
what the command's own trace recorded meanwhile. The trace is an observer of
the session independent of the receipt: it names the session the provider
opened and its binding, and each read the provider made in it with how it
ended and, for a refusal, the detail. Its events are kept as the narrated
trace writes them.
-}
data Startup = Startup
    { startupExit :: ExitCode
    , startupReceipt :: Aeson.Value
    , startupRequests :: [Seen]
    -- ^ what the service saw
    , startupTrace :: [Aeson.Value]
    , startupOut :: BS.ByteString
    -- ^ what the command printed as its receipt
    , startupTraceBytes :: BS.ByteString
    -- ^ every narrated trace line, as written
    }

refusedAtStartup :: Rig -> (Int, BS.ByteString) -> IO Startup
refusedAtStartup rig = refusedAtStartupWith rig []

-- | The same, with more flags for the command.
refusedAtStartupWith
    :: Rig -> [String] -> (Int, BS.ByteString) -> IO Startup
refusedAtStartupWith rig extra (status, body) = startedOver rig scene servedMagic extra
  where
    scene seen _ = case seenPath seen of
        "/genesis" ->
            respond
                200
                []
                ( TE.encodeUtf8
                    ( "[{\"networkmagic\":"
                        <> T.pack (show servedMagic)
                        <> "}]"
                    )
                )
        "/cli_protocol_params" -> respond status [] body
        _ -> respond 404 [] "none"

{- | The ordinary staged create over the shipping provider environment and a
loopback service with this script, on this network, with more flags.
-}
startedOver :: Rig -> Scene -> Int -> [String] -> IO Startup
startedOver rig scene magic extra = do
    traced <- newIORef []
    let env = serviceEnv (Tracer (\event -> modifyIORef' traced (event :)))
    withFakeService scene $ \url served -> do
        command <-
            either (fail . show) pure . parseCommand $
                ["registry", "create"]
                    <> policyArgs
                    <> externalArgs rig (rigDir rig </> "startup.bundle")
                    <> [ "--state-dir"
                       , rigDir rig </> "startup"
                       , "--blueprint"
                       , rigBlueprint rig
                       , "--koios-url"
                       , T.unpack url
                       , "--network-magic"
                       , show magic
                       ]
                    <> extra
        (code, out, _) <-
            captured (runHosted standInHost "singular" env command)
        receipt <- maybe (fail "no receipt") pure (Aeson.decodeStrict out)
        requests <- served
        events <- reverse <$> readIORef traced
        pure
            Startup
                { startupExit = code
                , startupReceipt = receipt
                , startupRequests = requests
                , startupTrace = mapMaybe (Aeson.decodeStrict . renderJsonLine) events
                , startupOut = out
                , startupTraceBytes = BS.concat (map renderJsonLine events)
                }

{- | Everything public the command wrote, the receipt as printed and every
line of the narrated trace, holds none of this text, nor its hexadecimal form.
-}
absentFromPublic :: Startup -> BS.ByteString -> IO ()
absentFromPublic startup text =
    forM_
        [ ("receipt", startupOut startup)
        , ("trace", startupTraceBytes startup)
        ]
        $ \(surface, bytes) ->
            forM_ [text, B16.encode text] $ \needle ->
                (surface, needle `BS.isInfixOf` bytes)
                    `shouldBe` (surface :: String, False)

-- | The three files of a pinned time source.
timeFiles :: [FilePath]
timeFiles = ["time-manifest.json", "shelley-genesis.json", "era-history.cbor"]

{- | Sources that are read and fail validation, each with the bytes it replaces
and that must not be published: a genesis that is no document under a manifest
that names its digest, a genesis the manifest does not name, an era history
the manifest does not name.
-}
rejectedSources
    :: [(String, FilePath -> IO [BS.ByteString])]
rejectedSources =
    [
        ( "a genesis that is no document, under a manifest that names its digest"
        , \directory -> do
            let genesis = "SYNTHETIC-GENESIS-DOCUMENT-0b7e41 is no genesis"
            pinGenesis directory genesis
            pure [genesis]
        )
    ,
        ( "a genesis whose digest the manifest does not name"
        , \directory -> do
            let genesis = "SYNTHETIC-GENESIS-DIGEST-5c92d8 is not the pinned genesis"
            BS.writeFile (directory </> "shelley-genesis.json") genesis
            pure [genesis]
        )
    ,
        ( "an era history whose digest the manifest does not name"
        , \directory -> do
            let history = "SYNTHETIC-ERA-HISTORY-a31f6e is not the pinned history"
            BS.writeFile (directory </> "era-history.cbor") history
            pure [history]
        )
    ]
  where
    -- the genesis file replaced, and its digest named by the manifest
    pinGenesis directory genesis = do
        BS.writeFile (directory </> "shelley-genesis.json") genesis
        manifest <- BS.readFile (directory </> "time-manifest.json")
        case Aeson.decodeStrict manifest of
            Just (Aeson.Object fields) ->
                BS.writeFile
                    (directory </> "time-manifest.json")
                    ( LBS.toStrict
                        ( Aeson.encode
                            ( Aeson.Object
                                ( KeyMap.insert
                                    "genesisSha256"
                                    ( Aeson.String
                                        (T.pack (show (Hash.hash genesis :: Hash.Digest Hash.SHA256)))
                                    )
                                    fields
                                )
                            )
                        )
                    )
            _ -> fail "the packaged time manifest is not an object"

-- | The base64 of bytes: a form a public output could take.
base64 :: BS.ByteString -> BS.ByteString
base64 = Encoding.convertToBase Encoding.Base64

{- | The staged create over the replayed preprod answers of the recorded
service, on preprod: its startup read of the protocol parameters succeeds.
-}
startedOverRecording :: Rig -> [String] -> IO Startup
startedOverRecording rig extra = do
    set <-
        loadFixtureSet "test/fixtures/exchanges/preprod"
            >>= either (fail . show) pure
    startedOver rig (replayFixtures set) 1 extra

-- | The raw sources of every session of evidence a command's receipt carries.
allRawSources :: Startup -> IO [Aeson.Value]
allRawSources startup = case valueAt "sessionEvidence" (startupReceipt startup) of
    Just (Aeson.Array sessions) ->
        pure
            ( concat
                [ fromMaybe [] (elementsAt "rawSources" session)
                | session <- toList sessions
                ]
            )
    other -> fail ("no sessions of evidence: " <> take 200 (show other))

-- | What the receipt's raw sources say of each time source that failed.
timeSourceRefusals :: Startup -> IO [Text]
timeSourceRefusals startup = do
    session <- startupSession startup
    pure
        [ refusal
        | source <- fromMaybe [] (elementsAt "rawSources" session)
        , textAt "kind" source == Just "time-source-refusal"
        , Just refusal <- [textAt "refusal" source]
        ]

-- | The sessions the provider opened, with how each was bound.
openedSessions :: Startup -> [(Text, Text)]
openedSessions startup =
    [ (session, binding)
    | line <- startupTrace startup
    , textAt "event" line == Just "backend-view-opened"
    , Just session <- [textAt "session" line]
    , Just binding <- [textAt "binding" line]
    ]

-- | The reads the provider made in this session that ended as a failure.
failedReads :: Text -> Startup -> [Aeson.Value]
failedReads session startup =
    [ line
    | line <- startupTrace startup
    , textAt "event" line == Just "query"
    , textAt "source" line == Just serviceSource
    , textAt "session" line == Just session
    , textAt "outcome" line == Just "failed"
    ]

-- | The one session of evidence a refused startup carries.
startupSession :: Startup -> IO Aeson.Value
startupSession startup = case valueAt "sessionEvidence" (startupReceipt startup) of
    Just (Aeson.Array sessions) | [one] <- toList sessions -> pure one
    other -> fail ("not one session of evidence: " <> take 200 (show other))

-- ---------------------------------------------------------
-- A key-file creation whose outcome is not known
-- ---------------------------------------------------------

-- | The environment with the words said to a person kept.
listening :: Env -> IO (Env, IO [Text])
listening env = do
    screen <- newIORef []
    pure
        ( env
            { envSigningNotice = \make ->
                make >>= \said -> modifyIORef' screen (<> said)
            }
        , readIORef screen
        )

-- | The environment whose second confirmation is this instead.
confirmingSecondBy :: Rig -> (ConwayTx -> IO ()) -> IO Env
confirmingSecondBy = confirmingNthBy 2

-- | The environment whose confirmation of this number is this instead.
confirmingNthBy :: Int -> Rig -> (ConwayTx -> IO ()) -> IO Env
confirmingNthBy nth rig ending = do
    count <- newIORef (0 :: Int)
    let caps = capabilities rig
        watching =
            caps
                { capConfirm = \signed -> do
                    modifyIORef' count (+ 1)
                    here <- readIORef count
                    if here == nth
                        then ending signed
                        else capConfirm caps signed
                }
    pure (envOf rig){envWrites = \_ k -> k watching}

-- | A wait that gave up in this stage, having seen this of the window.
gaveUp :: WaitStage -> Maybe Integer -> ConwayTx -> IO a
gaveUp stage closedAt signed =
    throwIO
        WaitFailure
            { waitStage = stage
            , waitTxId = txIdTx signed
            , waitElapsed = 1
            , waitBound = 1
            , waitClosedAt = closedAt
            }

-- | Whether the lines say the registry may be there, or may still come.
saysItMayCreate :: [Text] -> Bool
saysItMayCreate =
    any
        (\l -> "it may " `T.isPrefixOf` l && "the registry " `T.isInfixOf` l)

{- | The lines for this registry, made with this seed named on the command
line, while the creating transaction may still land.
-}
mayStillCreate :: Text -> (Text, Text) -> [Text] -> Expectation
mayStillCreate =
    saidOf
        ( \token ->
            "it may still create, or may already have created, the registry "
                <> token
                <> "; it can land until "
        )

-- | The same once its window has closed and it is not known where it is.
mayHaveLanded :: Text -> (Text, Text) -> [Text] -> Expectation
mayHaveLanded =
    saidOf
        ( \token ->
            "it may already have landed and created the registry "
                <> token
                <> "; its window closed at "
        )

saidOf
    :: (Text -> Text) -> Text -> (Text, Text) -> [Text] -> Expectation
saidOf starting program (token, seed) said =
    case break (T.isPrefixOf "it may ") said of
        (_, opening : rest) -> do
            let start = starting token
            opening `shouldSatisfy` T.isPrefixOf start
            wholeTime (T.drop (T.length start) opening)
            rest
                `shouldBe` [ "run this command again only with --seed "
                                <> seed
                                <> ", as it has: without that seed it can \
                                   \create a second registry"
                           , lookLine program token
                           , foundLine
                           , nothingLine
                           ]
                    <> retryLines seed " as you gave it"
        _ -> expectationFailure ("no such lines: " <> show said)

-- | What the receipt's reason says of running a creation again.
onlyWithSeed :: Text -> Text
onlyWithSeed seed =
    "run the command again only with --seed "
        <> seed
        <> ", which can only create this same registry"

{- | The lines once the window was seen to close without the registry, made
with this seed named on the command line.
-}
closedLines :: Text -> Text -> [Text]
closedLines token seed =
    [ "when its window closed, the chain did not show the creation of the \
      \registry "
        <> token
    , "to run it again: the same command, with the same scripts and --seed "
        <> seed
        <> " as you gave it. It can only create this same registry."
    , refusedSeedLine
    ]

-- | The reason names the seed, as the only way to run it again.
namesSeed :: Run -> Text -> Expectation
namesSeed r seed =
    fromMaybe "" (textAt "reason" (runReceipt r))
        `shouldSatisfy` T.isInfixOf (onlyWithSeed seed)

{- | The lines once the creating transaction was seen in a block, which does
not show that it made the registry: how to look, and the one way to run again.
-}
seenLines :: Text -> Text -> [Text] -> [Text]
seenLines = seenLinesSaying " as you gave it"

-- | The same, saying this of how the seed was given.
seenLinesSaying :: Text -> Text -> Text -> [Text] -> [Text]
seenLinesSaying given token seed looking =
    [ "the transaction that creates the registry "
        <> token
        <> " was seen in a block; the command stopped after that"
    , "a transaction in a block does not by itself show that the registry \
      \was made: look for it"
    ]
        <> looking
        <> [ "if it has to be run again: only the same command, with the \
             \same scripts and --seed "
                <> seed
                <> given
                <> ". If the registry is there, that is refused; a refusal \
                   \does not by itself show that it is there, or that it is \
                   \not."
           ]

inspectLines :: Text -> [Text]
inspectLines token =
    [lookLine "singular registry" token, foundLine, nothingLine]

-- | How to look where the program's inspect does not answer.
elsewhereLines :: Text -> [Text]
elsewhereLines token =
    [ "to look, find the token "
        <> token
        <> " on the chain: singular registry inspect does not answer for \
           \this contract"
    , "found: the chain holds the token. The registry is there, do not run \
      \it again"
    , "anything else, an empty answer included, shows nothing: it is not \
      \proof that the registry is not there"
    ]

{- | A creation whose creating transaction is taken with its scripts failed:
the run, what it said on the terminal, and the output that was its collateral.
-}
takenWithFailedScripts :: Rig -> [String] -> IO (Run, [Text], TxIn)
takenWithFailedScripts rig seeding = do
    held <- newIORef Nothing
    (env, screen) <-
        listening =<< keptSecondThen rig held (landedWithFailedScripts rig)
    r <-
        runViaHost
            inspecting
            rig
            env
            "alice"
            "unsettled"
            (["registry", "create"] <> policyArgs <> seeding)
    tx <- readIORef held >>= maybe (fail "nothing held") (pure . signedTx)
    secured <- case Set.toList (tx ^. bodyTxL . collateralInputsTxBodyL) of
        [one] -> pure one
        more -> fail ("collateral: " <> show more)
    (r,,secured) <$> screen

{- | The chain takes the transaction into a block with its scripts failed: its
collateral is spent and its collateral return made, nothing else. The
confirmation itself, asked past the transaction's window, finds it there.
-}
landedWithFailedScripts :: Rig -> ConwayTx -> IO ()
landedWithFailedScripts rig tx = do
    let chain = rigChain rig
        (network, provider) = rawChainProvider chain
        body = tx ^. bodyTxL
        returned =
            TxIn
                (txIdTx tx)
                (TxIx (fromIntegral (length (body ^. outputsTxBodyL))))
        back = case body ^. collateralReturnTxBodyL of
            SJust out -> Map.singleton returned out
            SNothing -> Map.empty
        taken = body ^. collateralInputsTxBodyL
    recordTransaction chain (tx & isValidTxL .~ IsValid False)
    advanceChain chain $ \facts ->
        facts
            { csUTxO =
                Map.union back (foldr Map.delete (csUTxO facts) taken)
            }
    jumpChainTo chain (endOfBody tx + 1000)
    runtime <- newIOConfirmationRuntime
    confirmTransaction
        runtime
            { currentPosixMs = pure 4_000_000_000_000
            , pausePolling = \_ -> pure ()
            }
        provider
        network
        tx
        >>= either (fail . show) pure

refusedSeedLine :: Text
refusedSeedLine =
    "if it is refused because the seed \"is not an unspent output\" of the \
    \wallet, that shows neither that the registry is there nor that it is \
    \not: the first transaction may have spent it, with or without making \
    \the registry, so look for the registry, and do not take another seed \
    \because of that refusal alone"

-- | The slot, the day and the time to the second.
wholeTime :: Text -> Expectation
wholeTime time =
    T.map (\c -> if isDigit c then '9' else c) time
        `shouldSatisfy` \shape ->
            "slot 9" `T.isPrefixOf` shape
                && ", 9999-99-99 99:99:99 UTC" `T.isSuffixOf` shape

lookLine :: Text -> Text -> Text
lookLine program token =
    "look first: "
        <> program
        <> " inspect --state-token "
        <> token
        <> " --koios-url 'http://fixture.invalid' --network-magic 42 \
           \--key-hex 00"

foundLine, nothingLine :: Text
foundLine =
    "found: the answer has a \"State output\" line. The registry is there, do \
    \not run it again (\"never-registered\" is said of the key 00, not of the \
    \registry)"
nothingLine =
    "anything else, \"locator was not found\" included, shows nothing: it is \
    \not proof that the registry is not there"

retryLines :: Text -> Text -> [Text]
retryLines seed gave =
    [ "The registry's seed is " <> seed <> "."
    , "to try again safely: the same command, with the same scripts and --seed "
        <> seed
        <> gave
        <> ". It can only create this same registry."
    , refusedSeedLine
    ]

-- | The words of a printed line, as a shell takes them.
typedWords :: String -> [String]
typedWords = go . dropWhile (== ' ')
  where
    go "" = []
    go ('\'' : rest) =
        let (word, after) = break (== '\'') rest
        in  word : typedWords (drop 1 after)
    go text =
        let (word, after) = break (== ' ') text
        in  word : typedWords after

{- | Create a registry from the first spare seed in this environment, and
give the run, its token and what was said to a person.
-}
createdListening
    :: Rig -> Env -> [String] -> IO (Run, (Text, Text), [Text])
createdListening = createdListeningAs inspecting

-- | The same, as this program.
createdListeningAs
    :: Host -> Rig -> Env -> [String] -> IO (Run, (Text, Text), [Text])
createdListeningAs program rig given extra = do
    script <- stateScriptOf rig
    first : _ <- spareSeeds rig
    (env, screen) <- listening given
    r <-
        runViaHost
            program
            rig
            env
            "alice"
            "unsettled"
            ( ["registry", "create"]
                <> policyArgs
                <> ["--seed", T.unpack (renderOutRef first)]
                <> extra
            )
    (r,(spellToken (tokenOfSeed script first), renderOutRef first),)
        <$> screen

{- | The program of these rows as one whose inspect answers for the rig's
contract, which the table of releases does not name.
-}
inspecting :: Host
inspecting = standInHost{hostInspects = const (pure True)}

-- | The words one of these lines quotes.
quoted :: Text -> [Text]
quoted = odds . T.splitOn "\""
  where
    odds (_ : word : rest) = word : odds rest
    odds _ = []

-- | What the service does with a submission of a vault run.
data Heard
    = -- | taken, and the chain shows it at once
      Taken
    | -- | the node has it and the service's answer says nothing of it
      Lost
    | -- | judged and refused by the ledger
      Refused
    | -- | the run is cancelled while it waits for the answer
      Cancelled (MVar ThreadId)

{- | A service at which every output asked for is unspent and the chain shows
exactly what was taken, doing with each submission of a vault run, counted
from one, what is given.
-}
withVaultService :: Rig -> (Int -> Heard) -> (String -> IO a) -> IO a
withVaultService rig heard use =
    withVaultServiceTaking rig heard (\url _ -> use url)

-- | The same service, telling the transactions the node has taken.
withVaultServiceTaking
    :: Rig
    -> (Int -> Heard)
    -> (String -> IO [ConwayTx] -> IO a)
    -> IO a
withVaultServiceTaking rig heard use = do
    taken <- newIORef []
    count <- newIORef (0 :: Int)
    withFakeService (scene taken count) $ \url _ ->
        use (T.unpack url) (readIORef taken >>= mapM (takenTx . snd))
  where
    takenTx hexed =
        either (fail . show) pure $
            B16.decode (TE.encodeUtf8 hexed)
                >>= Bifunctor.first show . sentTx
    ok value = respond 200 json (LBS.toStrict (Aeson.encode value))
    json = [("content-type", "application/json")]
    rows = ok . Aeson.toJSON
    scene taken count seen _ = do
        let asked name =
                [ t
                | Just (Aeson.Object o) <-
                    [Aeson.decodeStrict (seenBody seen)]
                , Just (Aeson.Array values) <- [KeyMap.lookup name o]
                , Aeson.String t <- toList values
                ]
        held <- readIORef taken
        case seenPath seen of
            "/genesis" ->
                rows [Aeson.object ["networkmagic" Aeson..= (42 :: Int)]]
            "/tip" -> do
                tip <-
                    SessionIO.withLatest
                        (rawChainProvider (rigChain rig))
                        SessionIO.tip
                rows
                    [ Aeson.object
                        [ "hash" Aeson..= T.replicate 64 "1"
                        , "abs_slot" Aeson..= unSlotNo (Cage.observedSlot tip)
                        , "block_height" Aeson..= (10 :: Int)
                        , "block_time" Aeson..= (1_796_431_400 :: Int)
                        ]
                    ]
            "/tx_status" ->
                rows
                    [ Aeson.object
                        [ "tx_hash" Aeson..= txid
                        , "num_confirmations"
                            Aeson..= ( 1 <$ lookup txid held
                                        :: Maybe Int
                                     )
                        ]
                    | txid <- asked "_tx_hashes"
                    ]
            "/tx_cbor" -> do
                -- the creating transaction of an input is the one the saved
                -- bundle carries for it
                producers <- savedProducers (rigDir rig </> "alice")
                rows
                    [ Aeson.object
                        [ "tx_hash" Aeson..= txid
                        , "block_hash" Aeson..= T.replicate 64 "2"
                        , "absolute_slot" Aeson..= (1 :: Int)
                        , "cbor" Aeson..= cbor
                        ]
                    | txid <- asked "_tx_hashes"
                    , Just cbor <- [lookup txid (held <> producers)]
                    ]
            "/utxo_info" ->
                rows
                    [ Aeson.object
                        [ "tx_hash" Aeson..= txid
                        , "tx_index"
                            Aeson..= (read (T.unpack (T.drop 1 ix)) :: Int)
                        , "is_spent" Aeson..= False
                        ]
                    | ref <- asked "_utxo_refs"
                    , let (txid, ix) = T.breakOn "#" ref
                    ]
            "/submittx" -> do
                modifyIORef' count (+ 1)
                here <- readIORef count
                tx <- either (fail . show) pure (sentTx (seenBody seen))
                let txid = txIdHex tx
                    takeIt =
                        modifyIORef'
                            taken
                            ( <>
                                [
                                    ( txid
                                    , TE.decodeUtf8
                                        (B16.encode (seenBody seen))
                                    )
                                ]
                            )
                case heard here of
                    Taken -> do
                        takeIt
                        respond
                            202
                            json
                            (LBS.toStrict (Aeson.encode txid))
                    Lost -> do
                        takeIt
                        respond 400 json relayAnswer
                    Refused -> respond 400 json validationAnswer
                    Cancelled caller -> do
                        readMVar caller >>= (`throwTo` UserInterrupt)
                        threadDelay 5_000_000
                        respond 400 json relayAnswer
            _ -> respond 404 [] "not served"
    sentTx =
        decodeFullAnnotator
            (eraProtVerHigh @ConwayEra)
            "transaction"
            decCBOR
            . LBS.fromStrict

{- | The producing transactions the bundles saved under this folder carry:
each one's id and its bytes in hex.
-}
savedProducers :: FilePath -> IO [(Text, Text)]
savedProducers dir = do
    names <- listDirectory dir
    fmap concat . forM names $ \name -> do
        let path = dir </> name
        folder <- doesDirectoryExist path
        if folder
            then savedProducers path
            else
                if "bundle-" `isPrefixOf` name
                    then do
                        bytes <- BS.readFile path
                        bundle <-
                            either (fail . show) pure (decodeBundle bytes)
                        pure
                            [ ( TE.decodeUtf8
                                    (B16.encode (producerIdentity made))
                              , envelopeCborHex (producerEnvelope made)
                              )
                            | made <-
                                foldMap toList (bundleProducers bundle)
                            ]
                    else pure []

-- | A command line whose creation is signed from a vault over this service.
vaultedCommand :: Rig -> String -> FilePath -> [String] -> IO Command
vaultedCommand rig url registry args = do
    parsed <-
        either (fail . show) pure $
            parseCommand
                ( map at $
                    commandLine
                        rig
                        registry
                        (args <> ["--signing-key-vault", "alice.vault"])
                )
    case parsed of
        StateCreate a ->
            pure $
                StateCreate
                    a
                        { stateCreateWrite =
                            (stateCreateWrite a){writeSigner = vaultOf rig}
                        }
        _ -> fail "no vaulted form of this command"
  where
    at word = if word == "http://fixture.invalid" then url else word

-- | Run a command line through the program, its creation signed from a vault.
vaultedRun :: Rig -> String -> Env -> FilePath -> [String] -> IO Run
vaultedRun rig url env registry args =
    fst <$> vaultedRunHearing rig url env registry args

-- | The same run, with what it wrote on its standard error.
vaultedRunHearing
    :: Rig
    -> String
    -> Env
    -> FilePath
    -> [String]
    -> IO (Run, BS.ByteString)
vaultedRunHearing rig url env registry args = do
    writeIORef (rigEvents rig) []
    command <- vaultedCommand rig url registry args
    (code, out, err) <-
        captured (runHosted inspecting "singular" env command)
    receipt <-
        maybe
            (fail ("no receipt: " <> show out))
            pure
            (Aeson.decodeStrict out)
    events <- readIORef (rigEvents rig)
    pure
        ( Run
            { runName = "StateCreate"
            , runLabel = "vault"
            , runExit = code
            , runReceipt = receipt
            , runEvents = events
            , runKey = Nothing
            }
        , err
        )

-- | A vault creation's words, on the seed given or the one the wallet picks.
vaultCreateLine :: Maybe TxIn -> [String]
vaultCreateLine seed =
    ["registry", "create"]
        <> policyArgs
        <> foldMap (\ref -> ["--seed", T.unpack (renderOutRef ref)]) seed

{- | A creation on this seed with a terminal as its standard output: the
screen's @reason@ line and the reason in the receipt it saved.
-}
vaultScreen
    :: Rig -> String -> Env -> TxIn -> [String] -> IO (Text, Text)
vaultScreen rig url env seed extra = do
    let saved = rigDir rig </> "screen.json"
    command <-
        vaultedCommand
            rig
            url
            "alice"
            ( vaultCreateLine (Just seed)
                <> ["--receipt", saved]
                <> extra
            )
    (code, printed) <-
        atTerminal (runHosted inspecting "singular" env command)
    code `shouldBe` ExitFailure 15
    receipt <- Aeson.decodeStrict <$> BS.readFile saved
    case [ line
         | line <- T.lines (TE.decodeUtf8 printed)
         , "reason: " `T.isPrefixOf` line
         ] of
        [line] ->
            pure
                ( T.dropWhileEnd (== '\r') line
                , fromMaybe "" (textAt "reason" =<< receipt)
                )
        other -> fail ("reason lines: " <> show other)

-- | A creation signed from a vault over this service: the run and its seed.
vaultCreated
    :: Rig -> String -> Env -> [String] -> IO (Run, Text)
vaultCreated rig url env extra = do
    first_ : _ <- spareSeeds rig
    r <-
        vaultedRun
            rig
            url
            env
            "alice"
            (vaultCreateLine (Just first_) <> extra)
    pure (r, renderOutRef first_)

-- | The sentence a run's receipt gives as its reason.
reasonOf :: Run -> Text
reasonOf r = fromMaybe "" (textAt "reason" (runReceipt r))

-- | The seed a run's receipt says it was to create from.
expectedSeed :: Run -> Maybe Text
expectedSeed r = case runReceipt r of
    Aeson.Object fields -> KeyMap.lookup "expected" fields >>= textAt "seed"
    _ -> Nothing

-- | The saved bundle a run's receipt describes.
savedBundle :: Run -> Maybe Aeson.Value
savedBundle r = case runReceipt r of
    Aeson.Object fields -> KeyMap.lookup "bundle" fields
    _ -> Nothing

-- | The ids of that bundle's transactions, in order.
bundleMembers :: Run -> [Text]
bundleMembers r = case savedBundle r of
    Just (Aeson.Object fields)
        | Just (Aeson.Array members) <-
            KeyMap.lookup "transactions" fields ->
            mapMaybe (textAt "identity") (toList members)
    _ -> []

-- | Neither way of telling a person how to run a creation again.
adviceless :: Text -> Bool
adviceless said =
    not . any (`T.isInfixOf` said) $
        ["--seed", "do not run the command again"]

-- | The reason says nothing of running the command again.
namesNoSeed :: Run -> Expectation
namesNoSeed r = reasonOf r `shouldSatisfy` adviceless

vaultStopRows :: Spec
vaultStopRows = describe "a vault creation not known to have happened" $ do
    -- at a terminal with a trace asked for, nothing is said to a person
    let traced =
            withTerminalNotice
                Nothing
                True
                Trace.noTraceRequest
                    { Trace.requestLevel = Just Trace.TraceWhat
                    }
        -- the second submission is the creation, after the publication
        creationLost n = if n == 2 then Lost else Taken
        onlyCreationLost n = if n == 1 then Lost else Taken
        stops r status =
            (runExit r, reasonOf r)
                `shouldSatisfy` ((== ExitFailure status) . fst)
        saysSeed r seed =
            reasonOf r `shouldSatisfy` T.isInfixOf (onlyWithSeed seed)
        choosing rig url env =
            vaultedRun rig url env "alice" (vaultCreateLine Nothing)
        -- the seed the wallet chose: the one in the body handed over
        chose r handed = do
            bodies <- handed
            seed <- case creationSeeds bodies of
                [one] -> pure (renderOutRef one)
                other -> fail ("creations handed over: " <> show other)
            expectedSeed r `shouldBe` Just seed
            saysSeed r seed
        -- a first registry is made, so the next creation is one transaction
        laterRegistry rig = do
            first_ : second : _ <- spareSeeds rig
            r <-
                runState
                    rig
                    (envOf rig)
                    "alice"
                    "first"
                    ["--seed", T.unpack (renderOutRef first_)]
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            pure (first_, second)
        -- the run's own names and amounts, each by what it is
        normalised rig url r seed text =
            amountless . foldl' naming text $
                [(one, "<saved>") | Just one <- [savedPath r]]
                    <> [ (seed, "<seed>")
                       , (T.pack (rigDir rig), "<dir>")
                       , (T.pack url, "<url>")
                       ]
                    <> zip
                        (bundleMembers r)
                        ["<publication>", "<creation>"]
                    <> [ (one, "<bundle>")
                       | Just one <- [savedBundle r >>= textAt "hash"]
                       ]
        naming text (real, name) = T.replace real name text
        savedPath r = savedBundle r >>= textAt "saved"
        amountless text = case T.splitOn " ADA" text of
            [] -> text
            parts ->
                T.intercalate " ADA" $
                    [ T.dropWhileEnd (`elem` ("0123456789." :: String)) part
                        <> "<ada>"
                    | part <- init parts
                    ]
                        <> [last parts]
        -- what a plain terminal said of this stop before this change
        saidBefore =
            [ "2 transactions, 2 signatures; nothing is sent yet; the saved \
              \bundle is unsigned"
            , "  1/2 publish-scripts  fee <ada> ADA  before slot 3601 \
              \(01:00 UTC)"
            , "  2/2 create  fee <ada> ADA  collateral <ada> ADA if its script \
              \fails  before slot 3601 (01:00 UTC)"
            , "fees <ada> ADA; <ada> ADA leaves your wallet if every \
              \transaction succeeds (held by scripts, deposits, or paid to \
              \others)"
            , "saved unsigned: <saved>"
            , "1/2 publish-scripts <publication>: signed"
            , "2/2 create <creation>: signed"
            , "Do not run the command again: these may still land, and waiting \
              \for a slot promises nothing about sending again."
            , "  2/2 create <creation>"
            , "On the chain: 1; their fees are <ada> ADA if their scripts \
              \passed, otherwise collateral was taken."
            , "  1/2 publish-scripts <publication>"
            , "The last validity window ends at slot 3601 (01:00 UTC). Each \
              \transaction must land before its own end. One missing expired \
              \transaction prevents submission of this bundle."
            , "Running the command again is a new job: look up the \
              \transactions above first. It may pay again, or make a second \
              \registry."
            , "The registry's seed is <seed>."
            , "While the bundle is pending, a create with the same journal \
              \stops; after that, and only once you have looked up the \
              \transactions that may still land, with the same scripts, --seed \
              \<seed> keeps the registry's name if your wallet still holds \
              \that output and other funds pay for what is missing."
            , "To check what the chain still lacks of this saved run and send \
              \it if it can still go through, use the vault that signed it \
              \(add --vault-identity if you chose one)."
            , "Put your own value where there are < >:"
            , "  singular registry continue <bundle> --signing-key-vault \
              \<vault> --koios-url '<url>' --network-magic 42 --state-dir \
              \'<dir>/alice'"
            ]
        writtenBefore = ""
    it "names the seed given with --seed where nobody is at a terminal" $
        withStateRig $ \rig ->
            withVaultService rig creationLost $ \url -> do
                (r, seed) <- vaultCreated rig url (envOf rig) []
                stops r 15
                saysSeed r seed
    it "names the seed the wallet chose where nobody is at a terminal" $
        withStateRig $ \rig ->
            withVaultServiceTaking rig creationLost $ \url handed -> do
                r <- choosing rig url (envOf rig)
                stops r 15
                chose r handed
    it "names the seed the wallet chose where a trace is asked for" $
        withStateRig $ \rig ->
            withVaultServiceTaking rig creationLost $ \url handed -> do
                r <- choosing rig url (traced (envOf rig))
                stops r 15
                chose r handed
    it "names the seed where the creation is the only transaction" $
        withStateRig $ \rig -> do
            (_, second) <- laterRegistry rig
            withVaultService rig onlyCreationLost $ \url -> do
                r <-
                    vaultedRun
                        rig
                        url
                        (envOf rig)
                        "alice"
                        (vaultCreateLine (Just second))
                stops r 15
                saysSeed r (renderOutRef second)
    it "says on a plain terminal's standard error what it said before" $
        withStateRig $ \rig ->
            withVaultService rig creationLost $ \url -> do
                (env, screen) <- listening (envOf rig)
                first_ : _ <- spareSeeds rig
                (r, err) <-
                    vaultedRunHearing
                        rig
                        url
                        env
                        "alice"
                        (vaultCreateLine (Just first_))
                stops r 15
                said <- screen
                let plain = normalised rig url r (renderOutRef first_)
                map plain said `shouldBe` saidBefore
                plain (TE.decodeUtf8 err) `shouldBe` writtenBefore
    it "leaves the reason line of a plain terminal as it was" $
        withStateRig $ \rig ->
            withVaultService rig creationLost $ \url -> do
                (env, _) <- listening (envOf rig)
                first_ : _ <- spareSeeds rig
                (line, _) <- vaultScreen rig url env first_ []
                line `shouldSatisfy` T.isInfixOf "may or may not"
                line `shouldSatisfy` adviceless
                line `shouldSatisfy` T.isSuffixOf "about the transaction"
    it "keeps the advice in the receipt a plain terminal saves" $
        withStateRig $ \rig ->
            withVaultService rig creationLost $ \url -> do
                (env, _) <- listening (envOf rig)
                first_ : _ <- spareSeeds rig
                (_, saved) <- vaultScreen rig url env first_ []
                saved
                    `shouldSatisfy` T.isInfixOf
                        (onlyWithSeed (renderOutRef first_))
    it "says the seed on the screen where no line of the run names it" $
        withStateRig $ \rig -> do
            (_, second) <- laterRegistry rig
            withVaultService rig onlyCreationLost $ \url -> do
                (env, screen) <- listening (envOf rig)
                (line, _) <- vaultScreen rig url env second []
                said <- screen
                let seed = renderOutRef second
                said `shouldSatisfy` (not . any (T.isInfixOf seed))
                line `shouldSatisfy` T.isInfixOf (onlyWithSeed seed)
                T.count seed line `shouldBe` 1
    it "says the seed on the screen where nothing else told it" $
        withStateRig $ \rig ->
            withVaultService rig creationLost $ \url -> do
                first_ : _ <- spareSeeds rig
                (line, _) <-
                    vaultScreen rig url (traced (envOf rig)) first_ []
                line
                    `shouldSatisfy` T.isInfixOf
                        (onlyWithSeed (renderOutRef first_))
    it "control: names no seed before the creation is handed over" $
        withStateRig $ \rig ->
            withVaultService rig (\n -> if n == 1 then Lost else Taken) $
                \url -> do
                    (r, _) <- vaultCreated rig url (envOf rig) []
                    stops r 15
                    namesNoSeed r
    it "control: names no seed where the ledger refused the creation" $
        withStateRig $ \rig ->
            withVaultService rig (\n -> if n == 2 then Refused else Taken) $
                \url -> do
                    (r, _) <- vaultCreated rig url (envOf rig) []
                    stops r 11
                    namesNoSeed r
    it "control: names no seed for an export" $
        withStateRig $ \rig -> do
            let address = bech32Address (walletAddr (rigWallet rig))
                written = rigDir rig </> "exported.bundle"
            (r, (_, seed), _) <-
                createdListening
                    rig
                    (envOf rig)
                    ["--wallet-address", address, "--bundle", written]
            stops r 19
            outcomeOf (runReceipt r)
                `shouldBe` Just "waiting-for-signatures"
            expectedSeed r `shouldBe` Just seed
            doesFileExist written `shouldReturn` True
            namesNoSeed r
    it "control: lets a cancellation after the hand-over pass" $
        withStateRig $ \rig -> do
            caller <- newEmptyMVar
            withVaultService
                rig
                (\n -> if n == 2 then Cancelled caller else Taken)
                $ \url -> do
                    myThreadId >>= putMVar caller
                    ended <- try (vaultCreated rig url (envOf rig) [])
                    case ended of
                        Left UserInterrupt -> pure ()
                        Left other -> expectationFailure (show other)
                        Right (r, _) ->
                            expectationFailure
                                ("ran to " <> show (runReceipt r))
    it "keeps what was noted on a stop it raises again, of every outcome" $
        withStateRig $ \rig ->
            forM_ [minBound .. maxBound :: OutcomeClass] $ \class_ -> do
                let settings =
                        WriteSettings
                            { writeProvider =
                                ProviderSettings
                                    ( fromJust
                                        (providerAddress "http://fixture.invalid")
                                    )
                                    42
                                    Nothing
                                    Nothing
                            , writeSigner = vaultOf rig
                            , writeConfirmTimeout = Nothing
                            }
                    noted = Just (Just "seed")
                    already =
                        [ ("sessionEvidence", Aeson.String "read")
                        , ("warning", Aeson.String "left behind")
                        ]
                ended <-
                    tryWithContext @CommandFailure $
                        withOpenedSigner settings $ \_ ->
                            annotateIO (OfACreation (pure noted)) $
                                throwIO
                                    (CommandFailure class_ "stopped" already)
                case ended of
                    Right () -> expectationFailure "did not stop"
                    Left
                        ( ExceptionWithContext
                                context
                                (CommandFailure c why fields)
                            ) -> do
                            (c, why, fields)
                                `shouldBe` (class_, "stopped", already)
                            kept <-
                                sequence
                                    [ n
                                    | OfACreation n <-
                                        getExceptionAnnotations context
                                    ]
                            kept `shouldBe` [noted]

unsettledRows :: Spec
unsettledRows = describe "a key-file creation not known to have happened" $ do
    let stops r status = runExit r `shouldBe` ExitFailure status
    it "says so when the node gave no answer for it" $
        withStateRig $ \rig -> do
            (env, _) <-
                answeringWith
                    rig
                    (\n -> if n == 2 then Just True else Nothing)
            (r, made@(_, seed), said) <- createdListening rig env []
            stops r 15
            namesSeed r seed
            mayStillCreate "singular registry" made said
    it "says so when no answer came for it in time" $
        withStateRig $ \rig -> do
            (env, _) <- answeringSecondBy rig neverAnswered
            (r, made@(_, seed), said) <- createdListening rig env []
            stops r 13
            mayStillCreate "singular registry" made said
            reasonOf r `shouldSatisfy` T.isInfixOf (onlyWithSeed seed)
    it
        "says so when the journal cannot be written after it was handed over"
        $ withStateRig
        $ \rig -> do
            journal <- creationJournalFile rig
            (env, _) <-
                answeringSecondBy rig $ \signed -> do
                    renameFile journal (journal <> ".kept")
                    createDirectory journal
                    pure (Cage.SubmitAccepted (txIdTx (signedTx signed)))
            (r, made@(_, seed), said) <- createdListening rig env []
            runExit r `shouldNotBe` ExitSuccess
            namesSeed r seed
            mayStillCreate "singular registry" made said
    it "says so when the provider does not know what became of it" $
        withStateRig $ \rig -> do
            (env, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            (r, made@(_, seed), said) <- createdListening rig env []
            stops r 15
            namesSeed r seed
            mayStillCreate "singular registry" made said
    it "says so when it was accepted and not seen in time" $
        withStateRig $ \rig -> do
            env <-
                confirmingSecondBy rig (const (threadDelay 30_000_000))
            (r, made@(_, seed), said) <-
                createdListening rig env ["--confirm-timeout", "1"]
            stops r 13
            namesSeed r seed
            mayStillCreate "singular registry" made said
    it "says so when the wait for it failed" $
        withStateRig $ \rig -> do
            env <-
                confirmingSecondBy
                    rig
                    (const (throwIO (userError "the read broke")))
            (r, made@(_, seed), said) <- createdListening rig env []
            stops r 15
            namesSeed r seed
            mayStillCreate "singular registry" made said
    it "says so when the wait could not tell whether a block took it" $
        withStateRig $ \rig -> do
            env <-
                confirmingSecondBy
                    rig
                    (gaveUp UndecidedConfirmationWait Nothing)
            (r, made@(_, seed), said) <- createdListening rig env []
            stops r 13
            mayHaveLanded "singular registry" made said
            reasonOf r `shouldSatisfy` T.isInfixOf (onlyWithSeed seed)
    it "names the seed when the wait saw neither it nor its window end" $
        withStateRig $ \rig -> do
            env <-
                confirmingSecondBy
                    rig
                    (gaveUp SessionConfirmationWait Nothing)
            (r, made@(_, seed), said) <- createdListening rig env []
            stops r 13
            mayStillCreate "singular registry" made said
            reasonOf r `shouldSatisfy` T.isInfixOf (onlyWithSeed seed)
    it "says to run it again only with its seed once its window closed" $
        withStateRig $ \rig -> do
            env <-
                confirmingSecondBy
                    rig
                    (gaveUp SessionConfirmationWait (Just 1))
            (r, (token, seed), said) <- createdListening rig env []
            stops r 13
            said `shouldSatisfy` (not . saysItMayCreate)
            dropWhile (not . T.isPrefixOf "when its window closed") said
                `shouldBe` closedLines token seed
            reasonOf r
                `shouldSatisfy` T.isInfixOf
                    ( "before its validity window closed, and the chain did \
                      \not show it: "
                        <> onlyWithSeed seed
                    )
    it "keeps the sentence of a publication whose window closed" $
        withStateRig $ \rig -> do
            env <-
                confirmingNthBy
                    1
                    rig
                    (gaveUp SessionConfirmationWait (Just 1))
            (r, _, said) <- createdListening rig env []
            stops r 13
            reasonOf r
                `shouldSatisfy` T.isInfixOf
                    "nothing was spent by it: run the command again; "
            said `shouldSatisfy` (not . any (T.isInfixOf "--seed"))
            reasonOf r `shouldSatisfy` (not . T.isInfixOf "--seed")
    it "says it was seen when what it made cannot then be read" $
        withStateRig $ \rig -> do
            held <- newIORef Nothing
            env <- keptSecondThen rig held (const (pure ()))
            (r, (token, seed), said) <- createdListening rig env []
            stops r 15
            namesSeed r seed
            said `shouldBe` seenLines token seed (inspectLines token)
    it "says it was seen when the journal cannot then be written" $
        withStateRig $ \rig -> do
            journal <- creationJournalFile rig
            env <-
                confirmingSecondBy rig $ \signed -> do
                    capConfirm (capabilities rig) signed
                    renameFile journal (journal <> ".kept")
                    createDirectory journal
            (r, (token, seed), said) <- createdListening rig env []
            runExit r `shouldNotBe` ExitSuccess
            namesSeed r seed
            said `shouldBe` seenLines token seed (inspectLines token)
    it "makes it on the named run when failed scripts left the seed" $
        withStateRig $ \rig -> do
            script <- stateScriptOf rig
            given : _ <- reverse <$> spareSeeds rig
            (r, said, secured) <-
                takenWithFailedScripts
                    rig
                    ["--seed", T.unpack (renderOutRef given)]
            -- the seed is another output than the collateral
            secured `shouldNotBe` given
            let token = spellToken (tokenOfSeed script given)
                seed = renderOutRef given
            runExit r `shouldNotBe` ExitSuccess
            said `shouldBe` seenLines token seed (inspectLines token)
            namesSeed r seed
            registriesMade rig `shouldReturn` []
            -- funds remain, so the named run makes the one registry
            (again, _) <- answeringWith rig (const Nothing)
            second <- createdWith rig again seed
            runExit second `shouldBe` ExitSuccess
            registriesMade rig `shouldReturn` [token]
    it "is refused on the named run when failed scripts took the seed" $
        withStateRig $ \rig -> do
            script <- stateScriptOf rig
            -- no --seed: one output funds, secures and seeds the creation
            (r, said, secured) <- takenWithFailedScripts rig []
            let token = spellToken (tokenOfSeed script secured)
                seed = renderOutRef secured
            runExit r `shouldNotBe` ExitSuccess
            said `shouldBe` seenLinesSaying "" token seed (inspectLines token)
            namesSeed r seed
            registriesMade rig `shouldReturn` []
            (again, sent) <- answeringWith rig (const Nothing)
            second <- createdWith rig again seed
            runExit second `shouldNotBe` ExitSuccess
            reasonOf second
                `shouldSatisfy` T.isInfixOf "is not an unspent output"
            sent `shouldReturn` []
            registriesMade rig `shouldReturn` []
    it "names no inspect line where the program's does not answer" $
        withStateRig $ \rig -> do
            held <- newIORef Nothing
            env <- keptSecondThen rig held (const (pure ()))
            (r, (token, seed), said) <-
                createdListeningAs standInHost rig env []
            stops r 15
            said `shouldBe` seenLines token seed (elsewhereLines token)
    it "says the lines when asking about inspect fails" $
        withStateRig $ \rig -> do
            (env, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            let asking =
                    standInHost
                        { hostInspects =
                            const (throwIO (userError "no table"))
                        }
            (r, (token, _), said) <-
                createdListeningAs asking rig env []
            stops r 15
            said `shouldSatisfy` saysItMayCreate
            said
                `shouldContain` [ "to look, find the token "
                                    <> token
                                    <> " on the chain: singular registry \
                                       \inspect does not answer for this \
                                       \contract"
                                ]
    it "says nothing once the creation succeeded" $
        withStateRig $ \rig -> do
            (r, _, said) <- createdListening rig (envOf rig) []
            runExit r `shouldBe` ExitSuccess
            said `shouldBe` []
    it "says nothing of the kind when the ledger refused it" $
        withStateRig $ \rig -> do
            (env, _) <-
                answeringSecondBy rig (refusedByTheService markedRefusal)
            (r, _, said) <- createdListening rig env []
            stops r 11
            said `shouldSatisfy` (not . saysItMayCreate)
    it "says nothing of the kind when the provider serves another network" $
        withStateRig $ \rig -> do
            (env, _) <-
                answeringSecondAs
                    rig
                    (Cage.SubmitWrongNetwork (LP.Network 42) (LP.Network 1))
            (r, _, said) <- createdListening rig env []
            stops r 15
            said `shouldSatisfy` (not . saysItMayCreate)
    it "says nothing of the kind when an earlier step stopped" $
        withStateRig $ \rig -> do
            (env, sent) <-
                answeringWith
                    rig
                    (\n -> if n == 1 then Just True else Nothing)
            (r, _, said) <- createdListening rig env []
            stops r 15
            length <$> sent `shouldReturn` 1
            said `shouldSatisfy` (not . saysItMayCreate)
    it "names the hosting program in the command" $
        withStateRig $ \rig -> do
            (env, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            (_, made, said) <-
                createdListening rig env{envProgram = "another-program"} []
            mayStillCreate "another-program" made said
    it
        "prints a command that is accepted as it stands and reaches the read"
        $ withStateRig
        $ \rig -> do
            (env, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            (_, (token, _), said) <- createdListening rig env []
            typed <- case mapMaybe (T.stripPrefix "look first: ") said of
                [line] -> pure (typedWords (T.unpack line))
                other -> fail ("command lines: " <> show other)
            take 1 typed `shouldBe` ["singular"]
            typed `shouldSatisfy` elem (T.unpack token)
            command <-
                either (fail . show) pure (parseCommand (drop 1 typed))
            (code, out, _) <-
                captured
                    ( runHosted
                        inspecting
                        "singular"
                        (envOf rig)
                        command
                    )
            -- the rig's contracts are in no release: the reader says so, which
            -- shows the line was taken and the provider asked
            code `shouldBe` ExitFailure 2
            TE.decodeUtf8 out `shouldSatisfy` T.isInfixOf "unknown state policy"
    it "quotes words that tell inspect's answers apart" $
        withStateRig $ \rig -> do
            (env, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            (_, _, said) <- createdListening rig env []
            output : _ <- readWallet rig
            let answered answer =
                    let shown =
                            neutralInspection
                                (error "the request is not read")
                                Nothing
                                answer
                    in  T.unlines
                            ( inspectionAnswer shown
                                : inspectionLines shown
                            )
                found =
                    answered
                        ( R.NeverRegistered
                            (R.ReaderState output (Root "root"))
                        )
                missing =
                    answered
                        (R.Unavailable R.LocatorRead R.LocatorNotFound)
                line start =
                    case filter (T.isPrefixOf start) said of
                        [one] -> pure one
                        other -> fail ("lines: " <> show other)
            foundWords <- quoted <$> line "found: "
            missingWords <- quoted <$> line "anything else, "
            foundWords `shouldSatisfy` (not . null)
            missingWords `shouldSatisfy` (not . null)
            forM_ foundWords $ \word -> do
                found `shouldSatisfy` T.isInfixOf word
                missing `shouldSatisfy` (not . T.isInfixOf word)
            forM_ missingWords $ \word -> do
                missing `shouldSatisfy` T.isInfixOf word
                found `shouldSatisfy` (not . T.isInfixOf word)
    it "shows no command where inspect does not answer for this contract" $
        withStateRig $ \rig -> do
            script <- stateScriptOf rig
            first : _ <- spareSeeds rig
            (answering, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            (env, screen) <- listening answering
            _ <-
                runState
                    rig
                    env
                    "alice"
                    "unsettled"
                    ["--seed", T.unpack (renderOutRef first)]
            said <- screen
            let token = spellToken (tokenOfSeed script first)
            said `shouldSatisfy` saysItMayCreate
            said `shouldSatisfy` (not . any (T.isInfixOf "look first"))
            said `shouldSatisfy` (not . any (T.isInfixOf "--state-token"))
            drop 1 (dropWhile (not . T.isPrefixOf "run this command ") said)
                `shouldBe` [ "to look, find the token "
                                <> token
                                <> " on the chain: singular registry inspect \
                                   \does not answer for this contract"
                           , "found: the chain holds the token. The registry \
                             \is there, do not run it again"
                           , "anything else, an empty answer included, shows \
                             \nothing: it is not proof that the registry is \
                             \not there"
                           ]
                    <> retryLines (renderOutRef first) " as you gave it"
    it "shows no part of a provider address that is never shown" $
        withStateRig $ \rig -> do
            first : _ <- spareSeeds rig
            (answering, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            (env, screen) <- listening answering
            let secret given
                    | given == "http://fixture.invalid" =
                        "http://carol:SECRET@fixture.invalid/v1?key=SECRET"
                    | otherwise = given
            command <-
                either (fail . show) pure $
                    parseCommand
                        ( map secret $
                            commandLine
                                rig
                                "alice"
                                ( ["registry", "create"]
                                    <> policyArgs
                                    <> [ "--seed"
                                       , T.unpack (renderOutRef first)
                                       ]
                                )
                        )
            _ <- captured (runHosted inspecting "singular" env command)
            said <- screen
            said `shouldSatisfy` saysItMayCreate
            said `shouldSatisfy` (not . any (T.isInfixOf "SECRET"))
            said
                `shouldSatisfy` elem
                    "Put your own value where there are < >:"
            said
                `shouldSatisfy` any
                    (T.isInfixOf " --koios-url <address> ")
    it "says it after the command's own reason" $
        withStateRig $ \rig -> do
            first : _ <- spareSeeds rig
            (answering, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            let env =
                    answering
                        { envSigningNotice = \make ->
                            make >>= mapM_ TIO.putStrLn >> hFlush stdout
                        }
            command <-
                either (fail . show) pure $
                    parseCommand
                        ( commandLine
                            rig
                            "alice"
                            ( ["registry", "create"]
                                <> policyArgs
                                <> ["--seed", T.unpack (renderOutRef first)]
                            )
                        )
            (_, printed) <-
                atTerminal
                    (runHosted inspecting "singular" env command)
            let (before, after) =
                    T.breakOn
                        "it may still create, "
                        (TE.decodeUtf8 printed)
            before `shouldSatisfy` T.isInfixOf "reason: "
            after `shouldSatisfy` (not . T.null)
    it "ends as it would have when those lines cannot be said" $
        withStateRig $ \rig -> do
            first : _ <- spareSeeds rig
            (answering, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            let env =
                    answering
                        { envSigningNotice = \make -> do
                            said <- make
                            if any
                                (T.isInfixOf "it may still create")
                                said
                                then do
                                    TIO.putStrLn "the screen is gone"
                                    hFlush stdout
                                    throwIO (userError "no screen")
                                else mapM_ TIO.putStrLn said
                        }
            command <-
                either (fail . show) pure $
                    parseCommand
                        ( commandLine
                            rig
                            "alice"
                            ( ["registry", "create"]
                                <> policyArgs
                                <> ["--seed", T.unpack (renderOutRef first)]
                            )
                        )
            (status, printed) <-
                atTerminal
                    (runHosted inspecting "singular" env command)
            status `shouldBe` ExitFailure 15
            let out = TE.decodeUtf8 printed
            out `shouldSatisfy` T.isInfixOf "reason: "
            out `shouldSatisfy` T.isInfixOf "the screen is gone"
    it "names the seed it read from the transaction when none was given" $
        withStateRig $ \rig -> do
            (answering, sent) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            (env, screen) <- listening answering
            _ <- runViaHost inspecting rig env "alice" "unsettled" createArgs
            said <- screen
            body <-
                sent >>= \case
                    [_, create] -> pure create
                    other -> fail ("sent: " <> show (length other))
            script <- stateScriptOf rig
            seed <- case mapMaybe
                (T.stripPrefix "The registry's seed is " >=> T.stripSuffix ".")
                said of
                [one] -> pure one
                other -> fail ("seeds: " <> show other)
            spent <-
                maybe (fail ("not spent: " <> T.unpack seed)) pure $
                    find
                        ((== seed) . renderOutRef)
                        (Set.toList (body ^. bodyTxL . inputsTxBodyL))
            let token = spellToken (tokenOfSeed script spent)
            said `shouldSatisfy` any (T.isInfixOf (" registry " <> token <> ";"))
            said
                `shouldSatisfy` elem
                    ( "do not run this command again as it was: without \
                      \--seed "
                        <> seed
                        <> " it can create a second registry"
                    )
            said
                `shouldSatisfy` elem
                    ( "to try again safely: the same command, with the same \
                      \scripts and --seed "
                        <> seed
                        <> ". It can only create this same registry."
                    )
    it "reads no journal before it sends the creation" $
        withStateRig $ \rig -> do
            journal <- creationJournalFile rig
            confirms <- newIORef (0 :: Int)
            submits <- newIORef (0 :: Int)
            let caps = capabilities rig
                readable yes = do
                    held <- getPermissions journal
                    setPermissions journal (setOwnerReadable yes held)
                next counter =
                    modifyIORef' counter (+ 1) >> readIORef counter
                watching =
                    caps
                        { capConfirm = \signed -> do
                            here <- next confirms
                            when (here == 1) (readable False)
                            capConfirm caps signed
                        , capSubmit = \signed -> do
                            here <- next submits
                            when (here == 2) (readable True)
                            capSubmit caps signed
                        }
            (r, _, said) <-
                createdListening
                    rig
                    (envOf rig){envWrites = \_ k -> k watching}
                    []
            readIORef submits `shouldReturn` 2
            runExit r `shouldBe` ExitSuccess
            said `shouldSatisfy` (not . saysItMayCreate)
    it "reads no time when the lines will not be said" $ do
        let views shown = withStateRig $ \rig -> do
                first : _ <- spareSeeds rig
                (answering, _) <-
                    answeringSecondAs rig (Cage.SubmitUncertain "no word")
                opened <- newIORef (0 :: Int)
                let caps = capabilities rig
                    counting =
                        answering
                            { envWrites = \settings k ->
                                envWrites answering settings $ \under -> do
                                    let (network, provider) = capReads under
                                    k
                                        under
                                            { capReads =
                                                ( network
                                                , provider
                                                    { Cage.acquire =
                                                        \at action -> do
                                                            modifyIORef'
                                                                opened
                                                                (+ 1)
                                                            Cage.acquire
                                                                provider
                                                                at
                                                                action
                                                    }
                                                )
                                            }
                            }
                (env, _) <-
                    if shown
                        then listening counting
                        else pure (counting, pure [])
                _ <-
                    runState
                        rig
                        env
                        "alice"
                        "unsettled"
                        ["--seed", T.unpack (renderOutRef first)]
                _ <- pure caps
                readIORef opened
        hidden <- views False
        views True `shouldReturn` hidden + 1
    it "stops a caller of the creation with the failure it can catch" $
        withStateRig $ \rig -> do
            (env, _) <-
                answeringSecondAs rig (Cage.SubmitUncertain "no word")
            a <- creationOf rig
            caught <-
                try @CommandFailure
                    ( withOpenedSigner (stateCreateWrite a) $ \ws ->
                        runStateCreate
                            "registry create"
                            env
                            inspecting
                            a{stateCreateWrite = ws}
                    )
            either
                ( \(CommandFailure _ why _) ->
                    why `shouldSatisfy` (not . isInfixOf "--seed")
                )
                (const (fail "it did not stop"))
                caught
    it "leaves a caller a wait it can catch" $
        withStateRig $ \rig -> do
            (env, _) <- answeringSecondBy rig neverAnswered
            a <- creationOf rig
            caught <-
                try @WaitFailure
                    ( withOpenedSigner (stateCreateWrite a) $ \ws ->
                        runStateCreate
                            "registry create"
                            env
                            inspecting
                            a{stateCreateWrite = ws}
                    )
            either
                (\failure -> waitStage failure `shouldBe` SubmissionWait)
                (const (fail "it did not stop"))
                caught
    describe "run again with the seed it names" $ do
        it "is refused, nothing handed over, once the first has landed" $
            withStateRig $ \rig -> do
                (env, _) <-
                    answeringSecondAs rig (Cage.SubmitUncertain "no word")
                (_, (token, seed), _) <- createdListening rig env []
                (again, sent) <- answeringWith rig (const Nothing)
                r <- createdWith rig again seed
                runExit r `shouldNotBe` ExitSuccess
                reasonOf r
                    `shouldSatisfy` T.isInfixOf "is not an unspent output"
                sent `shouldReturn` []
                registriesMade rig `shouldReturn` [token]
        it
            "cannot make a second one while the provider has not seen the first"
            $ withStateRig
            $ \rig -> do
                held <- newIORef Nothing
                (env, _) <-
                    withheldSecond rig (writeIORef held . Just)
                (_, (token, seed), _) <- createdListening rig env []
                -- the provider's view of the chain before the first landed
                behind <- chainNow (rigChain rig) >>= newRawChain
                first <-
                    readIORef held >>= maybe (fail "nothing held") pure
                _ <- capSubmit (capabilities rig) first
                registriesMade rig `shouldReturn` [token]
                (lagging, sent) <- readingFrom rig behind
                -- while the first could still land, it stops on the journal
                stopped <- createdWith rig lagging seed
                runExit stopped `shouldNotBe` ExitSuccess
                sent `shouldReturn` []
                -- past its end, the ledger refuses the second
                jumpChainTo behind (endOfBody (signedTx first) + 1)
                refused <- createdWith rig lagging seed
                runExit refused `shouldBe` ExitFailure 11
                length <$> sent `shouldReturn` 1
                registriesMade rig `shouldReturn` [token]
        it "makes no second one when the first lands after its window closed" $
            withStateRig $ \rig -> do
                held <- newIORef Nothing
                env <-
                    keptSecondThen
                        rig
                        held
                        (gaveUp SessionConfirmationWait (Just 1))
                (_, (token, seed), _) <- createdListening rig env []
                registriesMade rig `shouldReturn` []
                first <-
                    readIORef held >>= maybe (fail "nothing held") pure
                _ <- capSubmit (capabilities rig) first
                (again, sent) <- answeringWith rig (const Nothing)
                r <- createdWith rig again seed
                runExit r `shouldNotBe` ExitSuccess
                sent `shouldReturn` []
                registriesMade rig `shouldReturn` [token]
        it "creates that same registry when the first never landed" $
            withStateRig $ \rig -> do
                held <- newIORef Nothing
                (env, _) <- withheldSecond rig (writeIORef held . Just)
                (_, (token, seed), _) <- createdListening rig env []
                first <-
                    readIORef held >>= maybe (fail "nothing held") pure
                registriesMade rig `shouldReturn` []
                jumpChainTo (rigChain rig) (endOfBody (signedTx first) + 1)
                r <- createdWith rig (envOf rig) seed
                runExit r `shouldBe` ExitSuccess
                textAt "stateToken" (runReceipt r) `shouldBe` Just token
                registriesMade rig `shouldReturn` [token]
  where
    createArgs = ["registry", "create"] <> policyArgs
    creationOf rig = do
        first : _ <- spareSeeds rig
        either (fail . show) createArguments $
            parseCommand
                ( commandLine
                    rig
                    "alice"
                    (createArgs <> ["--seed", T.unpack (renderOutRef first)])
                )
    createArguments = \case
        StateCreate a -> pure a
        _ -> fail "not a creation"
    createdWith rig env seed =
        runViaHost
            inspecting
            rig
            env
            "alice"
            "again"
            (createArgs <> ["--seed", T.unpack seed])
    neverAnswered signed =
        throwIO
            WaitFailure
                { waitStage = SubmissionWait
                , waitTxId = txIdTx (signedTx signed)
                , waitElapsed = 1
                , waitBound = 1
                , waitClosedAt = Nothing
                }

-- | Where the journal of the rig wallet's creations is.
creationJournalFile :: Rig -> IO FilePath
creationJournalFile rig = do
    script <- stateScriptOf rig
    pure $
        managedDir
            (rigDir rig </> "alice")
            42
            (statePolicy script, AssetName mempty)
            (walletPartition (rigWallet rig))
            </> "journal.jsonl"

{- | An environment whose second submission is kept here instead of reaching
the chain, and answered as unknown.
-}
withheldSecond
    :: Rig -> (SignedTx -> IO ()) -> IO (Env, IO [ConwayTx])
withheldSecond rig keep = do
    sent <- newIORef []
    let caps = capabilities rig
        watching =
            caps
                { capSubmit = \signed -> do
                    modifyIORef' sent (<> [signedTx signed])
                    here <- length <$> readIORef sent
                    if here == 2
                        then do
                            keep signed
                            pure (Cage.SubmitUncertain "no word")
                        else capSubmit caps signed
                }
    pure ((envOf rig){envWrites = \_ k -> k watching}, readIORef sent)

{- | An environment that reads this view of the chain and submits to the rig's
chain, which refuses a transaction spending an output it no longer holds, as
the ledger does.
-}
readingFrom :: Rig -> RawChain -> IO (Env, IO [ConwayTx])
readingFrom rig behind = do
    sent <- newIORef []
    let caps = capabilities rig
        (network, provider) = rawChainProvider behind
        watching =
            caps
                { capReads =
                    ( network
                    , observeProvider
                        unverifiedVerifier
                        (\_ -> pure ())
                        provider
                    )
                , capSubmit = \signed -> do
                    modifyIORef' sent (<> [signedTx signed])
                    live <- csUTxO <$> chainNow (rigChain rig)
                    let spent =
                            Set.toList
                                (signedTx signed ^. bodyTxL . inputsTxBodyL)
                    if all (`Map.member` live) spent
                        then capSubmit caps signed
                        else refusedByTheService markedRefusal signed
                }
    pure ((envOf rig){envWrites = \_ k -> k watching}, readIORef sent)

{- | An environment whose second submission is kept here instead of reaching
the chain and answered as accepted, and whose second confirmation is this.
-}
keptSecondThen
    :: Rig
    -> IORef (Maybe SignedTx)
    -> (ConwayTx -> IO ())
    -> IO Env
keptSecondThen rig held ending = do
    submissions <- newIORef (0 :: Int)
    confirmations <- newIORef (0 :: Int)
    let caps = capabilities rig
        watching =
            caps
                { capSubmit = \signed -> do
                    modifyIORef' submissions (+ 1)
                    here <- readIORef submissions
                    if here == 2
                        then do
                            writeIORef held (Just signed)
                            pure $
                                Cage.SubmitAccepted (txIdTx (signedTx signed))
                        else capSubmit caps signed
                , capConfirm = \signed -> do
                    modifyIORef' confirmations (+ 1)
                    here <- readIORef confirmations
                    if here == 2
                        then ending signed
                        else capConfirm caps signed
                }
    pure (envOf rig){envWrites = \_ k -> k watching}

{- | Every registry the chain holds under the state script's policy, by its
state token: each token under it whose own locator is on the chain too.
-}
registriesMade :: Rig -> IO [Text]
registriesMade rig = do
    script <- stateScriptOf rig
    live <- csUTxO <$> chainNow (rigChain rig)
    let policy@(PolicyID hash) = statePolicy script
        names =
            [ name
            | out <- Map.elems live
            , let MaryValue _ (MultiAsset held) = out ^. valueTxOutL
            , (name, quantity) <-
                maybe [] Map.toList (Map.lookup policy held)
            , quantity == 1
            ]
        locatorOf =
            locatorTokenName
                . RegistryIdentity (StatePolicyId (scriptHashBytes hash))
    pure
        [ spellToken (policy, name)
        | name <- names
        , locatorOf name `elem` names
        ]

-- | The slot a body's validity ends at.
endOfBody :: ConwayTx -> SlotNo
endOfBody tx = case tx ^. bodyTxL . vldtTxBodyL of
    ValidityInterval _ (SJust end) -> end
    _ -> error "no end"
