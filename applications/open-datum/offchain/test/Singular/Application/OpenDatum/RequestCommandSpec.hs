{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}

{- |
Module      : Singular.Application.OpenDatum.RequestCommandSpec
Description : The registration commands of open datum, from the creation of a registry to a cleanup
License     : Apache-2.0

As an open-datum user I create a registry, book the registration of a key with
a payload and a deposit, and see a second wallet fold it from the chain alone:
the key's token lands in a holding that carries my payload and my deposit. If
nobody folds it I reclaim everything inside my window, and after the window
anyone cleans it up and my deposit comes back to me.

The rows run the packaged command lines in process, over the chain fixture and
the compiled validators of the release: the builders run the validators when
they build, so a transaction a command builds is one the validators accept.
Each command that sends keeps its transaction when the node's answer is lost
or the command is cancelled, and nothing is sent again on its own.
-}
module Singular.Application.OpenDatum.RequestCommandSpec (spec) where

import Control.Concurrent
    ( newEmptyMVar
    , putMVar
    , takeMVar
    , threadDelay
    )
import Control.Concurrent.Async (async, cancel, race, waitCatch)
import Control.Exception (throwIO)
import Control.Monad (forM, forM_, void, when, (>=>))
import Control.Tracer (Tracer (..), traceWith)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy.Char8 qualified as BSL
import Data.Either (fromLeft)
import Data.Foldable (toList)
import Data.IORef
    ( IORef
    , modifyIORef'
    , newIORef
    , readIORef
    , writeIORef
    )
import Data.List (find, isInfixOf, isPrefixOf, nub)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isNothing, mapMaybe)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text qualified as T
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Lens.Micro ((&), (.~), (^.))
import PlutusCore.Data qualified as PLC
import System.Directory
    ( doesDirectoryExist
    , doesFileExist
    , listDirectory
    , removeFile
    , removePathForcibly
    )
import System.Environment (lookupEnv)
import System.Exit (ExitCode (..))
import System.FilePath (takeExtension, takeFileName, (</>))
import Test.Hspec hiding (after, before, pending)

import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Api.Tx (bodyTxL, mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( feeTxBodyL
    , inputsTxBodyL
    , mintTxBodyL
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
import Cardano.Ledger.BaseTypes
    ( Network (Testnet)
    , StrictMaybe (..)
    , TxIx (TxIx)
    )
import Cardano.Ledger.Binary (decCBOR, decodeFullAnnotator)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway.TxBody (treasuryDonationTxBodyL)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)

import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , Producer (..)
    , bodyDeadline
    , bodyIdentity
    , bundleBytesHash
    , decodeBundle
    , encodeBundle
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( TextEnvelope (..)
    , transactionEnvelope
    )
import Singular.Application.OpenDatum.Command (parseOpenDatumCommand)
import Singular.Application.OpenDatum.CommandRunSpec
    ( Rig (..)
    , Run (..)
    , capabilities
    , envOf
    , evidenceOf
    , factRecordingEnv
    , fundOutput
    , magic
    , outcomeOf
    , runAt
    , runVaulted
    , runVia
    , runWithKey
    , savedBundles
    , shouldCarryEvidence
    , submissionsOf
    , textAt
    , withRigOf
    )
import Singular.Application.OpenDatum.CreationWorld (hourPastTip)
import Singular.Application.OpenDatum.Help (openDatumProgram)
import Singular.Application.OpenDatum.RequestWorld (validityOf)
import Singular.Application.OpenDatum.Requests.Records
    ( RegistrationData (..)
    , RequestParameters (..)
    , approvalNameOf
    , decodeConfiguration
    , decodeRegistration
    , liveDatum
    )
import Singular.Application.OpenDatum.Requests.Script
    ( RequestScript (..)
    , requestAddress
    , requestPolicy
    , requestScriptFromBlueprint
    )
import Singular.Application.OpenDatum.WorldAgreement
    ( agreesOnHeldAndAbsent
    , neighbourAbsent
    )
import Singular.CLI.Command (singularVersion)
import Singular.CLI.ManagedState (managedDir, walletPartition)
import Singular.CLI.Options (commandPaths)
import Singular.CLI.Payload (readPayloadFile)
import Singular.CLI.Promise
    ( matchesOutput
    , parsePromise
    , promiseKept
    , renderPromise
    )
import Singular.CLI.Receipt
    ( BundleState (..)
    , JournalEntry (..)
    , appendJournal
    , bodiesDir
    , bundleStates
    , journalPath
    , journalWaitingForSignatures
    , readJournal
    )
import Singular.CLI.Session (Env (..), txIdHex)
import Singular.CLI.Trace
    ( Ended (..)
    , Event (..)
    , How (..)
    , Trace (..)
    , TxEvent (..)
    )
import Singular.Registry.Blueprint (loadBlueprint)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Deployment (parseOutRef, renderOutRef)
import Singular.Registry.Evidence
    ( Evidenced
    , NoWitness
    , unverifiedVerifier
    )
import Singular.Registry.Ledger (ConwayEra, TxOut)
import Singular.Registry.LedgerProvider (OutputQuery (..), Session)
import Singular.Registry.LedgerProvider qualified as Cage
import Singular.Registry.PlainJson (PayloadSchema (..))
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , advanceChain
    , fundOutputs
    , jumpChainTo
    , originTransaction
    , rawChainProvider
    , recordTransaction
    )
import Singular.Registry.SessionEvidence
    ( FactRecord (..)
    , observeProvider
    )
import Singular.Registry.SessionIO qualified as SessionIO
import Singular.Registry.SessionServices qualified as Services
import Singular.Registry.Signing (signedTx)
import Singular.Registry.StateToken (parseStateToken)
import Singular.Registry.TrieState
    ( RegistryIdentity (..)
    , StatePolicyId (..)
    )
import Singular.Registry.TxBuilder.Internal
    ( addrKeyHashBytes
    , emptyRoot
    , scriptHashBytes
    )
import Singular.Registry.WaitTypes (WaitFailure (..), WaitStage (..))
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , loadWallet
    )
import Singular.State.Assemble (inlineDatumOf, readOutputs)
import Singular.State.Preimage
    ( activeTokenName
    , approvalName
    , terminationPreimage
    )
import Singular.State.Records (decodeStateDatum)
import Singular.State.Script
    ( ScriptSource (..)
    , StateScript (..)
    , statePolicy
    , stateScriptFromBlueprint
    , stateScriptHash
    )
import Singular.Testing.FakeService
    ( Seen (..)
    , respond
    , withFakeService
    )

spec :: Spec
spec = describe "the registration commands" $ do
    parserRows
    commandExtentRow
    lifecycleRows
    holdingLifecycleRows
    otherRegistryRows
    publicationRecoveryRows
    continueRows
    interruptionRows
    exclusionRows
    deadBundleRows
    openRunRows
    earlyRefusalRows
    evidenceRows
    worldAgreementRow

-- ---------------------------------------------------------
-- The command lines
-- ---------------------------------------------------------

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

aToken :: String
aToken = replicate 56 'a' <> "." <> replicate 64 'b'

aRef :: String
aRef = replicate 64 'c' <> "#0"

-- | The constructor a command line is read as, or why it is refused.
reading :: [String] -> Either String String
reading =
    either (Left . show) (Right . constructorName) . parseOpenDatumCommand
  where
    constructorName = concat . take 1 . words . show

-- | The kind of a refusal and the flag it names.
aboutRefusal :: Either String a -> Maybe (String, String)
aboutRefusal = \case
    Right _ -> Nothing
    Left shown ->
        Just
            ( concat (take 1 (words shown))
            , takeWhile (/= '"') (drop 1 (dropWhile (/= '"') shown))
            )

-- | Every command of the two groups: its words, a documented line, what it reads as.
commandLines :: [(String, [String], String)]
commandLines =
    [
        ( "inspect"
        , ["inspect"]
            <> dropFlag "--blueprint" node
            <> ["--state-token", aToken, "--key", "alpha", "--json"]
        , "OpenInspect"
        )
    ,
        ( "create"
        , ["create"] <> node <> keyFile
        , "OpenStateCreate"
        )
    ,
        ( "fold"
        , ["fold"]
            <> node
            <> ["--state-token", aToken, "--pending", aRef]
            <> keyFile
        , "OpenStateFold"
        )
    ,
        ( "insert"
        , ["insert"]
            <> node
            <> [ "--state-token"
               , aToken
               , "--key"
               , "alpha"
               , "--payload"
               , "payload.json"
               ]
            <> keyFile
        , "OpenRegistrationBook"
        )
    ,
        ( "reclaim"
        , ["reclaim"]
            <> node
            <> ["--state-token", aToken, "--pending", aRef]
            <> keyFile
        , "OpenRegistrationReclaim"
        )
    ,
        ( "cleanup"
        , ["cleanup"]
            <> node
            <> ["--state-token", aToken, "--pending", aRef]
            <> keyFile
        , "OpenRegistrationCleanup"
        )
    ,
        ( "update"
        , ["update"]
            <> node
            <> [ "--state-token"
               , aToken
               , "--holding"
               , aRef
               , "--payload"
               , "payload.json"
               ]
            <> keyFile
        , "OpenHoldingUpdate"
        )
    ,
        ( "terminate"
        , ["terminate"]
            <> node
            <> ["--state-token", aToken, "--holding", aRef]
            <> keyFile
        , "OpenHoldingTerminate"
        )
    ,
        ( "continue"
        , ["continue", replicate 64 'a']
            <> dropFlag "--blueprint" node
            <> ["--signing-key-vault", "alice.vault"]
        , "OpenContinue"
        )
    ]

lineOf :: String -> [String]
lineOf name = concat [line | (n, line, _) <- commandLines, n == name]

dropFlag :: String -> [String] -> [String]
dropFlag flag = \case
    f : _ : rest | f == flag -> rest
    w : rest -> w : dropFlag flag rest
    [] -> []

parserRows :: Spec
parserRows = describe "the command line" $ do
    forM_ commandLines $ \(name, line, constructor) ->
        it ("reads the documented line of " <> name) $
            reading line `shouldBe` Right constructor
    it
        "names the pending registration when reclaim or cleanup lack it"
        $ forM_ ["reclaim", "cleanup"]
        $ \name ->
            aboutRefusal (reading (dropFlag "--pending" (lineOf name)))
                `shouldBe` Just ("MissingFlag", "--pending")
    it "accepts a fold that discovers its pending requests" $
        reading (dropFlag "--pending" (lineOf "fold"))
            `shouldBe` Right "OpenStateFold"
    it "names the payload when a booking lacks it, and the key" $ do
        fmap
            snd
            ( aboutRefusal
                (reading (dropFlag "--payload" (lineOf "insert")))
            )
            `shouldBe` Just "--payload"
        fmap
            snd
            (aboutRefusal (reading (dropFlag "--key" (lineOf "insert"))))
            `shouldSatisfy` (`elem` [Just "--key", Just "--key-hex"])
    it
        "reads a pending registration that is no output reference as a bad value of a flag the command takes"
        $ do
            let refused =
                    reading
                        ( ["reclaim"]
                            <> node
                            <> ["--state-token", aToken, "--pending", "alice"]
                            <> keyFile
                        )
            aboutRefusal refused `shouldBe` Just ("BadValue", "--pending")
            fromLeft "" refused
                `shouldNotSatisfy` isInfixOf "is not a flag"
    it
        "takes no funding choice and no spending limit: the builders choose the funding"
        $ forM_ commandLines
        $ \(name, line, _) ->
            forM_ [["--fund-input", aRef], ["--max-outlay", "5000000"]] $ \extra ->
                (name, fmap snd (aboutRefusal (reading (line <> extra))))
                    `shouldBe` (name, Just (concat (take 1 extra)))
    it "requires the holding reference for both holding commands" $
        forM_ ["update", "terminate"] $ \name ->
            aboutRefusal (reading (dropFlag "--holding" (lineOf name)))
                `shouldBe` Just ("MissingFlag", "--holding")
    it "requires the new payload only for update" $ do
        aboutRefusal
            (reading (dropFlag "--payload" (lineOf "update")))
            `shouldBe` Just ("MissingFlag", "--payload")
        aboutRefusal
            (reading (lineOf "terminate" <> ["--payload", "payload.json"]))
            `shouldBe` Just ("BadValue", "--payload")
    it
        "reads the five parameters of a registry's configuration, and refuses one that is not a number"
        $ do
            reading
                ( ["create"]
                    <> node
                    <> keyFile
                    <> [ "--process-time"
                       , "600000"
                       , "--reclaim-time"
                       , "300000"
                       , "--booking-width"
                       , "60000"
                       , "--registration-cost"
                       , "0"
                       , "--minimum-tip"
                       , "0"
                       ]
                )
                `shouldBe` Right "OpenStateCreate"
            fmap
                snd
                ( aboutRefusal
                    ( reading
                        (["create"] <> node <> keyFile <> ["--booking-width", "wide"])
                    )
                )
                `shouldBe` Just "--booking-width"
    it "refuses every retired command group and grouped command"
        $ forM_
            [ ["state"]
            , ["state", "create"]
            , ["state", "fold"]
            , ["registration"]
            , ["registration", "book"]
            , ["registration", "reclaim"]
            , ["registration", "cleanup"]
            , ["holding"]
            , ["holding", "update"]
            , ["holding", "terminate"]
            ]
        $ \line ->
            fmap fst (aboutRefusal (reading line))
                `shouldBe` Just "UnknownCommand"

-- | Every command the program declares has a line above.
commandExtentRow :: Spec
commandExtentRow =
    it "has a documented line for every command the program declares" $ do
        let declared =
                [ unwords path
                | path <- commandPaths (openDatumProgram singularVersion)
                , not (null path)
                ]
            covered = [name | (name, _, _) <- commandLines]
        declared `shouldNotBe` []
        filter (`notElem` covered) declared `shouldBe` []
        filter (`notElem` declared) covered `shouldBe` []

-- ---------------------------------------------------------
-- The rig, with the compiled validators
-- ---------------------------------------------------------

