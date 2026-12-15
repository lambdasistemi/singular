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

import Cardano.Ledger.Api.Tx (bodyTxL, witsTxL)
import Cardano.Ledger.Api.Tx.Body
    ( inputsTxBodyL
    , referenceInputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( addrTxOutL
    , mkBasicTxOut
    , referenceScriptTxOutL
    , valueTxOutL
    )
import Cardano.Ledger.Api.Tx.Wits (scriptTxWitsL)
import Cardano.Ledger.BaseTypes
    ( Inject (..)
    , Network (Testnet)
    , StrictMaybe (..)
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (hashScript)
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle (Bundle (..), decodeBundle)
import Control.Concurrent
    ( newEmptyMVar
    , putMVar
    , takeMVar
    , threadDelay
    )
import Control.Concurrent.Async (async, cancel, race, waitCatch)
import Control.Monad (forM, forM_, void, when)
import Control.Tracer (Tracer (..))
import Crypto.Hash qualified as Hash (Digest, SHA256, hash)
import Data.Aeson qualified as Aeson
    ( KeyValue ((.=))
    , Value (Array, Bool, Null, Object, String)
    , decodeStrict
    , encode
    , object
    , toJSON
    )
import Data.Aeson.KeyMap qualified as KeyMap (insert)
import Data.ByteArray.Encoding qualified as Encoding
    ( Base (Base64)
    , convertToBase
    )
import Data.ByteString qualified as BS
    ( ByteString
    , concat
    , isInfixOf
    , length
    , readFile
    , replicate
    , writeFile
    )
import Data.ByteString.Base16 qualified as B16 (encode)
import Data.ByteString.Lazy qualified as LBS (toStrict)
import Data.ByteString.Short qualified as SBS (fromShort)
import Data.Foldable (toList)
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Map.Strict qualified as Map (keys, singleton)
import Data.Maybe (fromMaybe, isJust, mapMaybe)
import Data.Text (Text)
import Data.Text qualified as T
    ( isInfixOf
    , isPrefixOf
    , pack
    , takeWhile
    , unpack
    )
import Data.Text.Encoding qualified as TE (decodeUtf8, encodeUtf8)
import Lens.Micro ((&), (.~), (^.))
import Singular.CLI (runHosted)
import Singular.CLI.Command (CLIError (..), parseCommand)
import Singular.CLI.CommandRunSpec
    ( Rig (..)
    , Run (..)
    , capabilities
    , captured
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
import Singular.CLI.ManagedState (managedDir, walletPartition)
import Singular.CLI.Receipt (JournalEntry (..), readJournal)
import Singular.CLI.Registry (registryFields)
import Singular.CLI.Session (Env (..), koiosEnv, txIdHex)
import Singular.CLI.State (neutralHost)
import Singular.CLI.Trace (renderJsonLine)
import Singular.CLI.Trace qualified as Trace
import Singular.Provider.Koios.FakeServer
    ( Scene
    , Seen (..)
    , replayFixtures
    , respond
    , withFakeKoios
    )
import Singular.Provider.Koios.Recorded (loadFixtureSet)
import Singular.Provider.Koios.Runtime (koiosSource)
import Singular.Registry.Blueprint (loadBlueprint)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Deployment (parseOutRef, renderOutRef)
import Singular.Registry.Evidence
    ( Evidenced (..)
    , NoWitness
    , unverifiedVerifier
    )
import Singular.Registry.Ledger (ConwayEra, TxOut)
import Singular.Registry.LedgerProvider
    ( OutputQuery (..)
    , Session
    )
import Singular.Registry.LedgerProvider qualified as Cage
    ( LedgerProvider (acquire)
    , Session (outputs)
    , SubmitResult (SubmitAccepted, SubmitFailed, SubmitUncertain)
    )
import Singular.Registry.RawChainFixture
    ( jumpChainTo
    , rawChainProvider
    )
import Singular.Registry.SessionEvidence
    ( FactRecord (..)
    , observeProvider
    )
import Singular.Registry.SessionIO qualified as SessionIO
    ( withLatest
    )
import Singular.Registry.Signing (signedTx)
import Singular.Registry.SyntheticLedger (unitProgram)
import Singular.Registry.TimeSource (networkDataFile)
import Singular.Registry.TxBuilder.Internal
    ( addrFromKeyHashBytes
    , computeScriptHash
    , emptyRoot
    , scriptFromBytes
    , scriptHashBytes
    )
import Singular.Registry.TxBuilder.Publication (selectFunding)
import Singular.Registry.Wallet (Wallet (..), bech32Address)
import Singular.State.Assemble (inlineDatumOf, readOutputs)
import Singular.State.Preimage (stateTokenName)
import Singular.State.Records (stateDatum)
import Singular.State.Script
    ( ScriptSource (..)
    , StateScript (..)
    , stateAddress
    , statePolicy
    , stateScriptFromBlueprint
    )
import Singular.State.StateWorld (hourPastTip, validityOf)
import System.Directory (createDirectoryIfMissing, doesFileExist)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec
    ( Spec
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
    )

spec :: Spec
spec = describe "singular registry create" $ do
    parserRows
    creationRows
    interruptionRows
    evidenceRows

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
keyFile = ["--wallet-skey", "alice.skey"]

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
answeringSecondAs rig answerGiven = do
    sent <- newIORef []
    let caps = capabilities rig
        watching =
            caps
                { capSubmit = \signed -> do
                    before <- readIORef sent
                    modifyIORef' sent (<> [signedTx signed])
                    answer <- capSubmit caps signed
                    pure $ case (before, answer) of
                        (_ : _, Cage.SubmitAccepted _) -> answerGiven
                        _ -> answer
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
                "the command ends as node-unavailable and its receipt names the exchange the service saw"
                $ withStateRig
                $ \rig -> forM_ startupAnswers $ \answer@(status, body) -> do
                    startup <- refusedAtStartup rig answer
                    startupExit startup `shouldBe` ExitFailure 12
                    outcomeOf (startupReceipt startup)
                        `shouldBe` Just "node-unavailable"
                    session <- startupSession startup
                    let asked =
                            length
                                [ ()
                                | seen <- startupRequests startup
                                , seenPath seen == "/cli_protocol_params"
                                ]
                    case [ source
                         | source <- fromMaybe [] (elementsAt "rawSources" session)
                         , textAt "call" source == Just "cli_protocol_params"
                         ] of
                        [source] -> do
                            valueAt "attempts" source
                                `shouldBe` Just (Aeson.toJSON asked)
                            (valueAt "result" source >>= valueAt "status")
                                `shouldBe` Just (Aeson.toJSON status)
                            -- the client refused this answer, whatever its status:
                            -- its bytes stay out of the public evidence
                            (valueAt "result" source >>= textAt "bodyHex")
                                `shouldBe` Nothing
                            (valueAt "result" source >>= valueAt "headers")
                                `shouldBe` Nothing
                            (valueAt "result" source >>= valueAt "bodyOmitted")
                                `shouldBe` Just (Aeson.Bool True)
                            (valueAt "result" source >>= valueAt "bodyBytes")
                                `shouldBe` Just (Aeson.toJSON (BS.length body))
                        other ->
                            fail
                                ( "not one exchange of the startup read: "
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
                "the evidence's facts are the reads the session made, and the refusal is the detail the provider traced for that read, whatever the service answered"
                $ withStateRig
                $ \rig -> do
                    refusals <- forM startupAnswers $ \answer -> do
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
                        let call = fromMaybe "" (textAt "name" read')
                            tag = fromMaybe "" (textAt "errorClass" read')
                        detail <- case textAt "refusal" read' of
                            Just text -> pure text
                            Nothing ->
                                fail
                                    "the provider's trace of the failed read carries no refusal detail"
                        label <- case lookup call factLabels of
                            Just one -> pure one
                            Nothing -> fail ("a read the receipt has no label for: " <> show call)
                        case fromMaybe [] (elementsAt "facts" session) of
                            [fact] -> do
                                textAt "query" fact `shouldBe` Just label
                                textAt "verdict" fact `shouldBe` Just "Refused"
                                valueAt "value" fact
                                    `shouldBe` Just (Aeson.object ["refusal" Aeson..= detail])
                            other ->
                                fail
                                    ( "not one fact of the session: "
                                        <> show (length other)
                                    )
                        -- the constructor the trace names is the one the detail begins with
                        T.takeWhile (/= ' ') detail `shouldBe` tag
                        pure detail
                    case refusals of
                        [first, second] -> first `shouldNotBe` second
                        other ->
                            fail
                                ( "two answers were served, not "
                                    <> show (length other)
                                )
            it
                "the public trace and receipt carry the safe fields of a refusal and none of the text the service sent, whether the status refuses the answer or the client does"
                $ withStateRig
                $ \rig ->
                    forM_
                        ( [ (startupAnswers !! 1, "RefusedByServer 403", marker403)
                          , (serverFailing, "ServerFailing 500", marker500)
                          ]
                            <> refusedTwoXx
                        )
                        $ \(answer, safe, marker) -> do
                            startup <- refusedAtStartup rig answer
                            startupExit startup `shouldBe` ExitFailure 12
                            -- everything public the command wrote: the receipt as printed,
                            -- and every line of the narrated trace
                            forM_
                                [ ("receipt", startupOut startup)
                                , ("trace", startupTraceBytes startup)
                                ]
                                $ \(surface, bytes) ->
                                    forM_ [marker, B16.encode marker] $ \needle ->
                                        (surface, needle `BS.isInfixOf` bytes)
                                            `shouldBe` (surface :: String, False)
                            -- the safe fields of the refusal are there, in the trace and in
                            -- the receipt
                            (opened, _) <- case openedSessions startup of
                                [one] -> pure one
                                other ->
                                    fail
                                        ( "the provider opened "
                                            <> show (length other)
                                            <> " sessions, not one"
                                        )
                            detail <- case failedReads opened startup of
                                [line] | Just text <- textAt "refusal" line -> pure text
                                other ->
                                    fail
                                        ( "not one failed provider read with a refusal: "
                                            <> show (length other)
                                        )
                            let asked =
                                    length
                                        [ ()
                                        | seen <- startupRequests startup
                                        , seenPath seen == "/cli_protocol_params"
                                        ]
                            forM_
                                [ "ClientFailure"
                                , "call=CallCliProtocolParams"
                                , "attempts=" <> T.pack (show asked)
                                , safe
                                ]
                                $ \field -> detail `shouldSatisfy` T.isInfixOf field
                            maybe "" T.unpack (textAt "reason" (startupReceipt startup))
                                `shouldContain` T.unpack detail
            it
                "a 2xx answer the client refused is recorded in the raw sources by its status and size alone"
                $ withStateRig
                $ \rig -> forM_ refusedTwoXx $ \(answer@(status, body), _, _) -> do
                    startup <- refusedAtStartup rig answer
                    session <- startupSession startup
                    case [ source
                         | source <- fromMaybe [] (elementsAt "rawSources" session)
                         , textAt "call" source == Just "cli_protocol_params"
                         ] of
                        [source] -> do
                            let result = valueAt "result" source
                            (result >>= valueAt "status")
                                `shouldBe` Just (Aeson.toJSON status)
                            forM_ ["bodyHex", "headers"] $ \field ->
                                (result >>= valueAt field) `shouldBe` Nothing
                            (result >>= valueAt "bodyOmitted")
                                `shouldBe` Just (Aeson.Bool True)
                            (result >>= valueAt "bodyBytes")
                                `shouldBe` Just (Aeson.toJSON (BS.length body))
                        other ->
                            fail
                                ( "not one exchange of the startup read: "
                                    <> show (length other)
                                )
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
                        `shouldContain` "TokenFileUnreadable"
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
                    -- the read of the protocol parameters did succeed, and its
                    -- answer is still evidence
                    sources <- allRawSources startup
                    [ source
                      | source <- sources
                      , textAt "call" source == Just "cli_protocol_params"
                      ]
                        `shouldSatisfy` all
                            (\source -> isJust (valueAt "result" source >>= textAt "bodyHex"))
                    sources
                        `shouldSatisfy` any ((== Just "cli_protocol_params") . textAt "call")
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

{- | The ordinary staged create over the shipping Koios environment and a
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

{- | The ordinary staged create over the shipping Koios environment and a
loopback service with this script, on this network, with more flags.
-}
startedOver :: Rig -> Scene -> Int -> [String] -> IO Startup
startedOver rig scene magic extra = do
    traced <- newIORef []
    let env = koiosEnv (Tracer (\event -> modifyIORef' traced (event :)))
    withFakeKoios scene $ \url served -> do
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
        loadFixtureSet "test/fixtures/koios/preprod"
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
    , textAt "source" line == Just koiosSource
    , textAt "session" line == Just session
    , textAt "outcome" line == Just "failed"
    ]

-- | The one session of evidence a refused startup carries.
startupSession :: Startup -> IO Aeson.Value
startupSession startup = case valueAt "sessionEvidence" (startupReceipt startup) of
    Just (Aeson.Array sessions) | [one] <- toList sessions -> pure one
    other -> fail ("not one session of evidence: " <> take 200 (show other))