{- | The blueprint of the release: the validators of the open-datum tree and of
the Singular tree in one file, as the release archive carries them.
-}
releaseBlueprint :: IO Aeson.Value
releaseBlueprint = do
    paths <-
        forM ["OPEN_DATUM_BLUEPRINT", "SINGULAR_STATE_BLUEPRINT"] $ \name ->
            lookupEnv name >>= \case
                Just path | not (null path) -> pure path
                _ ->
                    fail (name <> " is not set: the rows need the compiled validators")
    parts <-
        forM paths (Aeson.eitherDecodeFileStrict' >=> either fail pure)
    let objects = [o | Aeson.Object o <- parts]
        validators =
            nub
                [ v
                | o <- objects
                , Just (Aeson.Array vs) <- [KeyMap.lookup "validators" o]
                , v <- toList vs
                ]
        definitions =
            Aeson.Object . foldr KeyMap.union KeyMap.empty $
                [ d
                | o <- objects
                , Just (Aeson.Object d) <- [KeyMap.lookup "definitions" o]
                ]
        preamble =
            fromMaybe Aeson.Null . mapMaybe' $
                [p | o <- objects, Just p <- [KeyMap.lookup "preamble" o]]
    pure . Aeson.Object . KeyMap.fromList $
        [ ("preamble", preamble)
        , ("validators", Aeson.toJSON validators)
        , ("definitions", definitions)
        ]
  where
    mapMaybe' = \case
        p : _ -> Just p
        [] -> Nothing

withReleaseRig :: (Rig -> IO a) -> IO a
withReleaseRig use = do
    blueprint <- releaseBlueprint
    withRigOf blueprint pure $ \rig -> do
        result <- use rig
        -- a saved run can be gone on with only when the window of each of
        -- its transactions ends, so every one these commands send has one
        sent <- readIORef (rigSubmitted rig)
        [ txIdHex tx
          | tx <- sent
          , ValidityInterval _ SNothing <- [tx ^. bodyTxL . vldtTxBodyL]
          ]
            `shouldBe` []
        pure result

-- | The scripts of the release for the registries the rows create.
data Scripts = Scripts
    { scRequest :: RequestScript
    , scState :: StateScript
    }

scriptsOf :: Rig -> IO Scripts
scriptsOf rig = do
    blueprint <- loadBlueprint (rigBlueprint rig) >>= either fail pure
    state <- either fail pure (stateScriptFromBlueprint blueprint)
    let stateHash = stateScriptHash (StateScript state Attached)
    request <-
        either
            fail
            (\s -> pure (RequestScript s Attached))
            (requestScriptFromBlueprint blueprint stateHash)
    pure (Scripts request (StateScript state Attached))

viewing :: Rig -> (Session NoWitness IO -> IO a) -> IO a
viewing rig = SessionIO.withLatest (rawChainProvider (rigChain rig))

outputsFor :: Rig -> OutputQuery -> IO [(TxIn, TxOut ConwayEra)]
outputsFor rig query =
    viewing rig $ \session ->
        readOutputs session query >>= either (fail . show) pure

-- | Whether an output is still live.
isLive :: Rig -> TxIn -> IO Bool
isLive rig ref =
    viewing rig $ \session ->
        either (const False) (not . null) <$> readOutputs session (AtTxIn ref)

-- | Whatever is live at an address.
liveAt :: Rig -> Addr -> IO [(TxIn, TxOut ConwayEra)]
liveAt rig address = outputsFor rig (AtAddress address)

-- | The parameters every row creates its registry with.
parametersGiven :: RequestParameters
parametersGiven =
    RequestParameters
        { rpRegistrationCost = 2_000_000
        , rpMinimumTip = 1_000_000
        , rpProcessTime = 600_000
        , rpRetractTime = 600_000
        , rpBookingWidth = 60_000
        }

parameterFlags :: [String]
parameterFlags =
    [ "--registration-cost"
    , show (rpRegistrationCost parametersGiven)
    , "--minimum-tip"
    , show (rpMinimumTip parametersGiven)
    , "--process-time"
    , show (rpProcessTime parametersGiven)
    , "--reclaim-time"
    , show (rpRetractTime parametersGiven)
    , "--booking-width"
    , show (rpBookingWidth parametersGiven)
    ]

run' :: Rig -> String -> [String] -> IO Run
run' rig = runAt rig "registry"

-- | The registry the first command of a lifecycle creates, as a person passes it on.
createdRegistry :: Rig -> IO (Run, String)
createdRegistry rig = do
    r <- run' rig "create" (["create"] <> parameterFlags)
    outcomeOf (runReceipt r) `shouldBe` Just "success"
    token <-
        maybe
            (fail "no state token in the creation's receipt")
            (pure . T.unpack)
            $ textAt "stateToken" (runReceipt r)
    pure (r, token)

-- | The booking line of a key.
bookLine :: Rig -> String -> String -> [String]
bookLine rig token key =
    [ "insert"
    , "--state-token"
    , token
    , "--key"
    , key
    , "--payload"
    , rigDir rig </> "payload.json"
    , "--deposit"
    , "2000000"
    , "--tip"
    , "1000000"
    ]

pendingFlags :: String -> TxIn -> [String]
pendingFlags token ref =
    ["--state-token", token, "--pending", T.unpack (renderOutRef ref)]

-- | A second wallet: a key file, its wallet and an output to pay with.
secondWallet :: Rig -> IO (FilePath, Wallet)
secondWallet rig = do
    let keyPath = rigDir rig </> "bob.skey"
    BS.writeFile keyPath (B16.encode (BC.replicate 32 'b'))
    wallet <- loadWallet (fromIntegral magic) keyPath
    _ <- fundOutputs (rigChain rig) 90 [bobOutput wallet]
    pure (keyPath, wallet)

{- | The one output the second wallet starts with, made by a second origin
transaction of the chain.
-}
bobOutput :: Wallet -> TxOut ConwayEra
bobOutput wallet =
    mkBasicTxOut (walletAddr wallet) (MaryValue (Coin 500_000_000) mempty)

-- | Where that output is.
bobFunding :: Wallet -> TxIn
bobFunding wallet =
    TxIn (txIdTx (originTransaction 90 [bobOutput wallet])) (TxIx 0)

registryOf :: String -> IO (PolicyID, AssetName)
registryOf token =
    either (fail . T.unpack) pure (parseStateToken (T.pack token))

identityOf :: (PolicyID, AssetName) -> RegistryIdentity
identityOf (PolicyID policy, name) =
    RegistryIdentity (StatePolicyId (scriptHashBytes policy)) name

pendingOf :: Run -> IO TxIn
pendingOf r =
    maybe
        (fail "no pending registration in the receipt")
        (either fail pure . parseOutRef)
        $ textAt "pending" (runReceipt r)

-- | The registration a pending output carries.
registrationAt
    :: Rig -> TxIn -> IO (TxOut ConwayEra, RegistrationData)
registrationAt rig ref = do
    found <- outputsFor rig (AtTxIn ref)
    case found of
        [(_, out)] ->
            maybe
                (fail "the output carries no registration")
                (pure . (,) out)
                (inlineDatumOf out >>= decodeRegistration Testnet)
        _ -> fail "the pending registration is not on the chain"

holdsOf :: (PolicyID, AssetName) -> TxOut ConwayEra -> Integer
holdsOf (policy, name) out =
    let MaryValue _ (MultiAsset assets) = out ^. valueTxOutL
    in  fromMaybe 0 (Map.lookup policy assets >>= Map.lookup name)

-- | Move the chain to the first slot after the millisecond has come.
reachMillisecond :: Rig -> Integer -> IO ()
reachMillisecond rig ms = do
    slot <- viewing rig $ \session -> SessionIO.ceilingSlot session ms
    jumpChainTo (rigChain rig) (SlotNo (fromIntegral (unSlotNo slot) + 1))

-- ---------------------------------------------------------
-- The life of a registration
-- ---------------------------------------------------------

lifecycleRows :: Spec
lifecycleRows = describe "from a registry to a cleanup" $ do
    it
        "keeps the explicitly chosen seed for creation through both publications"
        $ withReleaseRig
        $ \rig -> do
            let seed = fundOutput 2
            (env, sent) <- recordingEnv rig
            r <-
                runKeyed
                    rig
                    env
                    (rigKey rig)
                    "chosen seed"
                    ( ["create"]
                        <> parameterFlags
                        <> ["--seed", T.unpack (renderOutRef seed)]
                    )
            transactions <- sent
            forM_ (take 2 transactions) $ \publication ->
                toList (publication ^. bodyTxL . inputsTxBodyL)
                    `shouldNotContain` [seed]
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            textAt "seed" (runReceipt r) `shouldBe` Just (renderOutRef seed)
            case transactions of
                [statePublication, requestPublication, creation] -> do
                    toList (statePublication ^. bodyTxL . inputsTxBodyL)
                        `shouldNotContain` [seed]
                    toList (requestPublication ^. bodyTxL . inputsTxBodyL)
                        `shouldNotContain` [seed]
                    toList (creation ^. bodyTxL . inputsTxBodyL) `shouldContain` [seed]
                _ -> expectationFailure "creation did not follow both publications"

    it
        "creates a registry: the state, its configuration record with the parameters given, and the scripts published once"
        $ withReleaseRig
        $ \rig -> do
            scripts <- scriptsOf rig
            (r, token) <- createdRegistry rig
            textAt "command" (runReceipt r) `shouldBe` Just "create"
            [step | (step, _, _, _) <- submissionsOf (runReceipt r)]
                `shouldBe` ["publish-state-script", "publish-application-script", "create"]
            registry <- registryOf token
            states <- outputsFor rig (HoldingAsset registry)
            case states of
                [(_, out)] -> do
                    holdsOf registry out `shouldBe` 1
                    (inlineDatumOf out >>= decodeStateDatum) `shouldBe` Just emptyRoot
                _ ->
                    expectationFailure "the registry's state is not exactly one output"
            records <- liveAt rig (requestAddress Testnet (scRequest scripts))
            mapMaybe (\(_, o) -> inlineDatumOf o >>= decodeConfiguration) records
                `shouldBe` [parametersGiven]
            fst registry `shouldBe` statePolicy (scState scripts)
            r2 <- run' rig "second create" (["create"] <> parameterFlags)
            outcomeOf (runReceipt r2) `shouldBe` Just "success"
            [step | (step, _, _, _) <- submissionsOf (runReceipt r2)]
                `shouldBe` ["create"]
            textAt "stateToken" (runReceipt r2)
                `shouldNotBe` textAt "stateToken" (runReceipt r)

    it
        "books a registration: a pending registration at the request address that holds its approval, with the deadlines the registry's configuration gives"
        $ withReleaseRig
        $ \rig -> do
            scripts <- scriptsOf rig
            (_, token) <- createdRegistry rig
            r <- run' rig "book" (bookLine rig token "alpha")
            runExit r `shouldBe` ExitSuccess
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            textAt "command" (runReceipt r) `shouldBe` Just "insert"
            [step | (step, _, _, _) <- submissionsOf (runReceipt r)]
                `shouldBe` ["book"]
            ref <- pendingOf r
            (out, registration) <- registrationAt rig ref
            out ^. addrTxOutL
                `shouldBe` requestAddress Testnet (scRequest scripts)
            rdKey registration `shouldBe` BC.pack "alpha"
            rdDeposit registration `shouldBe` 2_000_000
            rdRefundAddress registration `shouldBe` walletAddr (rigWallet rig)
            rdProcessDeadline registration - rdBookedAt registration
                `shouldBe` rpProcessTime parametersGiven
            rdReclaimEnd registration - rdProcessDeadline registration
                `shouldBe` rpRetractTime parametersGiven
            approval <-
                maybe (fail "no approval name") pure (approvalNameOf registration)
            holdsOf (requestPolicy (scRequest scripts), approval) out `shouldBe` 1
            let Coin held = out ^. coinTxOutL
            held `shouldSatisfy` (>= 3_000_000)

    it
        "folds a booked registration for a second wallet from the chain alone: the key's token lands in the holding with the payload and the deposit"
        $ withReleaseRig
        $ \rig -> do
            scripts <- scriptsOf rig
            (_, token) <- createdRegistry rig
            booked <- run' rig "book" (bookLine rig token "alpha")
            ref <- pendingOf booked
            (_, registration) <- registrationAt rig ref
            approval <-
                maybe (fail "no approval name") pure (approvalNameOf registration)
            (keyPath, bob) <- secondWallet rig
            alicesOutputs <- map fst <$> liveAt rig (walletAddr (rigWallet rig))
            already <- length <$> readIORef (rigSubmitted rig)
            r <-
                runWithKey
                    keyPath
                    rig
                    "fold"
                    (["fold"] <> pendingFlags token ref)
            runExit r `shouldBe` ExitSuccess
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            textAt "command" (runReceipt r) `shouldBe` Just "fold"
            transactions <- readIORef (rigSubmitted rig)
            length transactions - already `shouldBe` 1
            -- built from the chain alone by the second wallet: it spends nothing of the booker's
            let fold = last transactions
                spent = toList (fold ^. bodyTxL . inputsTxBodyL)
            spent `shouldContain` [ref]
            filter (`elem` alicesOutputs) spent `shouldBe` []
            -- the pending registration and its approval are gone
            isLive rig ref `shouldReturn` False
            approvals <-
                outputsFor
                    rig
                    (HoldingAsset (requestPolicy (scRequest scripts), approval))
            approvals `shouldBe` []
            -- the key's token is in the holding the booking committed, with its payload and deposit
            registry <- registryOf token
            payload <- readPayloadFile PlainSchema (rigDir rig </> "payload.json")
            let key = rdKey registration
                active = (fst registry, activeTokenName (identityOf registry) key)
                controller = addrKeyHashBytes (walletAddr (rigWallet rig))
            holdings <- outputsFor rig (HoldingAsset active)
            case holdings of
                [(_, out)] -> do
                    out ^. addrTxOutL `shouldBe` rdHoldingAddress registration
                    holdsOf active out `shouldBe` 1
                    inlineDatumOf out
                        `shouldBe` Just
                            (liveDatum (identityOf registry) key controller 2_000_000 payload)
                    let Coin kept = out ^. coinTxOutL
                    kept `shouldSatisfy` (>= 2_000_000)
                _ -> expectationFailure "the key's token is not in exactly one holding"
            -- the state's root moved
            states <- outputsFor rig (HoldingAsset registry)
            case states of
                [(_, out)] ->
                    (inlineDatumOf out >>= decodeStateDatum) `shouldNotBe` Just emptyRoot
                _ ->
                    expectationFailure "the registry's state is not exactly one output"
            bobOutputs <- liveAt rig (walletAddr bob)
            map fst bobOutputs
                `shouldNotContain` [bobFunding bob]

    it
        "returns everything to the refund address when the booker reclaims inside the window"
        $ withReleaseRig
        $ \rig -> do
            (_, token) <- createdRegistry rig
            booked <- run' rig "book" (bookLine rig token "alpha")
            ref <- pendingOf booked
            (out, registration) <- registrationAt rig ref
            reachMillisecond rig (rdProcessDeadline registration)
            r <-
                run'
                    rig
                    "reclaim"
                    (["reclaim"] <> pendingFlags token ref)
            runExit r `shouldBe` ExitSuccess
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            textAt "command" (runReceipt r) `shouldBe` Just "reclaim"
            isLive rig ref `shouldReturn` False
            alice <- liveAt rig (walletAddr (rigWallet rig))
            let Coin request = out ^. coinTxOutL
            [c | (_, o) <- alice, let Coin c = o ^. coinTxOutL, c >= request]
                `shouldSatisfy` (not . null)

    it
        "lets anyone clean up after the window: the deposit goes to the refund address, the rest to the cleaner"
        $ withReleaseRig
        $ \rig -> do
            (_, token) <- createdRegistry rig
            booked <- run' rig "book" (bookLine rig token "alpha")
            ref <- pendingOf booked
            (out, registration) <- registrationAt rig ref
            (keyPath, bob) <- secondWallet rig
            aliceBefore <- map fst <$> liveAt rig (walletAddr (rigWallet rig))
            reachMillisecond rig (rdReclaimEnd registration)
            r <-
                runWithKey
                    keyPath
                    rig
                    "cleanup"
                    (["cleanup"] <> pendingFlags token ref)
            runExit r `shouldBe` ExitSuccess
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            textAt "command" (runReceipt r) `shouldBe` Just "cleanup"
            isLive rig ref `shouldReturn` False
            -- the refund address received exactly the deposit, in an output of its own
            aliceAfter <- liveAt rig (walletAddr (rigWallet rig))
            let received =
                    [ c
                    | (i, o) <- aliceAfter
                    , i `notElem` aliceBefore
                    , let Coin c = o ^. coinTxOutL
                    ]
            received `shouldBe` [rdDeposit registration]
            -- the cleaner kept what the request held above the deposit, less the fee
            let Coin request = out ^. coinTxOutL
            bobOutputs <- liveAt rig (walletAddr bob)
            let Coin funded = Coin 500_000_000
                held = sum [c | (_, o) <- bobOutputs, let Coin c = o ^. coinTxOutL]
            held
                `shouldSatisfy` (> funded + (request - rdDeposit registration) - 2_000_000)

-- | Reach a holding using the public command surface alone.
reachedHolding :: Rig -> IO (String, TxIn)
reachedHolding rig = do
    (_, token) <- createdRegistry rig
    booked <- run' rig "book" (bookLine rig token "alpha")
    pending <- pendingOf booked
    folded <-
        run'
            rig
            "registration fold"
            (["fold"] <> pendingFlags token pending)
    outcomeOf (runReceipt folded) `shouldBe` Just "success"
    registry <- registryOf token
    held <-
        outputsFor
            rig
            ( HoldingAsset
                (fst registry, activeTokenName (identityOf registry) "alpha")
            )
    case held of
        [(ref, _)] -> pure (token, ref)
        _ -> fail "the registration fold did not leave one live holding"

holdingFlags :: String -> TxIn -> [String]
holdingFlags token ref = ["--state-token", token, "--holding", T.unpack (renderOutRef ref)]

holdingLifecycleRows :: Spec
holdingLifecycleRows = describe "the holding commands" $ do
    it
        "updates a reached holding and preserves its control, token value and deposit"
        $ withReleaseRig
        $ \rig -> do
            (token, ref) <- reachedHolding rig
            [(_, before)] <- outputsFor rig (AtTxIn ref)
            writeFile (rigDir rig </> "payload.json") "{\"updated\":42}"
            result <-
                run'
                    rig
                    "update"
                    ( ["update"]
                        <> holdingFlags token ref
                        <> ["--payload", rigDir rig </> "payload.json"]
                    )
            runExit result `shouldBe` ExitSuccess
            textAt "command" (runReceipt result) `shouldBe` Just "update"
            next <-
                maybe
                    (fail "no holding in receipt")
                    (either fail pure . parseOutRef)
                    (textAt "holding" (runReceipt result))
            [(_, after)] <- outputsFor rig (AtTxIn next)
            let MaryValue (Coin kept) afterTokens = after ^. valueTxOutL
                MaryValue _ beforeTokens = before ^. valueTxOutL
            let promise = matchesOutput after
                (tag, body) = T.breakOn ":" (renderPromise promise)
            parsePromise tag body `shouldBe` Just promise
            promiseKept promise after `shouldBe` True
            promiseKept promise before `shouldBe` False
            promiseKept promise (after & coinTxOutL .~ Coin 0) `shouldBe` False
            afterTokens `shouldBe` beforeTokens
            kept `shouldSatisfy` (>= 2_000_000)
            case (inlineDatumOf before, inlineDatumOf after) of
                ( Just (PLC.Constr 2 [control, old])
                    , Just (PLC.Constr 2 [control', new])
                    ) -> do
                        control' `shouldBe` control
                        new `shouldNotBe` old
                        expected <-
                            readPayloadFile PlainSchema (rigDir rig </> "payload.json")
                        new `shouldBe` expected
                _ -> expectationFailure "the update did not preserve a live datum"
    it
        "refuses another registry before preparing or sending the holding transaction"
        $ withReleaseRig
        $ \rig -> do
            (_, ref) <- reachedHolding rig
            (_, other) <- createdRegistry rig
            already <- length <$> readIORef (rigSubmitted rig)
            result <-
                run'
                    rig
                    "wrong registry"
                    (["terminate"] <> holdingFlags other ref)
            outcomeOf (runReceipt result) `shouldBe` Just "client-refusal"
            length <$> readIORef (rigSubmitted rig) `shouldReturn` already
    it
        "books termination with its deposit donation, then a second wallet folds with the controller key and state directory absent"
        $ withReleaseRig
        $ \rig -> do
            (token, ref) <- reachedHolding rig
            [(_, before)] <- outputsFor rig (AtTxIn ref)
            deposit <- case inlineDatumOf before of
                Just (PLC.Constr 2 [PLC.Constr 0 [_, _, _, _, PLC.I amount], _]) -> pure amount
                _ -> fail "missing deposit"
            result <-
                run'
                    rig
                    "terminate"
                    (["terminate"] <> holdingFlags token ref)
            runExit result `shouldBe` ExitSuccess
            pending <- pendingOf result
            transactions <- readIORef (rigSubmitted rig)
            (last transactions ^. bodyTxL . treasuryDonationTxBodyL)
                `shouldBe` Coin deposit
            [(_, request)] <- outputsFor rig (AtTxIn pending)
            inlineDatumOf request `shouldBe` Nothing
            (keyPath, bob) <- secondWallet rig
            registry <- registryOf token
            let controllerDir =
                    managedDir
                        (rigDir rig </> "registry")
                        (fromIntegral magic)
                        registry
                        (walletPartition (rigWallet rig))
            removeFile (rigKey rig)
            removePathForcibly (rigDir rig </> "registry")
            doesFileExist (rigKey rig) `shouldReturn` False
            doesDirectoryExist (rigDir rig </> "registry") `shouldReturn` False
            doesDirectoryExist controllerDir `shouldReturn` False
            beforeFolder <-
                sum . map (\(_, out) -> let Coin amount = out ^. coinTxOutL in amount)
                    <$> liveAt rig (walletAddr bob)
            folded <-
                runWithKey
                    keyPath
                    rig
                    "termination fold"
                    (["fold"] <> pendingFlags token pending)
            runExit folded `shouldBe` ExitSuccess
            isLive rig pending `shouldReturn` False
            sent <- last <$> readIORef (rigSubmitted rig)
            let MultiAsset burned = sent ^. bodyTxL . mintTxBodyL
                active = activeTokenName (identityOf registry) "alpha"
            scripts <- scriptsOf rig
            let approval = approvalName (terminationPreimage "alpha" (identityOf registry))
            (Map.lookup (fst registry) burned >>= Map.lookup active)
                `shouldBe` Just (-1)
            ( Map.lookup (requestPolicy (scRequest scripts)) burned
                    >>= Map.lookup approval
                )
                `shouldBe` Just (-1)
            afterFolder <-
                sum . map (\(_, out) -> let Coin amount = out ^. coinTxOutL in amount)
                    <$> liveAt rig (walletAddr bob)
            let Coin reward = request ^. coinTxOutL
                Coin fee = sent ^. bodyTxL . feeTxBodyL
            afterFolder - beforeFolder `shouldBe` reward - fee
            doesFileExist (rigKey rig) `shouldReturn` False
            doesDirectoryExist controllerDir `shouldReturn` False

-- ---------------------------------------------------------
-- A state token of another registry
-- ---------------------------------------------------------

{- | Two registries under the same contracts: a command is given the state
token of one, and the booking or the holding it names belongs to the other.
-}
otherRegistryRows :: Spec
otherRegistryRows =
    describe "a command given the state token of another registry" $ do
        it
            "refuses to reclaim another registry's booking, with nothing built or handed over"
            $ withReleaseRig
            $ \rig -> do
                booked <- bookedElsewhere rig rdProcessDeadline
                (r, did) <- reclaiming rig booked (givenToken booked)
                (did, successSays booked r) `shouldBe` (nothingDone, Nothing)
        it
            "refuses to clean up another registry's booking, with nothing built or handed over"
            $ withReleaseRig
            $ \rig -> do
                booked <- bookedElsewhere rig rdReclaimEnd
                (r, did) <- cleaning rig booked (givenToken booked)
                (did, successSays booked r) `shouldBe` (nothingDone, Nothing)
        it "reclaims that booking under its own registry, and names it" $
            withReleaseRig $ \rig -> do
                booked <- bookedElsewhere rig rdProcessDeadline
                (r, did) <- reclaiming rig booked (ownToken booked)
                (did, successSays booked r) `shouldBe` (done, Just namesItsOwn)
        it "cleans up that booking under its own registry, and names it" $
            withReleaseRig $ \rig -> do
                booked <- bookedElsewhere rig rdReclaimEnd
                (r, did) <- cleaning rig booked (ownToken booked)
                (did, successSays booked r) `shouldBe` (done, Just namesItsOwn)
        forM_
            [ ("reclaims", rdProcessDeadline, reclaiming, pure . rigWallet)
            , ("cleans up", rdReclaimEnd, cleaning, fmap snd . secondWallet)
            ]
            $ \(verb, opens, act, signer) ->
                it
                    ( "says which state token to give, and given it, "
                        <> verb
                        <> " that booking"
                    )
                    $ withReleaseRig
                    $ \rig -> do
                        booked <- bookedElsewhere rig opens
                        (refused, _) <- act rig booked (givenToken booked)
                        named <- tokenNamed refused
                        wallet <- signer rig
                        let journalOf token = do
                                registry <- registryOf token
                                readJournal (registryJournal rig registry wallet)
                        journalOf (givenToken booked) `shouldReturn` []
                        (r, did) <- act rig booked named
                        (did, successSays booked r)
                            `shouldBe` (done, Just namesItsOwn)
                        journalOf named >>= (`shouldNotBe` [])
        it "keeps the words for an output that is not there or is no booking" $
            withReleaseRig $ \rig -> do
                booked <- bookedElsewhere rig rdProcessDeadline
                (_, wallet) <- secondWallet rig
                let TxIn made _ = bookedRef booked
                    missing = TxIn made (TxIx 99)
                    plain = bobFunding wallet
                    said ref = do
                        before <- length <$> readIORef (rigSubmitted rig)
                        r <-
                            run' rig "reclaim" $
                                ["reclaim"] <> pendingFlags (givenToken booked) ref
                        after <- length <$> readIORef (rigSubmitted rig)
                        pure
                            ( outcomeOf (runReceipt r)
                            , textAt "reason" (runReceipt r)
                            , after - before
                            )
                    refused reason = (Just "client-refusal", Just reason, 0)
                said missing
                    `shouldReturn` refused
                        ( "the pending registration "
                            <> renderOutRef missing
                            <> " is not on the chain"
                        )
                said plain
                    `shouldReturn` refused
                        ( "the output "
                            <> renderOutRef plain
                            <> " is not a pending registration of this request \
                               \validator"
                        )
        forM_
            [
                ( "reclaim"
                , rdProcessDeadline
                , reclaimingThrough
                , ", while its reclaim window is open"
                )
            , ("cleanup", rdReclaimEnd, cleaningThrough, "")
            ]
            $ \(verb, opens, act, window) -> do
                let unread booked =
                        "the booking "
                            <> renderOutRef (bookedRef booked)
                            <> " could not be read from the chain service ("
                            <> busy
                            <> "): this run sent nothing for the booking; run the same command again"
                            <> window
                forM_
                    [ ("another registry's", givenToken)
                    , ("its own registry's", ownToken)
                    ]
                    $ \(whose, token) ->
                        it
                            ( "ends the "
                                <> verb
                                <> " when the reading of the booking is refused once, given "
                                <> whose
                                <> " token"
                            )
                            $ withReleaseRig
                            $ \rig -> do
                                booked <- bookedElsewhere rig opens
                                once <- refusedOnce 0 (bookedRef booked)
                                (r, did) <- act once rig booked (token booked)
                                ( did
                                    , textAt "reason" (runReceipt r)
                                    , successSays booked r
                                    )
                                    `shouldBe` (failedReading, Just (unread booked), Nothing)
                it
                    ( "says only what the provider said when a later reading of the "
                        <> verb
                        <> "'s booking is refused"
                    )
                    $ withReleaseRig
                    $ \rig -> do
                        booked <- bookedElsewhere rig opens
                        later <- refusedOnce 1 (bookedRef booked)
                        (r, did) <- act later rig booked (ownToken booked)
                        (did, textAt "reason" (runReceipt r))
                            `shouldBe` (
                                           ( Just "client-refusal"
                                           , 0
                                           , True
                                           , 0
                                           , True
                                           )
                                       , Just busy
                                       )
        it
            "says the registry is wrong before the reference scripts are planned"
            $ withReleaseRig
            $ \rig -> do
                booked <- bookedElsewhere rig rdProcessDeadline
                let wrong = do
                        (r, did) <- reclaiming rig booked (givenToken booked)
                        did `shouldBe` nothingDone
                        tokenNamed r `shouldReturn` ownToken booked
                let held = liveAt rig (walletAddr (rigWallet rig))
                    copies = filter (carriesScript . snd) <$> held
                copies >>= (`shouldNotBe` [])
                removing rig carriesScript
                copies `shouldReturn` []
                wrong
                removing rig ((== walletAddr (rigWallet rig)) . (^. addrTxOutL))
                held `shouldReturn` []
                wrong
                (poor, _) <- reclaiming rig booked (ownToken booked)
                textAt "reason" (runReceipt poor)
                    `shouldSatisfy` maybe False (T.isPrefixOf noFunding)
        forM_ ["update", "terminate"] $ \verb ->
            it
                ( "refuses to "
                    <> verb
                    <> " another registry's holding, saying so, with nothing built or handed over"
                )
                $ withReleaseRig
                $ \rig -> do
                    (_, ref) <- reachedHolding rig
                    (_, given) <- createdRegistry rig
                    writeFile (rigDir rig </> "payload.json") "{\"updated\":42}"
                    (r, did) <-
                        didOn rig ref id $ \env ->
                            runVia rig env "registry" verb $
                                [verb]
                                    <> holdingFlags given ref
                                    <> [ flag
                                       | verb == "update"
                                       , flag <- ["--payload", rigDir rig </> "payload.json"]
                                       ]
                    (did, textAt "reason" (runReceipt r))
                        `shouldBe` (nothingDone, Just "the holding belongs to another registry")

-- | The state token a refusal says to give.
tokenNamed :: Run -> IO String
tokenNamed r =
    case T.words <$> textAt "reason" (runReceipt r) of
        Just said
            | token : _ <- drop 1 (dropWhile (/= "--state-token") said) ->
                pure (T.unpack token)
        said -> fail ("the refusal names no state token: " <> show said)

{- | What a command did: its answer, the transactions it built, whether it
began to assemble any (every assembly reads the protocol parameters, also one
whose step is refused afterwards), how many it handed over, and whether the
output it named is still live.
-}
type Did = (Maybe T.Text, Int, Bool, Int, Bool)

nothingDone, done, failedReading :: Did
nothingDone = (Just "client-refusal", 0, False, 0, True)
done = (Just "success", 1, True, 1, False)
failedReading = (Just "client-refusal", 0, False, 0, True)

-- | What a session is made to answer instead, for one command.
type Change = Session NoWitness IO -> Session NoWitness IO

-- | The rig's environment, with every session of a write changed.
changing :: Rig -> Change -> Env
changing rig change = (envOf rig){envWrites = \_ k -> k changed}
  where
    caps = capabilities rig
    (network, provider) = capReads caps
    acquiring acquisition use =
        Cage.acquire provider acquisition (use . change)
    changed =
        caps{capReads = (network, provider{Cage.acquire = acquiring})}

didOn
    :: Rig -> TxIn -> Change -> (Env -> IO Run) -> IO (Run, Did)
didOn rig ref change act = do
    assembled <- newIORef False
    let noting session =
            session
                { Cage.protocolParameters = do
                    writeIORef assembled True
                    Cage.protocolParameters session
                }
    before <- length <$> readIORef (rigSubmitted rig)
    r <- act (changing rig (noting . change))
    after <- length <$> readIORef (rigSubmitted rig)
    began <- readIORef assembled
    live <- isLive rig ref
    let built = length [() | Trace _ (How (Tx (TxBuilt _ _ Done))) <- runEvents r]
    pure
        (r, (outcomeOf (runReceipt r), built, began, after - before, live))

{- | A provider that answers this many reads naming this output as the chain
does, refuses the next one in passing, and answers every read after it. A read
names an output by asking for it alone or among others, as the evaluation of
the scripts does.
-}
refusedOnce :: Int -> TxIn -> IO Change
refusedOnce answered ref = do
    asked <- newIORef (0 :: Int)
    pure $ \session ->
        session
            { Cage.outputs = \query ->
                if not (names query)
                    then Cage.outputs session query
                    else do
                        before <- readIORef asked
                        writeIORef asked (before + 1)
                        if before /= answered
                            then Cage.outputs session query
                            else
                                pure . Left . Cage.ProviderUnavailable $
                                    Cage.WithheldText "the provider is busy"
            }
  where
    names = \case
        AtTxIn out -> out == ref
        AnyOf queries -> any names queries
        _ -> False

-- | Take every output this picks off the chain.
removing :: Rig -> (TxOut ConwayEra -> Bool) -> IO ()
removing rig picked =
    advanceChain (rigChain rig) $ \facts ->
        facts{csUTxO = Map.filter (not . picked) (csUTxO facts)}

carriesScript :: TxOut ConwayEra -> Bool
carriesScript out = case out ^. referenceScriptTxOutL of
    SNothing -> False
    SJust _ -> True

-- | How the refusal of a wallet with nothing to pay from begins.
noFunding :: T.Text
noFunding = "the wallet holds no ada-only output"

-- | The reason of a step that ends because a read was refused.
busy :: T.Text
busy = "ProviderUnavailable <not published>"

{- | A booking of one registry, with a second registry beside it that the
booking has nothing to do with.
-}
data Elsewhere = Elsewhere
    { givenToken :: String
    , givenAddress :: Maybe T.Text
    , ownToken :: String
    , ownAddress :: Maybe T.Text
    , bookedRefund :: Maybe T.Text
    , bookedRef :: TxIn
    }

-- | Book in the second of two registries and go to the slot given.
bookedElsewhere
    :: Rig -> (RegistrationData -> Integer) -> IO Elsewhere
bookedElsewhere rig opens = do
    (other, given) <- createdRegistry rig
    (mine, own) <- createdRegistry rig
    given `shouldNotBe` own
    booked <- run' rig "book" (bookLine rig own "alpha")
    outcomeOf (runReceipt booked) `shouldBe` Just "success"
    ref <- pendingOf booked
    (_, registration) <- registrationAt rig ref
    registry <- registryOf own
    rdRegistry registration `shouldBe` identityOf registry
    reachMillisecond rig (opens registration)
    pure
        Elsewhere
            { givenToken = given
            , givenAddress = textAt "registry" (runReceipt other)
            , ownToken = own
            , ownAddress = textAt "registry" (runReceipt mine)
            , bookedRefund = textAt "refundAddress" (runReceipt booked)
            , bookedRef = ref
            }

reclaiming, cleaning :: Rig -> Elsewhere -> String -> IO (Run, Did)
reclaiming = reclaimingThrough id
cleaning = cleaningThrough id

reclaimingThrough
    , cleaningThrough
        :: Change -> Rig -> Elsewhere -> String -> IO (Run, Did)
reclaimingThrough change rig booked token =
    didOn rig (bookedRef booked) change $ \env ->
        runVia
            rig
            env
            "registry"
            "reclaim"
            (["reclaim"] <> pendingFlags token (bookedRef booked))
cleaningThrough change rig booked token = do
    (keyPath, _) <- secondWallet rig
    didOn rig (bookedRef booked) change $ \env ->
        runKeyed
            rig
            env
            keyPath
            "cleanup"
            (["cleanup"] <> pendingFlags token (bookedRef booked))

{- | What a successful receipt says: the registry its state token is of, the
registry its address is of, and whether it paid the booking's refund address.
-}
successSays :: Elsewhere -> Run -> Maybe (String, String, Bool)
successSays booked r
    | outcomeOf receipt /= Just "success" = Nothing
    | otherwise =
        Just
            ( whose
                (textAt "stateToken" receipt)
                (Just (T.pack (givenToken booked)))
                (Just (T.pack (ownToken booked)))
            , whose
                (textAt "registry" receipt)
                (givenAddress booked)
                (ownAddress booked)
            , paid == bookedRefund booked
            )
  where
    receipt = runReceipt r
    paid = case receipt of
        Aeson.Object o
            | Just returned <- KeyMap.lookup "returned" o ->
                textAt "recipient" returned
        _ -> Nothing
    whose said given own
        | said == own = "the booking's registry"
        | said == given = "the other registry"
        | otherwise = "neither: " <> show said

namesItsOwn :: (String, String, Bool)
namesItsOwn = ("the booking's registry", "the booking's registry", True)

-- ---------------------------------------------------------
-- Interrupted commands
-- ---------------------------------------------------------

{- | One command of the two groups, with the state it needs: the key to sign
with, the line to run, the directory of its journal, and the number of the
submission to interrupt, counted from the start of its run (the first creation
of a registry sends three transactions, the others one).
-}
data Scenario = Scenario
    { scenarioName :: String
    , scenarioSubmission :: Int
    , scenarioSetup :: Rig -> IO (FilePath, [String], FilePath)
    }

registryJournal :: Rig -> (PolicyID, AssetName) -> Wallet -> FilePath
registryJournal rig registry wallet =
    managedDir
        (rigDir rig </> "registry")
        (fromIntegral magic)
        registry
        (walletPartition wallet)

scenarios :: [Scenario]
scenarios =
    [ Scenario "create" 3 creationSetup
    , Scenario "second script publication" 2 creationSetup
    , Scenario "insert" 1 $ \rig -> do
        (_, token) <- createdRegistry rig
        registry <- registryOf token
        pure
            ( rigKey rig
            , bookLine rig token "alpha"
            , registryJournal rig registry (rigWallet rig)
            )
    , Scenario "fold" 1 $ \rig -> do
        (_, token) <- createdRegistry rig
        booked <- run' rig "book" (bookLine rig token "alpha")
        ref <- pendingOf booked
        (keyPath, bob) <- secondWallet rig
        registry <- registryOf token
        pure
            ( keyPath
            , ["fold"] <> pendingFlags token ref
            , registryJournal rig registry bob
            )
    , Scenario "update" 1 $ \rig -> do
        (token, ref) <- reachedHolding rig
        registry <- registryOf token
        pure
            ( rigKey rig
            , ["update"]
                <> holdingFlags token ref
                <> ["--payload", rigDir rig </> "payload.json"]
            , registryJournal rig registry (rigWallet rig)
            )
    , Scenario "terminate" 1 $ \rig -> do
        (token, ref) <- reachedHolding rig
        registry <- registryOf token
        pure
            ( rigKey rig
            , ["terminate"] <> holdingFlags token ref
            , registryJournal rig registry (rigWallet rig)
            )
    , Scenario "termination fold" 1 $ \rig -> do
        (token, ref) <- reachedHolding rig
        booked <-
            run'
                rig
                "termination book"
                (["terminate"] <> holdingFlags token ref)
        pending <- pendingOf booked
        (keyPath, bob) <- secondWallet rig
        registry <- registryOf token
        pure
            ( keyPath
            , ["fold"] <> pendingFlags token pending
            , registryJournal rig registry bob
            )
    , Scenario "reclaim" 1 $ \rig -> do
        (_, token) <- createdRegistry rig
        booked <- run' rig "book" (bookLine rig token "alpha")
        ref <- pendingOf booked
        (_, registration) <- registrationAt rig ref
        reachMillisecond rig (rdProcessDeadline registration)
        registry <- registryOf token
        pure
            ( rigKey rig
            , ["reclaim"] <> pendingFlags token ref
            , registryJournal rig registry (rigWallet rig)
            )
    , Scenario "cleanup" 1 $ \rig -> do
        (_, token) <- createdRegistry rig
        booked <- run' rig "book" (bookLine rig token "alpha")
        ref <- pendingOf booked
        (_, registration) <- registrationAt rig ref
        (keyPath, bob) <- secondWallet rig
        reachMillisecond rig (rdReclaimEnd registration)
        registry <- registryOf token
        pure
            ( keyPath
            , ["cleanup"] <> pendingFlags token ref
            , registryJournal rig registry bob
            )
    ]

creationSetup :: Rig -> IO (FilePath, [String], FilePath)
creationSetup rig = do
    scripts <- scriptsOf rig
    pure
        ( rigKey rig
        , ["create"] <> parameterFlags
        , registryJournal
            rig
            (statePolicy (scState scripts), AssetName mempty)
            (rigWallet rig)
        )

publicationRecoveryRows :: Spec
publicationRecoveryRows = describe "a half-published application"
    $ it
        "resumes after the state script is observed, publishing only the missing request script before creating the registry"
    $ withReleaseRig
    $ \rig -> do
        (keyPath, line, journalDir) <- creationSetup rig
        reached <- newEmptyMVar
        let base = envOf rig
            env =
                base
                    { envTracer = Tracer $ \event -> do
                        traceWith (envTracer base) event
                        case traceEvent event of
                            How (Tx (TxObserved _ tx _)) -> do
                                putMVar reached tx
                                threadDelay maxBound
                            _ -> pure ()
                    }
        running <-
            async (runKeyed rig env keyPath "between publications" line)
        outcome <- race (takeMVar reached) (waitCatch running)
        first <- case outcome of
            Right ended ->
                fail
                    ( "creation stopped before its second publication: "
                        <> either show (const "with a receipt") ended
                    )
            Left tx -> pure tx
        cancel running
        _ <- waitCatch running
        entries <- readJournal journalDir
        let observed = [journalTxId e | e <- entries, journalEvent e == "observed"]
        observed `shouldBe` [first]
        (nextEnv, sent) <- recordingEnv rig
        r <- runKeyed rig nextEnv keyPath "after stop" line
        outcomeOf (runReceipt r) `shouldBe` Just "success"
        [step | (step, _, _, _) <- submissionsOf (runReceipt r)]
            `shouldBe` ["publish-application-script", "create"]
        resent <- map txIdHex <$> sent
        resent
            `shouldBe` map (\(_, tx, _, _) -> tx) (submissionsOf (runReceipt r))
        resent `shouldNotContain` [first]
        later <- readJournal journalDir
        [ journalTxId e
          | e <- later
          , journalEvent e == "prepared"
          , journalTxId e == first
          ]
            `shouldBe` [first]

-- ---------------------------------------------------------
-- Going on with a saved run
-- ---------------------------------------------------------

continueRows :: Spec
continueRows = describe "going on with a saved run" $ do
    let line = lineOf "continue"
    it "reads continue with the whole hash and the vault of the run" $
        reading line `shouldBe` Right "OpenContinue"
    it "asks for the hash, and takes no key file in place of the vault" $ do
        fmap
            fst
            (aboutRefusal (reading (take 1 line <> drop 2 line)))
            `shouldBe` Just "MissingFlag"
        aboutRefusal (reading (line <> keyFile))
            `shouldBe` Just ("BadValue", "--signing-key")
    it "offers only the vault when none is named" $ do
        let without = \case
                "--signing-key-vault" : _ : rest -> rest
                given : rest -> given : without rest
                [] -> []
        case reading (without line) of
            Left why -> do
                let said = show why
                said `shouldSatisfy` isInfixOf "--signing-key-vault"
                forM_ ["--signing-key ", "--bundle", "--wallet-address"] $
                    \other -> said `shouldSatisfy` (not . isInfixOf other)
            other -> expectationFailure (show other)
    it
        "finishes a creation that stopped with its run saved and nothing sent"
        $ withReleaseRig
        $ \rig ->
            -- the provider answers nothing, so the run stops after its
            -- bundle is saved and before anything is handed over
            withFakeService (\_ _ -> respond 503 [] "") $ \url _ -> do
                let vaulted =
                        runVaulted rig (T.unpack url) "registry"
                stopped <- vaulted "stopped" (["create"] <> parameterFlags)
                (runExit stopped, textAt "reason" (runReceipt stopped))
                    `shouldSatisfy` ((== ExitFailure 12) . fst)
                readIORef (rigSubmitted rig) `shouldReturn` []
                bundles <- savedBundles (rigDir rig </> "registry")
                saved <- case bundles of
                    [one] -> pure one
                    other -> fail ("saved bundles: " <> show other)
                continued <- vaulted "continue" ["continue", saved]
                let receipt = runReceipt continued
                (runExit continued, textAt "reason" receipt)
                    `shouldBe` (ExitSuccess, Nothing)
                textAt "command" receipt `shouldBe` Just "continue"
                outcomeOf receipt `shouldBe` Just "success"
                sent <- readIORef (rigSubmitted rig)
                length sent `shouldBe` 3

{- | The environment whose node answers the submission the scenario names
otherwise, counting from the first one of this environment: it applies the
transaction before it stops answering, or never sees it. A submission number
of zero changes nothing.
-}
answeringAfter :: Rig -> Int -> Bool -> IO (Env, IO [ConwayTx])
answeringAfter rig nth applies = do
    sent <- newIORef []
    count <- newIORef (0 :: Int)
    let caps = capabilities rig
        watching =
            caps
                { capSubmit = \signed -> do
                    modifyIORef' sent (<> [signedTx signed])
                    modifyIORef' count (+ 1)
                    here <- readIORef count
                    if here == nth
                        then do
                            when applies (void (capSubmit caps signed))
                            pure (Cage.SubmitFailed "the node did not answer")
                        else capSubmit caps signed
                }
    pure ((envOf rig){envWrites = \_ k -> k watching}, readIORef sent)

recordingEnv :: Rig -> IO (Env, IO [ConwayTx])
recordingEnv rig = answeringAfter rig 0 False

runKeyed :: Rig -> Env -> FilePath -> String -> [String] -> IO Run
runKeyed rig env keyPath label line =
    runVia rig env "registry" label (line <> ["--signing-key", keyPath])

interruptionRows :: Spec
interruptionRows = describe "an interrupted command" $
    forM_ scenarios $ \scenario -> describe (scenarioName scenario) $ do
        it
            "keeps the transaction when the node's answer is lost after it took it, and the next command observes it once"
            $ withReleaseRig
            $ \rig -> do
                (keyPath, line, journalDir) <- scenarioSetup scenario rig
                (env, sent) <- answeringAfter rig (scenarioSubmission scenario) True
                r <- runKeyed rig env keyPath "lost answer" line
                outcomeOf (runReceipt r) `shouldBe` Just "partial"
                runExit r `shouldBe` ExitFailure 15
                lost <- (!! (scenarioSubmission scenario - 1)) . map txIdHex <$> sent
                entries <- readJournal journalDir
                [ journalTxId e
                  | e <- entries
                  , journalEvent e == "prepared"
                  , journalTxId e == lost
                  ]
                    `shouldBe` [lost]
                (env2, sent2) <- recordingEnv rig
                next <- runKeyed rig env2 keyPath "next" line
                when (scenarioName scenario == "second script publication") $ do
                    outcomeOf (runReceipt next) `shouldBe` Just "success"
                    [step | (step, _, _, _) <- submissionsOf (runReceipt next)]
                        `shouldBe` ["create"]
                    length
                        [ e
                        | e <- entries
                        , journalStep e == "publish-state-script"
                        , journalEvent e == "observed"
                        ]
                        `shouldBe` 1
                later <- readJournal journalDir
                length
                    [e | e <- later, journalTxId e == lost, journalEvent e == "observed"]
                    `shouldBe` 1
                length
                    [e | e <- later, journalTxId e == lost, journalEvent e == "prepared"]
                    `shouldBe` 1
                resent <- map txIdHex <$> sent2
                resent `shouldNotContain` [lost]
        it
            "keeps the transaction when the node never saw it, and the next command is refused naming it and sends nothing"
            $ withReleaseRig
            $ \rig -> do
                (keyPath, line, journalDir) <- scenarioSetup scenario rig
                (env, sent) <- answeringAfter rig (scenarioSubmission scenario) False
                r <- runKeyed rig env keyPath "never saw" line
                outcomeOf (runReceipt r) `shouldBe` Just "partial"
                lost <- (!! (scenarioSubmission scenario - 1)) . map txIdHex <$> sent
                (env2, sent2) <- recordingEnv rig
                r2 <- runKeyed rig env2 keyPath "refused" line
                outcomeOf (runReceipt r2) `shouldBe` Just "partial"
                runExit r2 `shouldBe` ExitFailure 15
                T.unpack (fromMaybe "" (textAt "reason" (runReceipt r2)))
                    `shouldSatisfy` (T.unpack lost `isInfixOf`)
                sent2 `shouldReturn` []
                entries <- readJournal journalDir
                [ journalTxId e
                  | e <- entries
                  , journalEvent e == "prepared"
                  , journalTxId e == lost
                  ]
                    `shouldBe` [lost]
        it
            "keeps the transaction when the command is cancelled while it sends, and nothing is sent again"
            $ withReleaseRig
            $ \rig -> do
                (keyPath, line, journalDir) <- scenarioSetup scenario rig
                reached <- newEmptyMVar
                count <- newIORef (0 :: Int)
                let caps = capabilities rig
                    stalling =
                        caps
                            { capSubmit = \signed -> do
                                modifyIORef' count (+ 1)
                                here <- readIORef count
                                if here == scenarioSubmission scenario
                                    then do
                                        putMVar reached (signedTx signed)
                                        threadDelay maxBound
                                        capSubmit caps signed
                                    else capSubmit caps signed
                            }
                    env = (envOf rig){envWrites = \_ k -> k stalling}
                running <- async (runKeyed rig env keyPath "cancelled" line)
                outcome <- race (takeMVar reached) (waitCatch running)
                held <- case outcome of
                    Left signed -> pure signed
                    Right ended ->
                        fail
                            ( "the command ended before it sent: "
                                <> either show (const "with a receipt") ended
                            )
                cancel running
                _ <- waitCatch running
                entries <- readJournal journalDir
                [ journalTxId e
                  | e <- entries
                  , journalEvent e == "prepared"
                  , journalTxId e == txIdHex held
                  ]
                    `shouldBe` [txIdHex held]
                (env2, sent2) <- recordingEnv rig
                r2 <- runKeyed rig env2 keyPath "after cancel" line
                outcomeOf (runReceipt r2) `shouldBe` Just "partial"
                T.unpack (fromMaybe "" (textAt "reason" (runReceipt r2)))
                    `shouldSatisfy` (T.unpack (txIdHex held) `isInfixOf`)
                sent2 `shouldReturn` []

{- | The commands whose lost transaction is judged below, each with whether its
window is the hour a transaction with no window of its own is given: the
others keep the window their protocol states.
-}
exclusionScenarios :: [(Scenario, Bool)]
exclusionScenarios =
    [ (Scenario "first script publication" 1 creationSetup, True)
    , (named "second script publication", True)
    , (named "create", True)
    , (named "update", True)
    , (named "terminate", True)
    , (named "insert", False)
    , (named "termination fold", False)
    ]
  where
    named name =
        fromMaybe
            (error ("no scenario " <> name))
            (find ((== name) . scenarioName) scenarios)

exclusionRows :: Spec
exclusionRows = describe "a transaction the node never saw" $
    forM_ exclusionScenarios $ \(scenario, hourly) ->
        describe (scenarioName scenario) $ do
            when hourly
                $ it
                    "ends an hour past the tip, by the session's own conversion"
                $ withReleaseRig
                $ \rig -> do
                    (keyPath, line, _) <- scenarioSetup scenario rig
                    (env, sent) <-
                        answeringAfter rig (scenarioSubmission scenario) False
                    _ <- runKeyed rig env keyPath "never saw" line
                    lost <- (!! (scenarioSubmission scenario - 1)) <$> sent
                    -- The lost body was never applied: the tip is where it was built.
                    (_, later) <- viewing rig hourPastTip
                    snd (validityOf lost) `shouldBe` Just later
            it
                "is declared excluded once the tip reaches its upper bound, and the next command goes on"
                $ withReleaseRig
                $ \rig -> do
                    (keyPath, line, journalDir) <- scenarioSetup scenario rig
                    (env, sent) <-
                        answeringAfter rig (scenarioSubmission scenario) False
                    interrupted <- runKeyed rig env keyPath "never saw" line
                    outcomeOf (runReceipt interrupted) `shouldBe` Just "partial"
                    lost <- (!! (scenarioSubmission scenario - 1)) <$> sent
                    (_, later) <- viewing rig hourPastTip
                    let lostId = txIdHex lost
                        excludedLines =
                            length
                                . filter
                                    ( \e ->
                                        journalTxId e == lostId
                                            && journalEvent e == "excluded"
                                    )
                                <$> readJournal journalDir
                        beyond = SlotNo (unSlotNo later + 100_000)
                    -- A body with no bound is never beyond it: jump far.
                    forM_ (snd (validityOf lost)) $ \upper -> do
                        jumpChainTo (rigChain rig) (SlotNo (unSlotNo upper - 1))
                        (envBefore, sentBefore) <- recordingEnv rig
                        stopped <- runKeyed rig envBefore keyPath "before the bound" line
                        outcomeOf (runReceipt stopped) `shouldBe` Just "partial"
                        sentBefore `shouldReturn` []
                        excludedLines `shouldReturn` 0
                    jumpChainTo
                        (rigChain rig)
                        (fromMaybe beyond (snd (validityOf lost)))
                    (envAfter, _) <- recordingEnv rig
                    next <- runKeyed rig envAfter keyPath "at the bound" line
                    outcomeOf (runReceipt next) `shouldBe` Just "success"
                    excludedLines `shouldReturn` 1

{- | A bundle signed elsewhere whose transaction can no longer land stops the
wallet's writes only until the tip passes the deadline its body carries.
-}
deadBundleRows :: Spec
deadBundleRows = describe "a staged update that can no longer land"
    $ it
        "is declared dead once the tip passes its deadline, and the wallet's next update goes on"
    $ withReleaseRig
    $ \rig -> do
        (token, ref) <- reachedHolding rig
        registry <- registryOf token
        (_, later) <- viewing rig hourPastTip
        let journalDir = registryJournal rig registry (rigWallet rig)
            bundlePath = rigDir rig </> "update.bundle"
            update held payload =
                ["update"]
                    <> holdingFlags token held
                    <> ["--payload", rigDir rig </> payload]
            address = bech32Address (walletAddr (rigWallet rig))
            deadLines stagedId =
                filter
                    ( \e ->
                        journalTxId e == stagedId && journalEvent e == "dead"
                    )
                    <$> readJournal journalDir
        staged <-
            runAt
                rig
                "registry"
                "staged update"
                ( update ref "payload-2.json"
                    <> ["--wallet-address", address, "--bundle", bundlePath]
                )
        runExit staged `shouldBe` ExitFailure 19
        outcomeOf (runReceipt staged) `shouldBe` Just "waiting-for-signatures"
        stagedId <-
            readJournal journalDir >>= \entries ->
                case [ journalTxId e
                     | e <- entries
                     , journalEvent e == "waiting-for-signatures"
                     ] of
                    [one] -> pure one
                    other -> fail ("expected one staged member, found " <> show other)
        decoded <- Aeson.eitherDecodeFileStrict' bundlePath
        deadlines <- case decoded of
            Right (Aeson.Object bundle)
                | Just (Aeson.Array members) <- KeyMap.lookup "transactions" bundle ->
                    pure
                        [ KeyMap.lookup "deadline" member
                        | Aeson.Object member <- toList members
                        ]
            other -> fail ("the bundle is not readable: " <> show other)
        -- another write of the key spends the staged update's input
        elsewhere <-
            runAt rig "elsewhere" "update elsewhere" (update ref "payload.json")
        outcomeOf (runReceipt elsewhere) `shouldBe` Just "success"
        moved <-
            maybe
                (fail "no holding in receipt")
                (either fail pure . parseOutRef)
                (textAt "holding" (runReceipt elsewhere))
        let next = update moved "payload-2.json"
        jumpChainTo (rigChain rig) (SlotNo (unSlotNo later - 1))
        waiting <- runAt rig "registry" "before the deadline" next
        runExit waiting `shouldBe` ExitFailure 19
        deadLines stagedId `shouldReturn` []
        jumpChainTo (rigChain rig) later
        released <- runAt rig "registry" "at the deadline" next
        outcomeOf (runReceipt released) `shouldBe` Just "success"
        map journalDetail <$> deadLines stagedId
            `shouldReturn` [Just "expired, rebuild"]
        deadlines
            `shouldBe` [Just (Aeson.Number (fromIntegral (unSlotNo later)))]
        -- the refusal before the deadline named the bundle and that deadline
        let pending = case runReceipt waiting of
                Aeson.Object receipt -> KeyMap.lookup "pendingBundle" receipt
                _ -> Nothing
            awaited = case pending of
                Just (Aeson.Object bundle)
                    | Just (Aeson.Array members) <- KeyMap.lookup "awaited" bundle ->
                        [ (KeyMap.lookup "identity" member, KeyMap.lookup "deadline" member)
                        | Aeson.Object member <- toList members
                        ]
                _ -> []
        awaited
            `shouldBe` [
                           ( Just (Aeson.String stagedId)
                           , Just (Aeson.Number (fromIntegral (unSlotNo later)))
                           )
                       ]

-- ---------------------------------------------------------
-- A saved run that can still land
-- ---------------------------------------------------------

-- | One transaction of a saved run, and what its run wrote about its end.
data Member = Member
    { memberStep :: T.Text
    , memberTx :: ConwayTx
    , memberDead :: [T.Text]
    -- ^ the reason of each dead line already in the journal
    }

{- | A payment that spends one output and can be accepted until this slot: a
member of a saved run, independent of every other unless it spends one.
-}
savedPayment :: Wallet -> TxIn -> SlotNo -> ConwayTx
savedPayment wallet input end =
    mkBasicTx $
        mkBasicTxBody
            & inputsTxBodyL .~ Set.singleton input
            & outputsTxBodyL
                .~ StrictSeq.singleton
                    ( mkBasicTxOut
                        (walletAddr wallet)
                        (MaryValue (Coin 2_000_000) mempty)
                    )
            & vldtTxBodyL .~ ValidityInterval SNothing (SJust end)

{- | What a run that saved these transactions leaves behind, written as the
program writes it: its bundle, a body and a waiting line for each, then the
dead lines it went on to write. Gives the bundle's hash.
-}
leaveRun :: Wallet -> FilePath -> T.Text -> [Member] -> IO T.Text
leaveRun wallet dir command members = do
    saved <- case members of
        first : rest -> pure (first :| rest)
        [] -> fail "a run with no transaction"
    let entryOf member =
            BundleTransaction
                { bundleTxIdentity = bodyIdentity (memberTx member)
                , bundleTxEnvelope = transactionEnvelope (memberTx member)
                , bundleTxDeadline = bodyDeadline (memberTx member)
                , bundleTxEffects = []
                }
        bundle =
            Bundle
                { bundleCommand = command
                , bundleNetworkMagic = fromIntegral magic
                , bundleStateToken = Nothing
                , bundleSigners =
                    T.pack (bech32Address (walletAddr wallet)) :| []
                , bundleTransactions = entryOf <$> saved
                , bundleProducers = Nothing
                }
        bytes = encodeBundle bundle
        hash = T.pack . BC.unpack . B16.encode $ bundleBytesHash bytes
    journalWaitingForSignatures
        dir
        (fromIntegral magic)
        bytes
        bundle
        [(memberStep m, txIdHex (memberTx m)) | m <- members]
    entries <- readJournal dir
    forM_ members $ \member ->
        forM_ (memberDead member) $ \why ->
            forM_
                [ line
                | line <- entries
                , journalTxId line == txIdHex (memberTx member)
                , journalDetail line == Just hash
                ]
                $ \line ->
                    appendJournal
                        dir
                        line
                            { journalEvent = "dead"
                            , journalDetail = Just why
                            , journalInputs = Nothing
                            , journalNetwork = Nothing
                            , journalEra = Nothing
                            , journalBody = Nothing
                            , journalBodyHash = Nothing
                            , journalObservedTip =
                                Just ("1000." <> T.replicate 64 "0")
                            }
    pure hash

-- | The landed line a reconciliation writes of one of a run's transactions.
recordLanded :: FilePath -> ConwayTx -> IO ()
recordLanded dir tx = do
    entries <- readJournal dir
    case filter ((== txIdHex tx) . journalTxId) entries of
        waiting : _ ->
            appendJournal
                dir
                waiting
                    { journalEvent = "landed"
                    , journalDetail = Just "3 confirmations"
                    , journalNetwork = Nothing
                    , journalEra = Nothing
                    , journalBody = Nothing
                    , journalBodyHash = Nothing
                    , journalChainPoint =
                        Just ("990." <> T.replicate 64 "0")
                    , journalObservedTip =
                        Just ("1000." <> T.replicate 64 "0")
                    }
        [] -> fail "no line of that transaction"

{- | Point the journal's saved copies at a folder that is not there, as a
relative state directory does for a command run from elsewhere. The copies
stay in their folder beside the journal.
-}
pathsElsewhere :: FilePath -> IO ()
pathsElsewhere dir = do
    entries <- readJournal dir
    BSL.writeFile (journalPath dir) . BSL.unlines $
        map (Aeson.encode . moved) entries
  where
    moved line =
        line
            { journalBody =
                ("elsewhere" </>) . takeFileName <$> journalBody line
            }

-- | Lose every saved bundle beside the journal; the single copies stay.
loseBundles :: FilePath -> IO ()
loseBundles dir = do
    names <- listDirectory (bodiesDir dir)
    mapM_
        (removeFile . (bodiesDir dir </>))
        [name | name <- names, takeExtension name == ".bundle"]

-- | Lose the single saved copy of a transaction; the bundle stays.
loseCopy :: FilePath -> ConwayTx -> IO ()
loseCopy dir tx =
    removeFile
        (bodiesDir dir </> (T.unpack (txIdHex tx) <> ".cbor.hex"))

-- | The words of a dead line, as the releases up to 4.0.0 write them.
nodeRefused, runExpired, runDied :: T.Text
nodeRefused = "the ledger said no"
runExpired = "expired, rebuild"
runDied = "its bundle died"

-- | A write whose saved run is kept in one journal, and its command line.
data Writing = Writing
    { writingCommand :: T.Text
    , writingSteps :: (T.Text, T.Text)
    -- ^ the steps of the two transactions of its saved run
    , writingSetup :: Rig -> IO (FilePath, [String])
    }

createWriting :: Writing
createWriting =
    Writing "create" ("publish-state-script", "create") $ \rig -> do
        scripts <- scriptsOf rig
        let dir =
                managedDir
                    (rigDir rig </> "registry")
                    (fromIntegral magic)
                    ( PolicyID (stateScriptHash (scState scripts))
                    , AssetName mempty
                    )
                    (walletPartition (rigWallet rig))
        pure (dir, ["create"] <> parameterFlags)

insertWriting :: Writing
insertWriting =
    Writing "insert" ("book", "book") $ \rig -> do
        (_, token) <- createdRegistry rig
        registry <- registryOf token
        pure
            ( registryJournal rig registry (rigWallet rig)
            , bookLine rig token "alpha"
            )

updateWriting :: Writing
updateWriting =
    Writing "update" ("update", "update") $ \rig -> do
        (token, ref) <- reachedHolding rig
        registry <- registryOf token
        pure
            ( registryJournal rig registry (rigWallet rig)
            , ["update"]
                <> holdingFlags token ref
                <> ["--payload", rigDir rig </> "payload-2.json"]
            )

-- | The chain a saved run is left on, and the words to reach its members.
data Stopped = Stopped
    { stoppedRig :: Rig
    , stoppedOutputs :: [TxIn]
    -- ^ outputs nothing of the command spends
    , stoppedShort :: SlotNo
    -- ^ a window's end the row passes
    , stoppedLong :: SlotNo
    -- ^ a window's end the row stays under
    }

leftOn :: Rig -> IO Stopped
leftOn rig = do
    (_, bob) <- secondWallet rig
    outputs <-
        fundOutputs
            (rigChain rig)
            93
            (replicate 3 (bobOutput bob))
    now <- tipOf rig
    pure (Stopped rig outputs (now + 100) (now + 900))

tipOf :: Rig -> IO SlotNo
tipOf rig =
    viewing rig $ fmap Cage.observedSlot . SessionIO.tip

-- | The nth spare output.
outputOf :: Stopped -> Int -> TxIn
outputOf left n = stoppedOutputs left !! n

-- | A payment of the rows' wallet from the nth spare output.
spare :: Stopped -> Int -> SlotNo -> ConwayTx
spare left n = savedPayment (rigWallet (stoppedRig left)) (outputOf left n)

-- | An output no transaction ever made, so the chain shows it gone.
neverMade :: IO TxIn
neverMade =
    either (fail . ("fixture: " <>)) pure $
        parseOutRef (T.pack (replicate 64 '7' <> "#0"))

-- | The chain takes a saved transaction, as a ledger does.
takes :: Rig -> ConwayTx -> IO ()
takes rig tx = do
    let spent = Set.toList (tx ^. bodyTxL . inputsTxBodyL)
        made = zip [0 ..] (toList (tx ^. bodyTxL . outputsTxBodyL))
    recordTransaction (rigChain rig) tx
    advanceChain (rigChain rig) $ \facts ->
        facts
            { csUTxO =
                Map.union
                    ( Map.fromList
                        [(TxIn (txIdTx tx) (TxIx ix), out) | (ix, out) <- made]
                    )
                    (foldr Map.delete (csUTxO facts) spent)
            }

-- | The end of a window as a person is told it: its slot, day and second.
endAt :: Rig -> SlotNo -> IO T.Text
endAt rig slot =
    viewing rig $ \session ->
        Services.slotStart session slot >>= \case
            Left why -> fail ("no time for a slot: " <> show why)
            Right ms ->
                pure $
                    "slot "
                        <> T.pack (show (unSlotNo slot))
                        <> ", "
                        <> T.pack
                            ( formatTime
                                defaultTimeLocale
                                "%Y-%m-%d %H:%M:%S UTC"
                                ( posixSecondsToUTCTime
                                    (fromIntegral ((ms + 999) `div` 1000))
                                )
                            )

-- | What a write said and did beside a saved run.
data Next = Next
    { nextRun :: Run
    , nextHeard :: T.Text
    -- ^ what was on the screen before its first transaction was built
    , nextSent :: Bool
    }

-- | The next write, with every read of the chain passed through this.
nextWrite
    :: Rig
    -> [String]
    -> (Session NoWitness IO -> Session NoWitness IO)
    -> IO Next
nextWrite rig line reads' =
    nextBy rig reads' $ \env ->
        runKeyed rig env (rigKey rig) "the next write" line

-- | The same, the command run as this says.
nextBy
    :: Rig
    -> (Session NoWitness IO -> Session NoWitness IO)
    -> (Env -> IO Run)
    -> IO Next
nextBy rig reads' command = do
    said <- newIORef []
    first <- newIORef Nothing
    before <- length <$> readIORef (rigSubmitted rig)
    let caps = capabilities rig
        (network', provider) = capReads caps
        watched =
            caps
                { capReads =
                    ( network'
                    , provider
                        { Cage.acquire = \request action ->
                            Cage.acquire provider request (action . reads')
                        }
                    )
                }
        base = envOf rig
        env =
            base
                { envSigningNotice = \make -> do
                    lines' <- make
                    modifyIORef' said (<> lines')
                , envTracer = Tracer $ \event -> do
                    traceWith (envTracer base) event
                    case traceEvent event of
                        How (Tx TxBuilt{}) -> do
                            heard <- readIORef said
                            modifyIORef' first (Just . fromMaybe heard)
                        _ -> pure ()
                , envReads = \_ k -> k watched
                , envReaderReads = \_ k -> k watched
                , envWrites = \_ k -> k watched
                }
    r <- command env
    heard <- maybe "" T.unlines <$> readIORef first
    after <- length <$> readIORef (rigSubmitted rig)
    pure (Next r heard (after > before))

{- | The chain cannot answer about this one output. The flag says that it was
asked.
-}
unreadable
    :: IORef Bool
    -> TxIn
    -> Session NoWitness IO
    -> Session NoWitness IO
unreadable asked' ref session =
    session
        { Cage.outputs = \case
            AtTxIn asked
                | asked == ref -> do
                    writeIORef asked' True
                    pure (Left (Cage.BackendReadFailure "the provider is down"))
            selector -> Cage.outputs session selector
        }

endingOf :: Next -> (ExitCode, Maybe T.Text, Bool)
endingOf next =
    ( runExit (nextRun next)
    , outcomeOf (runReceipt (nextRun next))
    , nextSent next
    )

stops, goesOn :: (ExitCode, Maybe T.Text, Bool)
stops = (ExitFailure 19, Just "waiting-for-signatures", False)
goesOn = (ExitSuccess, Just "success", True)

{- | The write goes on and says, on the screen before anything is built and in
the receipt, that a transaction of the refused run can still be accepted and
until when. It names a second registry or booking only where one of these is
what sending it would make.
-}
warns :: Maybe T.Text -> T.Text -> T.Text -> Next -> IO ()
warns consequence end hash next = do
    endingOf next `shouldBe` goesOn
    let warning = fromMaybe "" (textAt "warning" (runReceipt (nextRun next)))
    forM_
        [warning, nextHeard next]
        (`saysRefused` (consequence, end, hash))

-- | What a warning of a refused run says.
saysRefused :: T.Text -> (Maybe T.Text, T.Text, T.Text) -> IO ()
saysRefused said (consequence, end, hash) = do
    forM_
        ( [ "was refused"
          , "can still be accepted until " <> end
          , "Do not send it"
          , "throw the file away"
          , hash
          ]
            <> toList consequence
        )
        $ \part -> said `shouldSatisfy` T.isInfixOf part
    when (isNothing consequence) $
        forM_ ["second registry", "second booking"] $ \other ->
            said `shouldSatisfy` (not . T.isInfixOf other)

secondRegistry, secondBooking :: T.Text
secondRegistry = "can make a second registry"
secondBooking = "can make a second booking"

-- | What a second sending of this command's transaction would make.
twice :: Writing -> Maybe T.Text
twice writing = case writingCommand writing of
    "create" -> Just secondRegistry
    "insert" -> Just secondBooking
    _ -> Nothing

-- | The write goes on and says nothing of a refused run.
silent :: Next -> IO ()
silent next = do
    endingOf next `shouldBe` goesOn
    textAt "warning" (runReceipt (nextRun next)) `shouldBe` Nothing
    nextHeard next `shouldSatisfy` (not . T.isInfixOf "refused")

-- | The reasons of a transaction's dead lines.
deadLinesOf :: FilePath -> ConwayTx -> IO [Maybe T.Text]
deadLinesOf dir tx = do
    entries <- readJournal dir
    pure
        [ journalDetail e
        | e <- entries
        , journalTxId e == txIdHex tx
        , journalEvent e == "dead"
        ]

-- | The write stops and names the member that can still land and until when.
heldFor :: Rig -> ConwayTx -> SlotNo -> Next -> IO ()
heldFor rig open end next = do
    endingOf next `shouldBe` stops
    clock <- endAt rig end
    fromMaybe "" (textAt "reason" (runReceipt (nextRun next)))
        `shouldSatisfy` T.isInfixOf clock
    let awaited = case runReceipt (nextRun next) of
            Aeson.Object receipt
                | Just (Aeson.Object bundle) <- KeyMap.lookup "pendingBundle" receipt
                , Just (Aeson.Array members) <- KeyMap.lookup "awaited" bundle ->
                    [ (KeyMap.lookup "identity" m, KeyMap.lookup "deadline" m)
                    | Aeson.Object m <- toList members
                    ]
            _ -> []
    awaited
        `shouldContain` [
                            ( Just (Aeson.String (txIdHex open))
                            , Just (Aeson.Number (fromIntegral (unSlotNo end)))
                            )
                        ]

-- | A transaction of a saved run that the next write finds in the journal.
data Beside = Beside
    { besideRig :: Stopped
    , besideDir :: FilePath
    , besideMembers :: [ConwayTx]
    , besideDeadBefore :: [[Maybe T.Text]]
    -- ^ each member's dead lines before the next write
    , besideNext :: Next
    , besideHash :: T.Text
    -- ^ the saved bundle's hash
    }

-- | Leave a run behind, change the chain, and make the next write.
besideRun
    :: Writing
    -> (Stopped -> IO [Member])
    -> (Stopped -> IO ())
    -> (Beside -> IO ())
    -> IO ()
besideRun writing members chain verdict = withReleaseRig $ \rig -> do
    (dir, line) <- writingSetup writing rig
    left <- leftOn rig
    saved <- members left
    hash <-
        leaveRun
            (rigWallet rig)
            dir
            (writingCommand writing)
            saved
    chain left
    let transactions = map memberTx saved
    before <- mapM (deadLinesOf dir) transactions
    next <- nextWrite rig line id
    verdict (Beside left dir transactions before next hash)

pastShort, pastLong, atOnce :: Stopped -> IO ()
pastShort left = jumpChainTo (rigChain (stoppedRig left)) (stoppedShort left)
pastLong left = jumpChainTo (rigChain (stoppedRig left)) (stoppedLong left)
atOnce _ = pure ()

openRunRows :: Spec
openRunRows = describe "a saved run that can still land" $ do
    -- a run of this command's two steps
    let run writing (one, deadOne) (two, deadTwo) =
            [ Member (fst (writingSteps writing)) one deadOne
            , Member (snd (writingSteps writing)) two deadTwo
            ]
        expiredAndOpen writing (deadOne, deadTwo) left =
            pure $
                run
                    writing
                    (spare left 0 (stoppedShort left), deadOne)
                    (spare left 1 (stoppedLong left), deadTwo)
        bothOpen writing (deadOne, deadTwo) left =
            pure $
                run
                    writing
                    (spare left 0 (stoppedLong left), deadOne)
                    (spare left 1 (stoppedLong left), deadTwo)
        -- the three transactions of a creation
        creation left =
            [ Member
                "publish-state-script"
                (spare left 0 (stoppedLong left))
                []
            , Member
                "publish-application-script"
                (spare left 1 (stoppedLong left))
                []
            , Member "create" (spare left 2 (stoppedLong left)) []
            ]
        -- a publication refused because its input is gone
        lostPublication left = do
            gone <- neverMade
            pure $
                savedPayment
                    (rigWallet (stoppedRig left))
                    gone
                    (stoppedLong left)
        -- a transaction that needs the output of another
        needing tx left =
            savedPayment
                (rigWallet (stoppedRig left))
                (TxIn (txIdTx tx) (TxIx 0))
                (stoppedLong left)
        -- a transaction that only reads the output of another, as a
        -- creation reads the scripts it publishes
        onlyReading tx input left =
            savedPayment
                (rigWallet (stoppedRig left))
                input
                (stoppedLong left)
                & bodyTxL . referenceInputsTxBodyL
                    .~ Set.singleton (TxIn (txIdTx tx) (TxIx 0))
        -- a creation whose only saved transaction the ledger refused
        refusedCreate left =
            [ Member
                "create"
                (spare left 0 (stoppedLong left))
                [nodeRefused]
            ]
        warningOf r = fromMaybe "" (textAt "warning" (runReceipt r))
        stillHeld beside = case (besideMembers beside, besideDeadBefore beside) of
            ([_, open], [_, before]) -> do
                let left = besideRig beside
                heldFor
                    (stoppedRig left)
                    open
                    (stoppedLong left)
                    (besideNext beside)
                deadLinesOf (besideDir beside) open `shouldReturn` before
            _ -> expectationFailure "two members"
        warned consequence beside = do
            let left = besideRig beside
            end <- endAt (stoppedRig left) (stoppedLong left)
            warns consequence end (besideHash beside) (besideNext beside)
        quiet = silent . besideNext
        ends expected beside = endingOf (besideNext beside) `shouldBe` expected
    forM_ [createWriting, insertWriting, updateWriting] $ \writing -> do
        let titled = T.unpack (writingCommand writing)
        describe
            (titled <> ", one transaction of the run expired and one open")
            $ it "stops, and says until when"
            $ besideRun
                writing
                (expiredAndOpen writing ([], []))
                pastShort
                stillHeld
    it "stops beside a run that 4.0.0 gave up while one could still land" $
        besideRun
            createWriting
            (expiredAndOpen createWriting ([runExpired], [runDied]))
            pastShort
            stillHeld
    it "stops when the chain cannot answer about the open one's output" $
        withReleaseRig $ \rig -> do
            (dir, line) <- writingSetup createWriting rig
            left <- leftOn rig
            let open = spare left 1 (stoppedLong left)
            _ <-
                leaveRun
                    (rigWallet rig)
                    dir
                    "create"
                    [ Member
                        "publish-state-script"
                        (spare left 0 (stoppedShort left))
                        []
                    , Member "create" open []
                    ]
            pastShort left
            asked <- newIORef False
            next <- nextWrite rig line (unreadable asked (outputOf left 1))
            heldFor rig open (stoppedLong left) next
            deadLinesOf dir open `shouldReturn` []
            readIORef asked `shouldReturn` True
    forM_ [createWriting, insertWriting, updateWriting] $ \writing -> do
        let titled = T.unpack (writingCommand writing)
        describe (titled <> ", a refused transaction") $ do
            it "goes on beside one that can still land, and warns first" $
                besideRun
                    writing
                    (bothOpen writing ([nodeRefused], [runDied]))
                    atOnce
                    (warned (twice writing))
            it "goes on in silence when the refused one's output is gone" $
                besideRun
                    writing
                    ( \left -> do
                        lost <- lostPublication left
                        pure
                            [ Member
                                (fst (writingSteps writing))
                                lost
                                [nodeRefused]
                            ]
                    )
                    atOnce
                    quiet
    it
        "warns beside a refused create whose publications were already there"
        $ besideRun
            createWriting
            ( \left ->
                pure
                    [ Member
                        "create"
                        (spare left 0 (stoppedLong left))
                        [nodeRefused]
                    ]
            )
            atOnce
            (warned (Just secondRegistry))
    it "warns beside a refused create whose publication is found landed" $
        withReleaseRig $ \rig -> do
            (dir, line) <- writingSetup createWriting rig
            left <- leftOn rig
            let publication = spare left 0 (stoppedLong left)
            hash <-
                leaveRun
                    (rigWallet rig)
                    dir
                    "create"
                    [ Member "publish-state-script" publication []
                    , Member
                        "create"
                        (spare left 1 (stoppedLong left))
                        [nodeRefused]
                    ]
            takes rig publication
            next <- nextWrite rig line id
            end <- endAt rig (stoppedLong left)
            warns (Just secondRegistry) end hash next
    it "warns beside a refused create after the publication's landed line" $
        withReleaseRig $ \rig -> do
            (dir, line) <- writingSetup createWriting rig
            left <- leftOn rig
            let publication = spare left 0 (stoppedLong left)
                create = spare left 1 (stoppedLong left)
            hash <-
                leaveRun
                    (rigWallet rig)
                    dir
                    "create"
                    [ Member "publish-state-script" publication []
                    , Member "create" create [nodeRefused]
                    ]
            takes rig publication
            recordLanded dir publication
            started <- readJournal dir
            bundleStates started
                `shouldBe` [
                               ( hash
                               , BundleDead
                                    nodeRefused
                                    [txIdHex create]
                                    [txIdHex publication]
                               )
                           ]
            deadLinesOf dir create `shouldReturn` [Just nodeRefused]
            next <- nextWrite rig line id
            end <- endAt rig (stoppedLong left)
            warns (Just secondRegistry) end hash next
    it
        "control: silent when the create only reads the refused one's output"
        $ besideRun
            createWriting
            ( \left -> do
                lost <- lostPublication left
                pure
                    [ Member "publish-state-script" lost [nodeRefused]
                    , Member
                        "create"
                        (onlyReading lost (outputOf left 0) left)
                        [runDied]
                    ]
            )
            atOnce
            quiet
    it "goes on when the other only reads an output of the expired one" $
        besideRun
            createWriting
            ( \left -> do
                let publication = spare left 0 (stoppedShort left)
                pure
                    [ Member "publish-state-script" publication []
                    , Member
                        "create"
                        (onlyReading publication (outputOf left 1) left)
                        []
                    ]
            )
            pastShort
            quiet
    it "warns when the refused one cannot land and the create still can" $
        besideRun
            createWriting
            ( \left -> do
                lost <- lostPublication left
                pure
                    [ Member "publish-state-script" lost [nodeRefused]
                    , Member
                        "create"
                        (spare left 0 (stoppedLong left))
                        [runDied]
                    ]
            )
            atOnce
            (warned (Just secondRegistry))
    it
        "warns, naming no second registry, when a publication can still land"
        $ besideRun
            createWriting
            ( \left -> do
                lost <- lostPublication left
                pure
                    [ Member "publish-state-script" lost [nodeRefused]
                    , Member
                        "publish-application-script"
                        (spare left 0 (stoppedLong left))
                        [runDied]
                    , Member "create" (needing lost left) [runDied]
                    ]
            )
            atOnce
            (warned Nothing)
    it "control: silent when the rest needs the refused one's output" $
        besideRun
            createWriting
            ( \left -> do
                lost <- lostPublication left
                pure
                    [ Member "publish-state-script" lost [nodeRefused]
                    , Member "create" (needing lost left) [runDied]
                    ]
            )
            atOnce
            quiet
    it "warns beside a refused one when the other has expired" $
        besideRun
            createWriting
            ( \left ->
                pure $
                    run
                        createWriting
                        (spare left 0 (stoppedLong left), [nodeRefused])
                        (spare left 1 (stoppedShort left), [runDied])
            )
            pastShort
            (warned Nothing)
    it "warns when the chain cannot answer about the refused one's output" $
        withReleaseRig $ \rig -> do
            (dir, line) <- writingSetup createWriting rig
            left <- leftOn rig
            hash <- leaveRun (rigWallet rig) dir "create" (refusedCreate left)
            asked <- newIORef False
            next <- nextWrite rig line (unreadable asked (outputOf left 0))
            end <- endAt rig (stoppedLong left)
            warns (Just secondRegistry) end hash next
            readIORef asked `shouldReturn` True
    it "warns when the single saved copy of the refused one is gone" $
        besideRun
            createWriting
            (pure . refusedCreate)
            ( \left -> do
                (dir, _) <- writingSetup createWriting (stoppedRig left)
                loseCopy dir (spare left 0 (stoppedLong left))
            )
            (warned (Just secondRegistry))
    it "stops beside a run 4.0.0 gave up whose open copy is gone" $
        besideRun
            createWriting
            (expiredAndOpen createWriting ([runExpired], [runDied]))
            ( \left -> do
                (dir, _) <- writingSetup createWriting (stoppedRig left)
                loseCopy dir (spare left 1 (stoppedLong left))
                pastShort left
            )
            stillHeld
    it "warns when only the copy beside the journal is left" $
        besideRun
            createWriting
            (pure . refusedCreate)
            ( \left -> do
                (dir, _) <- writingSetup createWriting (stoppedRig left)
                pathsElsewhere dir
                loseBundles dir
            )
            (warned (Just secondRegistry))
    it
        "stops beside a run 4.0.0 gave up with only the copies beside the \
        \journal"
        $ besideRun
            createWriting
            (expiredAndOpen createWriting ([runExpired], [runDied]))
            ( \left -> do
                (dir, _) <- writingSetup createWriting (stoppedRig left)
                pathsElsewhere dir
                loseBundles dir
                pastShort left
            )
            stillHeld
    it "warns of the refused run where a second saved run stops the write" $
        withReleaseRig $ \rig -> do
            (dir, line) <- writingSetup createWriting rig
            left <- leftOn rig
            refused <-
                leaveRun (rigWallet rig) dir "create" (refusedCreate left)
            let address = bech32Address (walletAddr (rigWallet rig))
            exported <-
                runVia
                    rig
                    (envOf rig)
                    "registry"
                    "exported"
                    ( line
                        <> [ "--wallet-address"
                           , address
                           , "--bundle"
                           , rigDir rig </> "second.bundle"
                           ]
                    )
            runExit exported `shouldBe` ExitFailure 19
            before <- readJournal dir
            second <-
                case nub
                    [ saved
                    | entry <- before
                    , journalEvent entry == "waiting-for-signatures"
                    , Just saved <- [journalDetail entry]
                    , saved /= refused
                    ] of
                    [one] -> pure one
                    other -> fail ("second saved run: " <> show other)
            next <- nextWrite rig line id
            let r = nextRun next
                reason = fromMaybe "" (textAt "reason" (runReceipt r))
                pending = case runReceipt r of
                    Aeson.Object receipt
                        | Just (Aeson.Object bundle) <-
                            KeyMap.lookup "pendingBundle" receipt ->
                            KeyMap.lookup "hash" bundle
                    _ -> Nothing
            (runExit r, outcomeOf (runReceipt r))
                `shouldBe` (ExitFailure 19, Just "waiting-for-signatures")
            reason `shouldSatisfy` T.isInfixOf second
            reason `shouldSatisfy` (not . T.isInfixOf refused)
            pending `shouldBe` Just (Aeson.String second)
            nextSent next `shouldBe` False
            readJournal dir `shouldReturn` before
            end <- endAt rig (stoppedLong left)
            warningOf r `saysRefused` (Just secondRegistry, end, refused)
    it "warns when the refused one's inclusion was rolled back" $
        besideRun
            createWriting
            (pure . refusedCreate)
            ( \left -> do
                (dir, _) <- writingSetup createWriting (stoppedRig left)
                recordLanded dir (spare left 0 (stoppedLong left))
            )
            (warned (Just secondRegistry))
    it "control: silent when the refused one is still on the chain" $
        besideRun
            createWriting
            (pure . refusedCreate)
            ( \left -> do
                let create = spare left 0 (stoppedLong left)
                (dir, _) <- writingSetup createWriting (stoppedRig left)
                takes (stoppedRig left) create
                recordLanded dir create
            )
            quiet
    it "puts the warning in the receipt of an exported bundle" $
        withReleaseRig $ \rig -> do
            (dir, line) <- writingSetup createWriting rig
            left <- leftOn rig
            hash <- leaveRun (rigWallet rig) dir "create" (refusedCreate left)
            let address = bech32Address (walletAddr (rigWallet rig))
            next <- nextBy rig id $ \env ->
                runVia
                    rig
                    env
                    "registry"
                    "exported"
                    ( line
                        <> [ "--wallet-address"
                           , address
                           , "--bundle"
                           , rigDir rig </> "next.bundle"
                           ]
                    )
            end <- endAt rig (stoppedLong left)
            runExit (nextRun next) `shouldBe` ExitFailure 19
            warningOf (nextRun next)
                `saysRefused` (Just secondRegistry, end, hash)
    it "puts the warning in the receipt of a write the ledger refuses" $
        withReleaseRig $ \rig -> do
            (dir, line) <- writingSetup createWriting rig
            left <- leftOn rig
            hash <- leaveRun (rigWallet rig) dir "create" (refusedCreate left)
            let caps = capabilities rig
                refusing =
                    caps
                        { capSubmit = \_ ->
                            pure (Cage.SubmitRefused "the ledger said no")
                        }
                env = (envOf rig){envWrites = \_ k -> k refusing}
            r <- runKeyed rig env (rigKey rig) "refused again" line
            end <- endAt rig (stoppedLong left)
            runExit r `shouldBe` ExitFailure 11
            warningOf r `saysRefused` (Just secondRegistry, end, hash)
    it "puts the warning in the receipt of a write whose wait gave up" $
        withReleaseRig $ \rig -> do
            (dir, line) <- writingSetup createWriting rig
            left <- leftOn rig
            hash <- leaveRun (rigWallet rig) dir "create" (refusedCreate left)
            let caps = capabilities rig
                stalled =
                    caps
                        { capConfirm = \tx ->
                            throwIO
                                ( WaitFailure
                                    UndecidedConfirmationWait
                                    (txIdTx tx)
                                    1
                                    1
                                    Nothing
                                )
                        }
                env = (envOf rig){envWrites = \_ k -> k stalled}
            r <- runKeyed rig env (rigKey rig) "stalled" line
            end <- endAt rig (stoppedLong left)
            runExit r `shouldBe` ExitFailure 13
            warningOf r `saysRefused` (Just secondRegistry, end, hash)
    it "puts the warning in the receipt of a vault run that stops" $
        withReleaseRig $ \rig -> do
            (dir, _) <- writingSetup createWriting rig
            left <- leftOn rig
            hash <- leaveRun (rigWallet rig) dir "create" (refusedCreate left)
            withFakeService (\_ _ -> respond 503 [] "") $ \url _ -> do
                r <-
                    runVaulted
                        rig
                        (T.unpack url)
                        "registry"
                        "vault run"
                        (["create"] <> parameterFlags)
                end <- endAt rig (stoppedLong left)
                runExit r `shouldBe` ExitFailure 12
                warningOf r
                    `saysRefused` (Just secondRegistry, end, hash)
    it "gives no advice on a seed where a vault insert's answer is lost" $
        withReleaseRig $ \rig -> do
            token <- snd <$> createdRegistry rig
            withLosingNode rig (rigDir rig </> "registry") $ \url taken -> do
                r <-
                    runVaulted
                        rig
                        url
                        "registry"
                        "vault insert"
                        (bookLine rig token "alpha")
                runExit r `shouldBe` ExitFailure 15
                taken `shouldReturn` 1
                let reason =
                        fromMaybe "" (textAt "reason" (runReceipt r))
                reason `shouldSatisfy` T.isInfixOf "may or may not"
                reason `shouldSatisfy` (not . T.isInfixOf "--seed")
                reason
                    `shouldSatisfy` ( not
                                        . T.isInfixOf
                                            "do not run the command again"
                                    )
    it "control: stops when the first of the run is on the chain" $
        besideRun
            createWriting
            (pure . creation)
            (\left -> takes (stoppedRig left) (spare left 0 (stoppedLong left)))
            (ends stops)
    it "control: stops when none of the run is on the chain" $
        besideRun createWriting (pure . creation) atOnce (ends stops)
    it "control: goes on when both have expired" $
        besideRun
            createWriting
            (bothOpen createWriting ([], []))
            pastLong
            quiet
    it "control: goes on in silence when a refused run has expired" $
        besideRun
            createWriting
            (bothOpen createWriting ([nodeRefused], [runDied]))
            pastLong
            quiet
    it "goes on when the other needs an output of the expired one" $
        besideRun
            createWriting
            ( \left -> do
                let first = spare left 0 (stoppedShort left)
                pure $
                    run createWriting (first, []) (needing first left, [])
            )
            pastShort
            quiet
    it "goes on when the other's output is gone and one has expired" $
        besideRun
            createWriting
            ( \left -> do
                gone <- neverMade
                pure $
                    run
                        createWriting
                        (spare left 0 (stoppedShort left), [])
                        ( savedPayment
                            (rigWallet (stoppedRig left))
                            gone
                            (stoppedLong left)
                        , []
                        )
            )
            pastShort
            quiet
    it "stops beside a run stopped before its first journal line" $
        pendingWith
            "a run stopped while saving: issue 921, case 1, still open"
    it "stops beside a run stopped after one journal line of three" $
        pendingWith
            "a run stopped while saving: issue 921, case 1, still open"

-- ---------------------------------------------------------
-- A booking the registry state rules out
-- ---------------------------------------------------------

{- | What a command leaves behind on the node and in the wallet's journal: the
transactions the node took and every journal line of the wallet.
-}
leftBehind :: Rig -> String -> IO (Int, [(T.Text, T.Text)])
leftBehind rig token = do
    registry <- registryOf token
    sent <- length <$> readIORef (rigSubmitted rig)
    entries <- readJournal (registryJournal rig registry (rigWallet rig))
    pure (sent, [(journalTxId e, journalEvent e) | e <- entries])

{- | Book a key and expect the early refusal: a client refusal that sends,
stages and journals nothing, and whose reason is returned.
-}
refusedBooking :: Rig -> String -> String -> [String] -> IO String
refusedBooking rig token key extra = do
    before <- leftBehind rig token
    r <- run' rig "refused booking" (bookLine rig token key <> extra)
    runExit r `shouldBe` ExitFailure 10
    outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
    submissionsOf (runReceipt r) `shouldBe` []
    leftBehind rig token `shouldReturn` before
    pure (maybe "" T.unpack (textAt "reason" (runReceipt r)))

{- | The rig's capabilities with every read of the holders of this policy's
tokens answered by this: a typed failure, or an exception.
-}
holdersAnswering
    :: PolicyID
    -> IO (Either Cage.ReadFailure (Evidenced NoWitness Cage.Outputs))
    -> Rig
    -> Capabilities NoWitness IO
holdersAnswering policy answer rig =
    caps{capReads = (network, provider{Cage.acquire = acquiring})}
  where
    caps = capabilities rig
    (network, provider) = capReads caps
    acquiring acquisition use =
        Cage.acquire provider acquisition (use . faulty)
    faulty session =
        session
            { Cage.outputs = \query -> case query of
                HoldingAsset (held, _) | held == policy -> answer
                _ -> Cage.outputs session query
            }

{- | As Bob, when I book the registration of a key the registry state already
rules out, the booking is refused before I am asked to sign anything.
-}
worldAgreementRow :: Spec
worldAgreementRow =
    describe
        "the provider that answers the holders of one policy differently"
        $ it "answers several references as its exact reads do"
        $ withReleaseRig
        $ \rig -> do
            (token, held) <- reachedHolding rig
            registry <- registryOf token
            SessionIO.withLatest
                (capReads (holdersAnswering (fst registry) cannotAnswer rig))
                $ \session ->
                    agreesOnHeldAndAbsent session held (neighbourAbsent held)

earlyRefusalRows :: Spec
earlyRefusalRows = describe "booking a key the registry state rules out" $ do
    it "refuses an active key: it is already registered, nothing is sent" $
        withReleaseRig $ \rig -> do
            (token, _) <- reachedHolding rig
            reason <- refusedBooking rig token "alpha" []
            reason `shouldContain` "the key alpha is already registered"
            reason `shouldNotContain` "was terminated"

    it "refuses an active key whose termination is booked" $
        withReleaseRig $ \rig -> do
            (token, ref) <- reachedHolding rig
            terminating <-
                run' rig "terminate" (["terminate"] <> holdingFlags token ref)
            runExit terminating `shouldBe` ExitSuccess
            reason <- refusedBooking rig token "alpha" []
            reason `shouldContain` "the key alpha is already registered"
            reason `shouldNotContain` "was terminated"

    it "refuses a terminated key and says it was terminated" $
        withReleaseRig $ \rig -> do
            (token, ref) <- reachedHolding rig
            terminating <-
                run' rig "terminate" (["terminate"] <> holdingFlags token ref)
            pending <- pendingOf terminating
            folded <-
                run' rig "termination fold" (["fold"] <> pendingFlags token pending)
            runExit folded `shouldBe` ExitSuccess
            reason <- refusedBooking rig token "alpha" []
            reason
                `shouldContain` "the key alpha is already registered and was terminated"

    it
        "refuses an active key for a staged bundle as for a signed submission"
        $ withReleaseRig
        $ \rig -> do
            (token, _) <- reachedHolding rig
            let bundlePath = rigDir rig </> "insert.bundle"
                address = bech32Address (walletAddr (rigWallet rig))
            reason <-
                refusedBooking
                    rig
                    token
                    "alpha"
                    ["--wallet-address", address, "--bundle", bundlePath]
            reason `shouldContain` "the key alpha is already registered"
            doesFileExist bundlePath `shouldReturn` False

    it "books a key never registered beside a registered one, as before" $
        withReleaseRig $ \rig -> do
            (token, _) <- reachedHolding rig
            r <- run' rig "other key" (bookLine rig token "beta")
            runExit r `shouldBe` ExitSuccess
            outcomeOf (runReceipt r) `shouldBe` Just "success"
            [step | (step, _, _, _) <- submissionsOf (runReceipt r)]
                `shouldBe` ["book"]

    it "books when the provider cannot answer the state of the key" $
        withReleaseRig $ \rig -> do
            (token, _) <- reachedHolding rig
            registry <- registryOf token
            r <-
                runVia
                    rig
                    (envOf rig)
                        { envWrites = \_ k ->
                            k (holdersAnswering (fst registry) cannotAnswer rig)
                        }
                    "registry"
                    "unreadable"
                    (bookLine rig token "alpha")
            runExit r `shouldBe` ExitSuccess
            outcomeOf (runReceipt r) `shouldBe` Just "success"

    it "books when the provider's read of the state of the key throws" $
        withReleaseRig $ \rig -> do
            (token, _) <- reachedHolding rig
            registry <- registryOf token
            r <-
                runVia
                    rig
                    (envOf rig)
                        { envWrites = \_ k ->
                            k
                                ( holdersAnswering
                                    (fst registry)
                                    (ioError (userError "the provider fell over"))
                                    rig
                                )
                        }
                    "registry"
                    "throwing"
                    (bookLine rig token "alpha")
            runExit r `shouldBe` ExitSuccess
            outcomeOf (runReceipt r) `shouldBe` Just "success"

    it
        "keeps the fold refusing a request made unfoldable by a later registration"
        $ withReleaseRig
        $ \rig -> do
            (_, token) <- createdRegistry rig
            first <- run' rig "first booking" (bookLine rig token "alpha")
            second <- run' rig "second booking" (bookLine rig token "alpha")
            runExit second `shouldBe` ExitSuccess
            firstRef <- pendingOf first
            secondRef <- pendingOf second
            registered <-
                run' rig "first fold" (["fold"] <> pendingFlags token firstRef)
            runExit registered `shouldBe` ExitSuccess
            folded <-
                run' rig "second fold" (["fold"] <> pendingFlags token secondRef)
            outcomeOf (runReceipt folded) `shouldBe` Just "client-refusal"
            maybe "" T.unpack (textAt "reason" (runReceipt folded))
                `shouldContain` "is already registered"

-- | A typed failure of the provider's read.
cannotAnswer
    :: IO (Either Cage.ReadFailure (Evidenced NoWitness Cage.Outputs))
cannotAnswer = pure (Left (Cage.BackendReadFailure "the provider cannot answer"))

-- ---------------------------------------------------------
-- The session evidence in the staged receipts
-- ---------------------------------------------------------

{- | A staged insert, update and terminate each end in a receipt that carries
the sessions the command observed, as their facts were recorded, for the
bundle written for a signer elsewhere and for the refusal that follows reads.
-}
evidenceRows :: Spec
evidenceRows = describe
    "the receipts of the staged insert, update and terminate carry the session evidence"
    $ do
        let staged rig name =
                [ "--wallet-address"
                , bech32Address (walletAddr (rigWallet rig))
                , "--bundle"
                , rigDir rig </> name
                ]
            carried r = case runReceipt r of
                Aeson.Object fields -> KeyMap.lookup "sessionEvidence" fields
                _ -> Nothing
            absent = replicate 64 'a' <> "#0"
            -- the staged command over the recording environment: its receipt
            -- and what its capabilities recorded
            recording rig label args = do
                (env, recorded) <- factRecordingEnv rig
                r <- runVia rig env "registry" label args
                facts <- recorded
                pure (r, facts)
            carries r facts = do
                facts `shouldSatisfy` (not . null)
                shouldCarryEvidence (carried r) (evidenceOf facts)
        it "a booking staged for a signer elsewhere" $
            withReleaseRig $ \rig -> do
                (token, _) <- reachedHolding rig
                (r, facts) <-
                    recording
                        rig
                        "staged booking"
                        (bookLine rig token "beta" <> staged rig "insert.bundle")
                outcomeOf (runReceipt r) `shouldBe` Just "waiting-for-signatures"
                carries r facts
        it "a booking refused after reads: the key is already registered" $
            withReleaseRig $ \rig -> do
                (token, _) <- reachedHolding rig
                (r, facts) <-
                    recording
                        rig
                        "refused booking"
                        (bookLine rig token "alpha" <> staged rig "refused-insert.bundle")
                outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
                carries r facts
        it "an update staged for a signer elsewhere" $
            withReleaseRig $ \rig -> do
                (token, ref) <- reachedHolding rig
                (r, facts) <-
                    recording
                        rig
                        "staged update"
                        ( ["update"]
                            <> holdingFlags token ref
                            <> ["--payload", rigDir rig </> "payload-2.json"]
                            <> staged rig "update.bundle"
                        )
                outcomeOf (runReceipt r) `shouldBe` Just "waiting-for-signatures"
                carries r facts
        it "an update refused after reads: the holding is not on the chain" $
            withReleaseRig $ \rig -> do
                (token, _) <- reachedHolding rig
                (r, facts) <-
                    recording
                        rig
                        "refused update"
                        ( ["update", "--state-token", token, "--holding", absent]
                            <> ["--payload", rigDir rig </> "payload-2.json"]
                            <> staged rig "refused-update.bundle"
                        )
                outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
                carries r facts
        it "a termination staged for a signer elsewhere" $
            withReleaseRig $ \rig -> do
                (token, ref) <- reachedHolding rig
                (r, facts) <-
                    recording
                        rig
                        "staged termination"
                        ( ["terminate"]
                            <> holdingFlags token ref
                            <> staged rig "terminate.bundle"
                        )
                outcomeOf (runReceipt r) `shouldBe` Just "waiting-for-signatures"
                carries r facts
        it
            "a termination refused after reads: the holding is not on the chain"
            $ withReleaseRig
            $ \rig -> do
                (token, _) <- reachedHolding rig
                (r, facts) <-
                    recording
                        rig
                        "refused termination"
                        ( ["terminate", "--state-token", token, "--holding", absent]
                            <> staged rig "refused-terminate.bundle"
                        )
                outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
                carries r facts
        it
            "an update refused after the provider failed while it read the holding"
            $ withReleaseRig
            $ \rig -> do
                (token, ref) <- reachedHolding rig
                (env, recorded) <- refusingHolding rig ref
                r <-
                    runVia
                        rig
                        env
                        "registry"
                        "provider-failed update"
                        ( ["update"]
                            <> holdingFlags token ref
                            <> ["--payload", rigDir rig </> "payload-2.json"]
                            <> staged rig "failed-update.bundle"
                        )
                facts <- recorded
                outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
                runExit r `shouldBe` ExitFailure 10
                maybe "" T.unpack (textAt "reason" (runReceipt r))
                    `shouldContain` "the provider cannot answer for the holding"
                map factVerdict facts `shouldSatisfy` elem "Refused"
                carries r facts
        it
            "a termination refused after the provider failed while it read the holding"
            $ withReleaseRig
            $ \rig -> do
                (token, ref) <- reachedHolding rig
                (env, recorded) <- refusingHolding rig ref
                r <-
                    runVia
                        rig
                        env
                        "registry"
                        "provider-failed termination"
                        ( ["terminate"]
                            <> holdingFlags token ref
                            <> staged rig "failed-terminate.bundle"
                        )
                facts <- recorded
                outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
                runExit r `shouldBe` ExitFailure 10
                maybe "" T.unpack (textAt "reason" (runReceipt r))
                    `shouldContain` "the provider cannot answer for the holding"
                map factVerdict facts `shouldSatisfy` elem "Refused"
                carries r facts
        describe "a refusal that comes before any session" $ do
            let foreignToken = replicate 56 'b' <> "." <> replicate 64 'c'
                lines' rig =
                    [
                        ( "a booking"
                        , bookLine rig foreignToken "beta"
                        )
                    ,
                        ( "an update"
                        , ["update", "--state-token", foreignToken, "--holding", absent]
                            <> ["--payload", rigDir rig </> "payload-2.json"]
                        )
                    ,
                        ( "a termination"
                        , ["terminate", "--state-token", foreignToken, "--holding", absent]
                        )
                    ]
                refusedBefore rig label args = do
                    (r, facts) <- recording rig label args
                    outcomeOf (runReceipt r) `shouldBe` Just "client-refusal"
                    maybe "" T.unpack (textAt "reason" (runReceipt r))
                        `shouldContain` "state-token-foreign-release"
                    facts `shouldBe` []
                    pure r
            forM_ ["a booking", "an update", "a termination"] $ \what -> do
                it
                    ( what
                        <> " staged for a signer elsewhere says it had no session evidence, as null"
                    )
                    $ withReleaseRig
                    $ \rig -> do
                        args <- maybe (fail what) pure (lookup what (lines' rig))
                        r <-
                            refusedBefore rig what (args <> staged rig "before-session.bundle")
                        carried r `shouldBe` Just Aeson.Null
                it (what <> " that signs for itself keeps the receipt it had") $
                    withReleaseRig $ \rig -> do
                        args <- maybe (fail what) pure (lookup what (lines' rig))
                        r <- refusedBefore rig what args
                        carried r `shouldBe` Nothing

{- | The recording environment of the rig whose provider fails every read that
asks for this output with a typed failure, as a service that cannot answer
would, and answers every other read as the chain does. The facts the
capabilities recorded, the failed read among them, are returned with it.
-}
refusingHolding :: Rig -> TxIn -> IO (Env, IO [FactRecord])
refusingHolding rig held = do
    recorded <- newIORef []
    let caps0 = capabilities rig
        (network, provider) = capReads caps0
        refusing =
            provider
                { Cage.acquire = \acquisition use ->
                    Cage.acquire provider acquisition (use . faulty)
                }
        faulty session =
            session
                { Cage.outputs = \query ->
                    if asks query
                        then
                            pure
                                ( Left
                                    ( Cage.BackendReadFailure
                                        "the provider cannot answer for the holding"
                                    )
                                )
                        else Cage.outputs session query
                }
        asks = \case
            AtTxIn out -> out == held
            AnyOf queries -> any asks queries
            AllOf queries -> any asks queries
            _ -> False
        caps =
            caps0
                { capReads =
                    ( network
                    , observeProvider
                        unverifiedVerifier
                        (\fact -> modifyIORef' recorded (fact :))
                        refusing
                    )
                , capFacts = reverse <$> readIORef recorded
                }
    pure
        ( (envOf rig){envWrites = \_ k -> k caps}
        , reverse <$> readIORef recorded
        )

{- | A node that takes the transactions it is handed and whose answer to each
is lost. The second argument of the action counts those it took.
-}
withLosingNode
    :: Rig -> FilePath -> (String -> IO Int -> IO a) -> IO a
withLosingNode rig saved use = do
    taken <- newIORef []
    withFakeService (scene taken) $ \url _ ->
        use (T.unpack url) (length <$> readIORef taken)
  where
    json = [("content-type", "application/json")]
    rows values =
        respond
            200
            json
            (BSL.toStrict (Aeson.encode (Aeson.toJSON values)))
    scene taken seen _ = do
        let asked name =
                [ t
                | Just (Aeson.Object o) <-
                    [Aeson.decodeStrict (seenBody seen)]
                , Just (Aeson.Array values) <- [KeyMap.lookup name o]
                , Aeson.String t <- toList values
                ]
        held <- readIORef taken
        case seenPath seen of
            "/genesis" -> rows [Aeson.object ["networkmagic" Aeson..= magic]]
            "/tip" -> do
                tip <-
                    SessionIO.withLatest
                        (rawChainProvider (rigChain rig))
                        SessionIO.tip
                let SlotNo slot = Cage.observedSlot tip
                rows
                    [ Aeson.object
                        [ "hash" Aeson..= T.replicate 64 "1"
                        , "abs_slot" Aeson..= slot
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
                producers <- producersUnder saved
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
                tx <-
                    either (fail . show) pure $
                        decodeFullAnnotator
                            (eraProtVerHigh @ConwayEra)
                            "transaction"
                            decCBOR
                            (BSL.fromStrict (seenBody seen))
                modifyIORef'
                    taken
                    ( <>
                        [
                            ( txIdHex (tx :: ConwayTx)
                            , T.pack
                                (BC.unpack (B16.encode (seenBody seen)))
                            )
                        ]
                    )
                -- the relay's own words when the node never answered it
                respond
                    400
                    json
                    "{\"contents\":{\"contents\":\"Network.Socket.connect: does \
                    \not exist\",\"tag\":\"TxCmdTxSubmitConnectionError\"},\
                    \\"tag\":\"TxSubmitFail\"}"
            _ -> respond 404 [] "not served"

-- | The producing transactions the bundles saved under this folder carry.
producersUnder :: FilePath -> IO [(T.Text, T.Text)]
producersUnder dir = do
    names <- listDirectory dir
    fmap concat . forM names $ \name -> do
        let path = dir </> name
        folder <- doesDirectoryExist path
        if folder
            then producersUnder path
            else
                if "bundle-" `isPrefixOf` name
                    then do
                        bytes <- BS.readFile path
                        bundle <-
                            either (fail . show) pure (decodeBundle bytes)
                        pure
                            [ ( T.pack
                                    ( BC.unpack
                                        ( B16.encode
                                            (producerIdentity made)
                                        )
                                    )
                              , envelopeCborHex (producerEnvelope made)
                              )
                            | made <-
                                foldMap toList (bundleProducers bundle)
                            ]
                    else pure []
