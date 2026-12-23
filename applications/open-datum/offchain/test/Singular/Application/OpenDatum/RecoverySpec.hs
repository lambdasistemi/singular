{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.Application.OpenDatum.RecoverySpec
Description : Offline recovery: a recorded-answer core and a labelled synthetic supplement
License     : Apache-2.0

A submission can die between any two journal phases: the node's answer
never arrives, the process stops after a confirmation, its validity
expires, or an inclusion is rolled back. The next command reconciles
the journal against the chain ("Singular.CLI.Reconcile"), submitting
nothing. This module holds two groups, kept distinct by name and by
provenance:

- the __recovery core on recorded answers (incomplete create)__, which
  exercises the production 'reconcileIncomplete' composition against
  recorded answers; and
- a __synthetic saved-registry supplement__ (its own describe group,
  labelled "not recorded answers"), which exercises the production
  'reconcile' composition over a stub provider this suite builds. A
  synthetic read is never a recorded one: nothing in that group is
  served by the recorded fixture set.

Provider provenance of the recorded core: every chain read it makes
comes from the recorded preprod set
@test/fixtures/exchanges/preprod@ — raw status, headers and body recorded
read-only from the public preprod service, served over loopback
("Singular.Testing.FakeService") to haskell-lockness's Koios provider
under Singular's adapter. No node runs and no block is waited for in either group.
Most answers were recorded on 4 October 2026; the @address_utxos@ pages
for the candidate address the October set did not cover were recorded
on 8 October 2026, and the @tx_cbor@ answers of the transactions that
produced its outputs on 17 December 2026 (read only, by
@specs/880-lockness-provider/evidence/record_tx_cbor.py@). The set is therefore not one
simultaneous ledger snapshot: each answer replays its own moment, and
nothing here claims recovery behavior beyond those answer streams.

Provider provenance of the synthetic supplement: a stub session over
the repository's own fixture facilities serves a booted registry and
its public history; see the group's own documentation below. No
recorded fixture set holds a booted registry.

Saved bodies in the recorded core come from two producers, both bound
to their @prepared@ line by byte hash and derived id through the
production "Singular.CLI.ReceiptBody" reader:

- recorded transactions, served by the same fixture set: a real
  preprod transaction whose first output the recorded snapshot shows
  live. These stand in for one of our own submissions that the chain
  did include; nothing here claims we signed them.
- transactions this suite builds and signs through the production
  'submitBuilt' seam with a deterministic test key, spending inputs the
  recorded snapshot shows live. These are never sent anywhere: the
  injected submitter either loses the answer or reports an acceptance,
  and the recorded set cannot submit at all.

Every compared value in the recorded core is obtained at run time from
the producer: the candidate transactions are discovered from the
fixture set, their ids, inputs, outputs, addresses, script hashes and
validity bounds are read from the decoded bodies, and the live inputs
come from the recorded address answers. Journals, receipts, refusal
classes and exit codes are read back from the production composition;
none is supplied by the provider.

What the recorded core establishes: client recovery over recorded
answers for a create interrupted before its registry was saved. It
does not establish ledger acceptance of any transaction here, chain
finality, a node rollback, or a connected registry lifecycle; each
answer replays only its own moment, not the ledger. Saved-registry
reconciliation on recorded chain answers is not exercised anywhere in
this module and remains uncovered: the recorded fixture set holds no
booted registry, and the saved-registry 'Singular.CLI.Reconcile.reconcile'
variant runs only in the synthetic supplement, whose provider and
history are synthetic.
-}
module Singular.Application.OpenDatum.RecoverySpec (spec) where

import Control.Exception (throwIO, try)
import Control.Monad (forM, forM_, replicateM, when)
import Control.Monad.State.Strict (evalState)
import Data.Aeson ((.:))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (parseEither)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BSL
import Data.ByteString.Short qualified as SBS
import Data.Char (isSpace)
import Data.Either qualified as Either
import Data.Foldable (toList)
import Data.IORef (modifyIORef', newIORef, readIORef, writeIORef)
import Data.List qualified as List
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (isJust)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word64)
import Lens.Micro ((&), (.~), (^.))
import System.Directory (createDirectoryIfMissing)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import Cardano.Crypto.Hash.Blake2b (Blake2b_256)
import Cardano.Crypto.Hash.Class (hashToBytes, hashWith)
import Cardano.Ledger.Address (serialiseAddr)
import Cardano.Ledger.Alonzo.Scripts (AsIx (..))
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..))
import Cardano.Ledger.Api.Scripts.Data (Data (..))
import Cardano.Ledger.Api.Tx (bodyTxL, mkBasicTx, txIdTx, witsTxL)
import Cardano.Ledger.Api.Tx.Body
    ( ValidityInterval (..)
    , inputsTxBodyL
    , mintTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( TxOut
    , addrTxOutL
    , datumTxOutL
    , mkBasicTxOut
    , referenceScriptTxOutL
    )
import Cardano.Ledger.Api.Tx.Wits (rdmrsTxWitsL)
import Cardano.Ledger.BaseTypes
    ( Network (Testnet)
    , StrictMaybe (..)
    , TxIx (..)
    )
import Cardano.Ledger.Binary
    ( decCBOR
    , decodeFullAnnotator
    , serialize'
    )
import Cardano.Ledger.Conway.Scripts (ConwayPlutusPurpose (..))
import Cardano.Ledger.Core (eraProtVerHigh, hashScript)
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    )
import Cardano.Ledger.Plutus.ExUnits (ExUnits (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Data.Sequence.Strict qualified as StrictSeq
import MPF.Backend.Pure (emptyMPFInMemoryDB)
import PlutusCore.Data qualified as PLC

import Control.Tracer (nullTracer)
import Lockness.Koios (Config (..), defaultConfig, koiosProvider)
import Lockness.Seam.Objects qualified as O
import Lockness.Submit (Submitter (..))
import Singular.Application.OpenDatum.Envelope
    ( Control (..)
    , Envelope (..)
    , StateAsset (..)
    , envelopeHash
    , envelopeToData
    , envelopeVersion
    )
import Singular.Application.OpenDatum.Value
    ( liveEnvelope
    , openDatumApplication
    )
import Singular.CLI.Live
    ( Saved (..)
    , applicationAddr
    , txInText
    )
import Singular.CLI.Promise
    ( Promise (..)
    , matchesOutput
    , renderPromise
    )
import Singular.CLI.Proof (Leaf (..))
import Singular.CLI.Receipt
    ( BundleState (..)
    , JournalEntry (..)
    , OutcomeClass (..)
    , appendJournal
    , bodiesDir
    , chainTransitions
    , durableWrite
    , exitCodeOf
    , readJournal
    )
import Singular.CLI.Reconcile
    ( Reconciliation (..)
    , Recovery (..)
    , observe
    , observeVerdicts
    , reconcile
    , reconcileBundles
    , reconcileIncomplete
    , reconciledJson
    , recoverInclusion
    , refuseUnreconciled
    , rollBack
    , sighted
    )
import Singular.CLI.Registry (hexT)
import Singular.CLI.Session
    ( CommandFailure (..)
    , Expectation (..)
    , WriteContext (..)
    , confirmedTx
    , expecting
    , foldExpectationScalars
    , submitBuilt
    , txIdHex
    )
import Singular.Provider.Lockness (locknessLedgerProvider)
import Singular.Registry.Application
    ( ApplicationPinStanding (..)
    , DecodedHolding (..)
    )
import Singular.Registry.AssetName (deriveAssetName)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Config
    ( CageConfig (..)
    , bootStateFromCfg
    )
import Singular.Registry.Deployment (parseOutRef)
import Singular.Registry.Evidence (Evidenced (..), NoWitness)
import Singular.Registry.Ledger
    ( Addr
    , Coin (..)
    , ConwayEra
    , Root (..)
    , SlotNo (..)
    , TokenId (..)
    )
import Singular.Registry.LedgerProvider qualified as Cage
import Singular.Registry.SessionIO qualified as Cage
import Singular.Registry.Signing (signedTx)
import Singular.Registry.StubSession
    ( servingSession
    , stubSession
    , withAddressOutputs
    , withTip
    )
import Singular.Registry.TimeSource
    ( TimeSource
    , loadPinnedSource
    )
import Singular.Registry.Trie (Trie (getRoot))
import Singular.Registry.Trie.Pure (stateTrie)
import Singular.Registry.TxBuilder.BookingFixture qualified as Booking
import Singular.Registry.TxBuilder.Internal
    ( addrKeyHashBytes
    , cageAddrFromCfg
    , cagePolicyIdFromCfg
    , extractCageDatum
    , mkInlineDatum
    , mkRequestDatumWith
    , policyIdFromPin
    , requestAddrFromCfg
    , scriptHashBytes
    , toPlcData
    , txInToRef
    , walkEdge
    )
import Singular.Registry.Types
    ( CageDatum (..)
    , MintRedeemer (..)
    , OnChainRequest (..)
    , OnChainRoot (..)
    , RequestAction (..)
    , UpdateRedeemer (..)
    , edgeInsertActive
    , edgeUpdateTerminal
    )
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , loadWallet
    )
import Singular.Testing.FakeService
    ( Seen (..)
    , replayFixtures
    , withFakeService
    )
import Singular.Testing.Recorded
    ( Answer (..)
    , Body (..)
    , Fixture (..)
    , FixtureRequest (..)
    , FixtureSet (..)
    , loadFixtureSet
    )

spec :: Spec
spec = do
    describe "offline recovery over recorded answers" $ do
        boundaryRows
        lostAcknowledgementRows
        confirmedInterruptionRows
        expiryRows
        rollbackRows
        repeatedRows
        spentFirstOutputRows
    pendingBundleRows
    observedWordRows
    syntheticRows

-- ---------------------------------------------------------
-- The recorded boundary
-- ---------------------------------------------------------

boundaryRows :: Spec
boundaryRows = describe "the recorded recovery boundary" $ do
    it
        "loads the preprod fixture set through the existing provider decoder"
        $ do
            set <- fixtureSet
            setRevision set `shouldNotBe` ""
            length (setFixtures set) `shouldSatisfy` (> 0)
    it
        "discovers recorded transactions whose live first output can \
        \settle an uncertain submission"
        $ withRecordedStory
        $ \r -> do
            let candidates = recordedCandidates r
            length candidates `shouldSatisfy` (>= 2)
            forM_ candidates $ \tx -> do
                live <- liveAt (recordedView r) (firstAddress tx)
                TxIn (txIdTx tx) (TxIx 0) `shouldSatisfy` (`Set.member` live)

-- ---------------------------------------------------------
-- A lost acknowledgement resolves from positive evidence
-- ---------------------------------------------------------

lostAcknowledgementRows :: Spec
lostAcknowledgementRows =
    describe "a lost acknowledgement reconciles offline"
        $ it
            "records one confirmed and observed for each included \
            \transaction, preserving the evidence"
        $ withRecordedStory
        $ \r -> do
            let candidates = recordedCandidates r
            length candidates `shouldSatisfy` (>= 2)
            forM_ (take 2 candidates) $ \tx ->
                withSystemTempDirectory "singular-recovery" $ \dir -> do
                    (bytes, txid) <- prepareRecorded dir tx
                    journalBefore <- journalBytes dir
                    result <-
                        reconcileIncomplete "inspect" dir (chainWith True tx (recordedView r))
                    recIncluded (recoveryOf txid result) `shouldBe` True
                    recExcluded (recoveryOf txid result) `shouldBe` False
                    rcObserved result `shouldBe` [txid]
                    eventsOf txid dir
                        `shouldReturn` [ "prepared"
                                       , "submit-unknown"
                                       , "confirmed"
                                       , "observed"
                                       ]
                    journalAfter <- journalBytes dir
                    BS.isPrefixOf journalBefore journalAfter `shouldBe` True
                    savedBody dir txid `shouldReturn` B16.encode bytes
                    preparedLines dir `shouldReturn` 1
                    jsonField (reconciledJson result) "observed"
                        `shouldBe` Just (Aeson.toJSON [txid])
                    refuseUnreconciled result -- settled: writing proceeds

-- ---------------------------------------------------------
-- An interruption after confirmation observes once
-- ---------------------------------------------------------

confirmedInterruptionRows :: Spec
confirmedInterruptionRows =
    describe "an interruption after confirmation reconciles offline" $ do
        it
            "observes the durable after-state once, appending no second \
            \confirmation"
            $ twoCandidates
            $ \r tx _ ->
                withSystemTempDirectory "singular-recovery" $ \dir -> do
                    (_, txid) <- prepareConfirmedRecorded dir tx
                    journalBefore <- journalBytes dir
                    result <-
                        reconcileIncomplete "inspect" dir (chainWith True tx (recordedView r))
                    rcObserved result `shouldBe` [txid]
                    eventsOf txid dir
                        `shouldReturn` ["prepared", "submitted", "confirmed", "observed"]
                    journalAfter <- journalBytes dir
                    BS.isPrefixOf journalBefore journalAfter `shouldBe` True
                    preparedLines dir `shouldReturn` 1
                    refuseUnreconciled result
        it
            "keeps an expectation the evidence does not match unresolved, \
            \as stale state"
            $ twoCandidates
            $ \r tx other ->
                withSystemTempDirectory "singular-recovery" $ \dir -> do
                    (_, txid) <-
                        prepareConfirmedRecordedWith
                            dir
                            tx
                            (referenceExpectationOf other)
                    result <-
                        reconcileIncomplete "inspect" dir (chainWith True tx (recordedView r))
                    rcObserved result `shouldBe` []
                    eventsOf txid dir
                        `shouldReturn` ["prepared", "submitted", "confirmed"]
                    failure <- refusalOf result
                    outcomeClass failure `shouldBe` StaleState
                    exitCodeOf (outcomeClass failure)
                        `shouldBe` exitCodeOf StaleState
                    unresolvedField failure "case"
                        `shouldBe` Aeson.String "included"

-- ---------------------------------------------------------
-- Expiry needs a live spent input and a reached finite bound
-- ---------------------------------------------------------

expiryRows :: Spec
expiryRows =
    describe "an expired submission reconciles offline" $ do
        it
            "excludes one whose spent inputs are live and whose finite \
            \upper bound the recorded tip has exactly reached"
            $ withRecordedStory
            $ \r ->
                withRecordedWrite r PastBound LostAnswer $ \dir txid saved -> do
                    upperBoundOf saved `shouldSatisfy` isJust
                    -- the boundary itself: the bound equals the recorded tip
                    upperBoundOf saved `shouldBe` Just (recordedTip r)
                    journalBefore <- journalBytes dir
                    result <-
                        reconcileIncomplete
                            "inspect"
                            dir
                            (chainWith False saved (recordedView r))
                    recExcluded (recoveryOf txid result) `shouldBe` True
                    recIncluded (recoveryOf txid result) `shouldBe` False
                    rcExcluded result `shouldBe` [txid]
                    eventsOf txid dir
                        `shouldReturn` ["prepared", "submit-unknown", "excluded"]
                    journalAfter <- journalBytes dir
                    BS.isPrefixOf journalBefore journalAfter `shouldBe` True
                    jsonField (reconciledJson result) "excluded"
                        `shouldBe` Just (Aeson.toJSON [txid])
                    refuseUnreconciled result -- settled: writing proceeds
        it "keeps a bound one slot ahead of the recorded tip unresolved" $
            withRecordedStory $ \r ->
                withRecordedWrite r FutureBound LostAnswer $ \dir txid saved -> do
                    upperBoundOf saved `shouldSatisfy` isJust
                    upperBoundOf saved `shouldBe` Just (beyondBy 1 (recordedTip r))
                    result <-
                        reconcileIncomplete
                            "inspect"
                            dir
                            (chainWith False saved (recordedView r))
                    recExcluded (recoveryOf txid result) `shouldBe` False
                    recIncluded (recoveryOf txid result) `shouldBe` False
                    eventsOf txid dir
                        `shouldReturn` ["prepared", "submit-unknown"]
                    failure <- refusalOf result
                    outcomeClass failure `shouldBe` Partial
        it "keeps an unbounded one unresolved though its inputs are live" $
            withRecordedStory $ \r ->
                withRecordedWrite r LiveInputsNoBound LostAnswer $ \dir txid saved -> do
                    upperBoundOf saved `shouldBe` Nothing
                    result <-
                        reconcileIncomplete
                            "inspect"
                            dir
                            (chainWith False saved (recordedView r))
                    recExcluded (recoveryOf txid result) `shouldBe` False
                    recIncluded (recoveryOf txid result) `shouldBe` False
                    eventsOf txid dir
                        `shouldReturn` ["prepared", "submit-unknown"]
                    failure <- refusalOf result
                    outcomeClass failure `shouldBe` Partial
        it "keeps an undetermined one unresolved: no live evidence at all" $
            withRecordedStory $ \r ->
                withRecordedWrite r SpentInputsNoBound LostAnswer $ \dir txid saved -> do
                    result <-
                        reconcileIncomplete
                            "inspect"
                            dir
                            (chainWith False saved (recordedView r))
                    recExcluded (recoveryOf txid result) `shouldBe` False
                    recIncluded (recoveryOf txid result) `shouldBe` False
                    eventsOf txid dir
                        `shouldReturn` ["prepared", "submit-unknown"]
                    failure <- refusalOf result
                    outcomeClass failure `shouldBe` Partial
                    unresolvedField failure "case" `shouldBe` Aeson.String "unknown"

-- ---------------------------------------------------------
-- A rolled-back inclusion preserves identity and blocks resend
-- ---------------------------------------------------------

rollbackRows :: Spec
rollbackRows =
    describe "a rolled-back inclusion reconciles offline" $ do
        it
            "records one rolled-back from live spent inputs, keeping the \
            \identity and refusing the next write"
            $ withRecordedStory
            $ \r ->
                withRecordedWrite
                    r
                    LiveInputsNoBound
                    AnsweredAndConfirmed
                    $ \dir txid saved -> do
                        journalBefore <- journalBytes dir
                        result <-
                            reconcileIncomplete
                                "inspect"
                                dir
                                (chainWith False saved (recordedView r))
                        rcRolledBack result `shouldBe` [txid]
                        recExcluded (recoveryOf txid result) `shouldBe` False
                        recIncluded (recoveryOf txid result) `shouldBe` False
                        eventsOf txid dir
                            `shouldReturn` [ "prepared"
                                           , "submitted"
                                           , "confirmed"
                                           , "rolled-back"
                                           ]
                        jsonField (reconciledJson result) "rolledBack"
                            `shouldBe` Just (Aeson.toJSON [txid])
                        journalAfter <- journalBytes dir
                        BS.isPrefixOf journalBefore journalAfter `shouldBe` True
                        preparedLines dir `shouldReturn` 1
                        failure <- refusalOf result
                        outcomeClass failure `shouldBe` Partial
                        unresolvedField failure "case"
                            `shouldBe` Aeson.String "rolled-back"
        it "journals no rollback without live spent inputs" $
            withRecordedStory $ \r ->
                withRecordedWrite
                    r
                    SpentInputsNoBound
                    AnsweredAndConfirmed
                    $ \dir txid saved -> do
                        result <-
                            reconcileIncomplete
                                "inspect"
                                dir
                                (chainWith False saved (recordedView r))
                        rcRolledBack result `shouldBe` []
                        eventsOf txid dir
                            `shouldReturn` ["prepared", "submitted", "confirmed"]
                        failure <- refusalOf result
                        outcomeClass failure `shouldBe` StaleState

-- ---------------------------------------------------------
-- Repeated recovery records each effect once
-- ---------------------------------------------------------

repeatedRows :: Spec
repeatedRows =
    describe "a repeated reconciliation is idempotent" $ do
        it
            "appends nothing the second time, over the same journal and \
            \the same bytes"
            $ withRecordedStory
            $ \r -> do
                let candidates = recordedCandidates r
                length candidates `shouldSatisfy` (>= 2)
                forM_ (take 2 candidates) $ \tx ->
                    withSystemTempDirectory "singular-recovery" $ \dir -> do
                        _ <- prepareRecorded dir tx
                        let view = chainWith True tx (recordedView r)
                        first <- reconcileIncomplete "inspect" dir view
                        afterFirst <- journalBytes dir
                        second <- reconcileIncomplete "inspect" dir view
                        map recTx (rcRecovered second) `shouldBe` []
                        rcObserved second `shouldBe` []
                        rcRolledBack second `shouldBe` []
                        rcExcluded second `shouldBe` []
                        journalBytes dir `shouldReturn` afterFirst
                        preparedLines dir `shouldReturn` 1
                        -- a settled reconciliation refuses nothing, again
                        again <- try (refuseUnreconciled first)
                        case again of
                            Left failure ->
                                expectationFailure
                                    ("a settled recovery refused: " <> show (outcomeClass failure))
                            Right () -> pure ()
        it
            "repeats a rolled-back, an excluded and an unresolved outcome \
            \without new effects, over the same bytes"
            $ withRecordedStory
            $ \r ->
                forM_
                    [ (LiveInputsNoBound, AnsweredAndConfirmed)
                    , (PastBound, LostAnswer)
                    , (SpentInputsNoBound, LostAnswer)
                    ]
                    $ \(evidence, answer) ->
                        withRecordedWrite r evidence answer $ \dir txid saved -> do
                            let view = chainWith False saved (recordedView r)
                            bodyPath <- preparedBody dir txid
                            bodyBefore <- BS.readFile bodyPath
                            first <- reconcileIncomplete "inspect" dir view
                            afterFirst <- journalBytes dir
                            second <- reconcileIncomplete "inspect" dir view
                            -- an excluded outcome settles; a rolled-back or
                            -- unresolved one stays open and is re-reported
                            -- without journalling anything new
                            let staysOpen = case evidence of PastBound -> False; _ -> True
                            map recTx (rcRecovered second) `shouldBe` [txid | staysOpen]
                            rcObserved second `shouldBe` []
                            rcRolledBack second `shouldBe` []
                            rcExcluded second `shouldBe` []
                            journalBytes dir `shouldReturn` afterFirst
                            preparedLines dir `shouldReturn` 1
                            BS.readFile bodyPath `shouldReturn` bodyBefore
                            -- the repeated refusal keeps the first's class
                            let classOf = either (Left . outcomeClass) Right
                            firstClass <- classOf <$> try (refuseUnreconciled first)
                            secondClass <- classOf <$> try (refuseUnreconciled second)
                            firstClass `shouldBe` secondClass

-- ---------------------------------------------------------
-- A landed submission whose first output has been spent
-- ---------------------------------------------------------

{- | One interrupted publication that the chain took, read by the writes
that follow. The body spends inputs the recorded chain no longer holds,
pays a recorded publication's first output again, and carries an upper
bound the recorded tip has reached; its answer was lost. Supplied over the
recorded view: the inclusion of that one identity, what the provider's
archive holds of it, and whether its first output is unspent.
-}
spentFirstOutputRows :: Spec
spentFirstOutputRows =
    describe "the writes after a landed submission lost its answer" $ do
        it "go on while its first output is unspent" $
            landedWrites Lost FirstUnspent (Just True) settled
        it "go on after its first output is spent" $
            landedWrites Lost FirstSpent (Just True) settled
        it
            "take an unspent first output as its scripts' success, with \
            \nothing held in the archive"
            $ landedWrites Lost FirstUnspent Nothing settled
        it "journal failed scripts as rejected, never as done" $
            landedWrites Lost FirstSpent (Just False) $ \_ written -> do
                writtenStops written `shouldBe` replicate 3 Nothing
                map fst (writtenLines written)
                    `shouldBe` ["prepared", "submit-unknown", "rejected"]
                writtenAsked written `shouldBe` 1
        it
            "stay unsettled, saying so, when nothing shows its scripts' result"
            $ landedWrites Lost FirstSpent Nothing
            $ unshown Partial ["prepared", "submit-unknown"]
        it
            "do not take a confirmed line for the scripts' success when \
            \nothing shows their result"
            $ landedWrites Confirmed FirstSpent Nothing
            $ unshown
                StaleState
                ["prepared", "submit-unknown", "confirmed"]
        it "journal failed scripts as rejected after a confirmed line too" $
            landedWrites Confirmed FirstSpent (Just False) $ \_ written -> do
                writtenStops written `shouldBe` replicate 3 Nothing
                map fst (writtenLines written)
                    `shouldBe` [ "prepared"
                               , "submit-unknown"
                               , "confirmed"
                               , "rejected"
                               ]
  where
    settled l written = do
        writtenStops written `shouldBe` replicate 3 Nothing
        map fst (writtenLines written)
            `shouldBe` [ "prepared"
                       , "submit-unknown"
                       , "confirmed"
                       , "observed"
                       ]
        lookup "confirmed" (writtenLines written)
            `shouldBe` Just
                (Just "the transaction is on the chain and its scripts succeeded")
        lookup "observed" (writtenLines written)
            `shouldBe` Just
                ( Just
                    "insert: the reference output it created carries its \
                    \script"
                )
        upperBoundOf (landedBody l) `shouldSatisfy` isJust
        -- one question of the chain's inclusion for each write
        writtenAsked written `shouldBe` 3
    unshown refused events _ written = do
        map (fmap fst) (writtenStops written)
            `shouldBe` replicate 3 (Just refused)
        forM_ (writtenStops written) $ \stop ->
            fmap snd stop
                `shouldSatisfy` maybe
                    False
                    ( List.isInfixOf
                        "cannot show whether its scripts succeeded"
                    )
        map fst (writtenLines written) `shouldBe` events
        writtenAsked written `shouldBe` 3

data FirstOutput = FirstUnspent | FirstSpent

-- | What the journal already says of the submission.
data Prior
    = -- | its answer was lost
      Lost
    | -- | and it was then said confirmed, without an observation
      Confirmed

-- | What three successive writes did.
data Written = Written
    { writtenStops :: [Maybe (OutcomeClass, String)]
    , writtenLines :: [(Text, Maybe Text)]
    -- ^ the journal's events for the transaction, with their details
    , writtenAsked :: Int
    -- ^ how often the chain's inclusion was asked
    }

{- | Three successive writes over one landed publication. The archive holds
the body with the given script validity, or not at all.
-}
landedWrites
    :: Prior
    -> FirstOutput
    -> Maybe Bool
    -> (Landed -> Written -> IO a)
    -> IO a
landedWrites prior first archived story = withLandedSubmission $ \l -> do
    case prior of
        Lost -> pure ()
        Confirmed -> do
            entries <- readJournal (landedDir l)
            case reverse [e | e <- entries, journalTxId e == landedTxId l] of
                latest : _ ->
                    appendJournal
                        (landedDir l)
                        latest{journalEvent = "confirmed", journalDetail = Nothing}
                [] -> fail "the landed submission left no line"
    asked <- newIORef (0 :: Int)
    let unspent ref = pure $ case first of
            FirstUnspent
                | ref == landedFirstRef l -> Just (landedFirstOutput l)
            _ -> Nothing
        view =
            holdingBody archived (landedBody l) $
                answering True (landedBody l) unspent (landedView l)
        counted =
            view
                { Cage.inclusion = \ids ->
                    modifyIORef' asked (+ 1) >> Cage.inclusion view ids
                }
    stops <- threeWrites (landedDir l) counted
    entries <- readJournal (landedDir l)
    count <- readIORef asked
    story
        l
        Written
            { writtenStops = stops
            , writtenLines =
                [ (journalEvent e, journalDetail e)
                | e <- entries
                , journalTxId e == landedTxId l
                ]
            , writtenAsked = count
            }

data Landed = Landed
    { landedDir :: FilePath
    , landedView :: Cage.Session NoWitness IO
    -- ^ the recorded view
    , landedBody :: ConwayTx
    , landedTxId :: Text
    , landedFirstRef :: TxIn
    , landedFirstOutput :: TxOut ConwayEra
    }

withLandedSubmission :: (Landed -> IO a) -> IO a
withLandedSubmission story = withRecordedStory $ \r -> do
    producer <- case recordedCandidates r of
        (tx : _) -> pure tx
        [] -> fail "the recorded set holds no candidate transaction"
    out0 <- case toList (producer ^. bodyTxL . outputsTxBodyL) of
        (o : _) -> pure o
        [] -> fail "the recorded candidate has no output"
    let address = firstAddress producer
        spent = toList (producer ^. bodyTxL . inputsTxBodyL)
        body =
            mkBasicTx
                ( mkBasicTxBody
                    & inputsTxBodyL .~ Set.fromList spent
                    & outputsTxBodyL
                        .~ StrictSeq.fromList
                            [ out0
                            , mkBasicTxOut address (MaryValue (Coin 4_000_000) mempty)
                            ]
                    & vldtTxBodyL
                        .~ ValidityInterval SNothing (SJust (recordedTip r))
                )
    withSystemTempDirectory "singular-recovery" $ \root -> do
        wallet <- storyWallet root
        let dir = root </> "registry"
        writing <- storyContext dir wallet (recordedProvider r) LostAnswer
        lost <-
            try @CommandFailure
                ( submitBuilt
                    writing
                    "publish-state-script"
                    (const (expecting (referenceExpectationOf producer)))
                    (\_ -> pure (body, ()))
                )
        case lost of
            Left _ -> pure ()
            Right _ -> fail "the submission was answered"
        txid <- preparedTxId dir
        (_, saved) <- savedTx dir txid
        let firstRef = TxIn (txIdTx saved) (TxIx 0)
        -- what the examples rest on, read from the recorded chain
        live <- liveAt (recordedView r) address
        live `shouldSatisfy` Set.notMember firstRef
        forM_ spent $ \input -> live `shouldSatisfy` Set.notMember input
        story
            Landed
                { landedDir = dir
                , landedView = recordedView r
                , landedBody = saved
                , landedTxId = txid
                , landedFirstRef = firstRef
                , landedFirstOutput = out0
                }

{- | What stops each of three successive writes, or nothing when a write
goes on. The third reads a tip far past the body's upper bound.
-}
threeWrites
    :: FilePath
    -> Cage.Session NoWitness IO
    -> IO [Maybe (OutcomeClass, String)]
threeWrites dir view = do
    early <- replicateM 2 (nextWrite view)
    late <- nextWrite (laterBy 100_000 view)
    pure (early <> [late])
  where
    nextWrite seen = do
        result <- reconcileIncomplete "insert" dir seen
        outcome <- try @CommandFailure (refuseUnreconciled result)
        pure $ case outcome of
            Right () -> Nothing
            Left (CommandFailure cls why _) -> Just (cls, why)

{- | A vault run's bundle settles by inclusion alone: a member the chain has is
landed, whatever is left of its outputs or said of its scripts, and no other
member is touched.
-}
pendingBundleRows :: Spec
pendingBundleRows =
    describe "a pending bundle"
        $ forM_
            [ ("no copy in the archive", Nothing)
            , ("a copy saying its scripts failed", Just False)
            ]
        $ \(held, archived) ->
            it
                ( "lands the member the chain has, its first output spent, \
                  \with "
                    <> held
                    <> ", and leaves the absent one waiting"
                )
                $ withSystemTempDirectory "singular-bundle"
                $ \dir -> do
                    included <- member '8'
                    absent <- member '9'
                    mapM_ (journalMember dir) [included, absent]
                    let status asked
                            | asked == txIdTx included =
                                Cage.IncludedAt
                                    (Cage.At (SlotNo 1) (BS.replicate 32 1))
                                    3
                            | otherwise = Cage.NotOnChain
                        chain =
                            withTip
                                ( Cage.TipObservation
                                    (SlotNo 7)
                                    (BS.replicate 32 3)
                                    7
                                    0
                                )
                                stubSession
                        view =
                            holdingBody archived included $
                                chain
                                    { Cage.inclusion = \ids ->
                                        pure
                                            ( Right
                                                ( Evidenced
                                                    (map status ids)
                                                    Nothing
                                                )
                                            )
                                    , Cage.outputs = \case
                                        Cage.AtTxIn ref ->
                                            pure
                                                (Left (Cage.MissingOutput ref))
                                        query -> Cage.outputs chain query
                                    }
                    (states, _) <- reconcileBundles "update" dir view
                    states
                        `shouldBe` [
                                       ( "a-bundle"
                                       , BundlePending [txIdHex absent]
                                       )
                                   ]
                    eventsOf (txIdHex included) dir
                        `shouldReturn` ["waiting-for-signatures", "landed"]
                    eventsOf (txIdHex absent) dir
                        `shouldReturn` ["waiting-for-signatures"]
  where
    member digit = do
        seed <-
            either
                (fail . ("bundle fixture: " <>))
                pure
                (parseOutRef (T.pack (replicate 64 digit <> "#0")))
        pure $
            mkBasicTx
                ( mkBasicTxBody
                    & inputsTxBodyL .~ Set.singleton seed
                    & outputsTxBodyL
                        .~ StrictSeq.singleton
                            ( mkBasicTxOut
                                (cageAddrFromCfg Booking.cfg Testnet)
                                (MaryValue (Coin 2_000_000) mempty)
                            )
                    & vldtTxBodyL
                        .~ ValidityInterval SNothing (SJust (SlotNo 1_000))
                )
    journalMember dir body = do
        let txid = txIdHex body
            raw = serialize' (eraProtVerHigh @ConwayEra) body
            path = bodiesDir dir </> (T.unpack txid <> ".cbor")
        createDirectoryIfMissing True (bodiesDir dir)
        durableWrite path (B16.encode raw)
        appendJournal
            dir
            JournalEntry
                { journalCommand = "update"
                , journalStep = "update"
                , journalTxId = txid
                , journalEvent = "waiting-for-signatures"
                , journalDetail = Just "a-bundle"
                , journalInputs = Nothing
                , journalBody = Just path
                , journalBodyHash =
                    Just (hexT (hashToBytes (hashWith @Blake2b_256 id raw)))
                , journalNetwork = Just 1
                , journalEra = Just "Conway"
                , journalChainPoint = Nothing
                , journalSession = Nothing
                , journalObservedTip = Nothing
                , journalKey = Nothing
                , journalExpect = Nothing
                , journalEdge = Nothing
                , journalRootBefore = Nothing
                , journalRootAfter = Nothing
                , journalTransitions = Nothing
                , journalTime = Nothing
                }

{- | What recovery writes when it reads an after-state back names what the
transaction created: the output may have been spent since.
-}
observedWordRows :: Spec
observedWordRows =
    describe "what recovery writes of an included transaction"
        $ it
            "names what its first output was created with, never that it is \
            \still there"
        $ withSystemTempDirectory "singular-words"
        $ \dir -> do
            wallet <- storyWallet dir
            let address = walletAddr wallet
                bech = T.pack (bech32Address address)
                plain =
                    mkBasicTxOut address (MaryValue (Coin 2_000_000) mempty)
                state = foldStateOutput address foldTestRoot
                spentRequest = foldSeedRef
                tid = TokenId (AssetName "registry")
                request =
                    plain
                        & datumTxOutL
                            .~ mkInlineDatum
                                ( mkRequestDatumWith
                                    tid
                                    address
                                    "a-key"
                                    edgeInsertActive
                                    2_000_000
                                    0
                                    (serialiseAddr address, Nothing)
                                )
                returned =
                    plain
                        & datumTxOutL
                            .~ mkInlineDatum
                                (toPlcData (txInToRef spentRequest))
                policy = cagePolicyIdFromCfg Booking.cfg
                -- a promised token name has 32 bytes
                held = AssetName (SBS.toShort (BS.replicate 32 104))
                token =
                    mkBasicTxOut
                        address
                        ( MaryValue
                            (Coin 2_000_000)
                            ( MultiAsset
                                ( Map.singleton
                                    policy
                                    (Map.singleton held 1)
                                )
                            )
                        )
                said expect inputs out = do
                    let line =
                            (foldPrepared "tx" "rb" (singleTransition :| []))
                                { journalExpect = Just expect
                                , journalInputs = inputs
                                , journalTransitions = Nothing
                                , journalKey = Nothing
                                , journalEdge = Nothing
                                , journalRootBefore = Nothing
                                , journalRootAfter = Nothing
                                }
                    observeVerdicts "insert" line out Nothing
                singleTransition =
                    ( "req"
                    , hexT foldKeyA
                    , edgeInsertActive
                    , "terminal"
                    , hexT foldTestRoot
                    )
            said "state" Nothing state
                `shouldReturn` [Right "insert: it created the state output"]
            said "request" Nothing request
                `shouldReturn` [Right "insert: it created the request output"]
            said
                ("reclaim:" <> txInText spentRequest)
                (Just [txInText spentRequest])
                returned
                `shouldReturn` [ Right
                                    "insert: it created the request-bound \
                                    \return output"
                               ]
            said ("funding:" <> bech) Nothing plain
                `shouldReturn` [ Right
                                    "insert: it created the funding output, \
                                    \ada only, at the payer's address"
                               ]
            said
                (renderPromise (HoldsToken policy held))
                Nothing
                token
                `shouldReturn` [ Right
                                    "insert: the first output it created \
                                    \holds the token alone"
                               ]
            said (renderPromise (PaidTo bech)) Nothing plain
                `shouldReturn` [ Right
                                    "insert: the first output it created is \
                                    \ada only, at the address it was paid to"
                               ]
            said (renderPromise (matchesOutput state)) Nothing state
                `shouldReturn` [ Right
                                    "insert: the first output it created \
                                    \matches the complete output prepared by \
                                    \the command"
                               ]

-- | The recorded view of a chain that has, or does not have, this body.
chainWith
    :: Bool
    -> ConwayTx
    -> Cage.Session NoWitness IO
    -> Cage.Session NoWitness IO
chainWith included body view = answering included body unspent view
  where
    unspent ref = lookup ref <$> Cage.outputsAt view (firstAddress body)

{- | The same view, answering inclusion for this body's identity alone and
each reference from what the given read holds unspent.
-}
answering
    :: Bool
    -> ConwayTx
    -> (TxIn -> IO (Maybe (TxOut ConwayEra)))
    -> Cage.Session NoWitness IO
    -> Cage.Session NoWitness IO
answering included body unspent view =
    view
        { Cage.inclusion = \ids ->
            pure $
                if ids == [txIdTx body]
                    then Right (Evidenced [status] Nothing)
                    else
                        Left
                            ( Cage.BackendReadFailure
                                "inclusion was asked of another identity"
                            )
        , Cage.outputs = \case
            Cage.AtTxIn ref ->
                maybe
                    (Left (Cage.MissingOutput ref))
                    (\out -> Right (Evidenced [(ref, out)] Nothing))
                    <$> unspent ref
            query -> Cage.outputs view query
        }
  where
    status
        | included =
            Cage.IncludedAt (Cage.At (SlotNo 1) (BS.replicate 32 1)) 3
        | otherwise = Cage.NotOnChain

{- | The same view, whose archive holds this body with the given script
validity, or does not hold it.
-}
holdingBody
    :: Maybe Bool
    -> ConwayTx
    -> Cage.Session NoWitness IO
    -> Cage.Session NoWitness IO
holdingBody archived body view =
    view{Cage.transactions = pure . Right . fmap held}
  where
    held asked = case archived of
        Just valid
            | asked == txIdTx body ->
                Cage.HeldByArchive
                    ( Cage.ArchivedTransaction
                        asked
                        (serialize' (eraProtVerHigh @ConwayEra) body)
                        body
                        valid
                    )
        _ -> Cage.NotHeldByArchive asked

-- | The same view at a later tip.
laterBy
    :: Word64
    -> Cage.Session NoWitness IO
    -> Cage.Session NoWitness IO
laterBy slots view =
    view
        { Cage.tipObservation = fmap (fmap later) (Cage.tipObservation view)
        }
  where
    later (Evidenced seen w) =
        Evidenced
            seen{Cage.observedSlot = beyondBy slots (Cage.observedSlot seen)}
            w

-- ---------------------------------------------------------
-- The recorded view
-- ---------------------------------------------------------

-- | Everything a story needs from the recorded set.
data Recorded = Recorded
    { recordedView :: Cage.Session NoWitness IO
    , recordedProvider :: (Cage.Network, Cage.LedgerProvider NoWitness IO)
    , recordedCandidates :: [ConwayTx]
    , recordedTip :: SlotNo
    }

fixtureSet :: IO FixtureSet
fixtureSet = do
    loaded <- loadFixtureSet "test/fixtures/exchanges/preprod"
    either
        (fail . ("the recorded preprod set does not load: " <>) . show)
        pure
        loaded

{- | Run one story over a provider served only by the recorded set, and
require at the end that only recorded reads reached the service.
-}
withRecordedStory :: (Recorded -> IO a) -> IO a
withRecordedStory story = do
    set <- fixtureSet
    withFakeService (replayFixtures set) $ \url requests -> do
        made <- koiosProvider (recordedConfig url)
        served <- either (fail . T.unpack) pure made
        let provider =
                locknessLedgerProvider
                    (Cage.Network 1)
                    recordedTime
                    served
                    (Submitter (\_ -> fail "a recorded set submits nothing"))
        Cage.withLatest (Cage.Network 1, provider) $ \view -> do
            candidates <- inclusionCandidates view
            tip <- Cage.tip view
            result <-
                story
                    Recorded
                        { recordedView = view
                        , recordedProvider = (Cage.Network 1, provider)
                        , recordedCandidates = candidates
                        , recordedTip = Cage.observedSlot tip
                        }
            seen <- map seenPath <$> requests
            seen
                `shouldSatisfy` all (`elem` ["/tip", "/address_utxos", "/tx_cbor"])
            seen `shouldNotSatisfy` elem "/submittx"
            pure result
  where
    -- the recordings hold pages of twenty rows
    recordedConfig url =
        (defaultConfig (O.Network 1) url)
            { configPageSize = 20
            , configPageCeiling = 10
            }

{- | The recorded set records no time; a window is judged on the reviewed
preprod time source.
-}
recordedTime :: IO (Either Cage.ReadFailure TimeSource)
recordedTime = loadPinnedSource 1 Nothing

-- | Run a story needing two distinct recorded candidates.
twoCandidates :: (Recorded -> ConwayTx -> ConwayTx -> IO a) -> IO a
twoCandidates story = withRecordedStory $ \r -> case recordedCandidates r of
    (tx : other : _) -> story r tx other
    _ -> fail "the recorded set holds too few candidates"

-- ---------------------------------------------------------
-- Recorded transactions as saved bodies
-- ---------------------------------------------------------

{- | Every recorded transaction whose outputs pay exactly one address,
whose first output carries a reference script, and whose first
output the recorded snapshot shows live at that address.
-}
inclusionCandidates :: Cage.Session NoWitness IO -> IO [ConwayTx]
inclusionCandidates view = do
    set <- fixtureSet
    decoded <- traverse tryRecordedTx (txCborFixtures set)
    let shaped =
            [ tx
            | Just tx <- decoded
            , (out0 : more) <- [toList (tx ^. bodyTxL . outputsTxBodyL)]
            , all ((== out0 ^. addrTxOutL) . (^. addrTxOutL)) more
            , SJust _ <- [out0 ^. referenceScriptTxOutL]
            ]
    fmap concat . forM shaped $ \tx -> do
        live <- liveAt view (firstAddress tx)
        pure [tx | TxIn (txIdTx tx) (TxIx 0) `Set.member` live]

{- | One fixture's transaction when the ledger decodes it as Conway:
a recording of another era is not a candidate, and the extent stays
fail-closed through the stories' candidate-count assertions.
-}
tryRecordedTx :: Fixture -> IO (Maybe ConwayTx)
tryRecordedTx fixture = do
    outcome <- try (decodeRecordedTx fixture)
    pure $ case outcome of
        Left (_ :: IOError) -> Nothing
        Right tx -> Just tx

-- | A slot the given number beyond another.
beyondBy :: Word64 -> SlotNo -> SlotNo
beyondBy n (SlotNo slot) = SlotNo (slot + n)

-- | The outputs live at an address, as the recorded answers show them.
liveAt :: Cage.Session NoWitness IO -> Addr -> IO (Set.Set TxIn)
liveAt view addr = Set.fromList . map fst <$> Cage.outputsAt view addr

-- | The first output's address of a recorded transaction.
firstAddress :: ConwayTx -> Addr
firstAddress tx = case toList (tx ^. bodyTxL . outputsTxBodyL) of
    (o : _) -> o ^. addrTxOutL
    [] -> error "a recorded transaction with no outputs"

-- | Every @tx_cbor@ fixture of the set.
txCborFixtures :: FixtureSet -> [Fixture]
txCborFixtures set =
    [ f
    | f <- setFixtures set
    , fixtureCall (fixtureRequest f) == "tx_cbor"
    ]

{- | One fixture's recorded transaction, decoded by the ledger from its
own recorded bytes.
-}
decodeRecordedTx :: Fixture -> IO ConwayTx
decodeRecordedTx fixture = do
    bytes <- recordedBytesOf fixture
    either
        (fail . ("a recorded transaction does not decode: " <>) . show)
        pure
        ( decodeFullAnnotator
            (eraProtVerHigh @ConwayEra)
            "transaction"
            decCBOR
            (BSL.fromStrict bytes)
        )

-- | The raw bytes a @tx_cbor@ fixture's single row carries.
recordedBytesOf :: Fixture -> IO ByteString
recordedBytesOf fixture = do
    rows <-
        either
            (fail . ("a recorded tx_cbor body does not decode: " <>))
            pure
            ( Aeson.eitherDecodeStrict'
                (answerBody (fixtureAnswer fixture))
                :: Either String [Aeson.Value]
            )
    case rows of
        [row] -> do
            hex <-
                either
                    (fail . ("a recorded tx_cbor row carries no cbor: " <>))
                    pure
                    (parseEither (Aeson.withObject "row" (.: "cbor")) row)
            either
                (fail . ("recorded cbor is not hex: " <>))
                pure
                (B16.decode (TE.encodeUtf8 hex))
        _ -> fail "a recorded tx_cbor answer does not hold exactly one row"

{- | The bytes the fixture set recorded for this transaction, whose
request names exactly its id.
-}
recordedBytes :: ConwayTx -> IO ByteString
recordedBytes tx = do
    set <- fixtureSet
    let wanted = txIdHex tx
        namesThis f = case fixtureBody (fixtureRequest f) of
            JsonBody value -> hashNamed value == Just wanted
            _ -> False
    case [f | f <- txCborFixtures set, namesThis f] of
        [one] -> recordedBytesOf one
        _ ->
            fail "the recorded set does not hold exactly one cbor per candidate"
  where
    hashNamed value = case value of
        Aeson.Object o -> case KeyMap.lookup "_tx_hashes" o of
            Just (Aeson.Array named) -> case toList named of
                [Aeson.String h] -> Just h
                _ -> Nothing
            _ -> Nothing
        _ -> Nothing

{- | The expectation a reference-publishing transaction's readback must
find: its first output's script hash.
-}
referenceExpectationOf :: ConwayTx -> Text
referenceExpectationOf tx =
    case toList (tx ^. bodyTxL . outputsTxBodyL) of
        (o : _)
            | SJust script <- o ^. referenceScriptTxOutL ->
                "reference:" <> hexT (scriptHashBytes (hashScript script))
        _ -> "state"

-- ---------------------------------------------------------
-- Journals and saved bodies
-- ---------------------------------------------------------

{- | Save a recorded transaction's own bytes as the saved body of a
@prepared@ line naming its derived id, as an interrupted write left
them, with the node's answer never arriving.
-}
prepareRecorded :: FilePath -> ConwayTx -> IO (ByteString, Text)
prepareRecorded dir tx =
    prepareRecordedWith
        dir
        tx
        (referenceExpectationOf tx)
        "submit-unknown"

prepareConfirmedRecorded
    :: FilePath -> ConwayTx -> IO (ByteString, Text)
prepareConfirmedRecorded dir tx =
    prepareConfirmedRecordedWith dir tx (referenceExpectationOf tx)

prepareConfirmedRecordedWith
    :: FilePath -> ConwayTx -> Text -> IO (ByteString, Text)
prepareConfirmedRecordedWith dir tx expect = do
    prepared <- prepareRecordedWith dir tx expect "submitted"
    appendJournal
        dir
        (recoveryBase (snd prepared)){journalEvent = "confirmed"}
    pure prepared

prepareRecordedWith
    :: FilePath -> ConwayTx -> Text -> Text -> IO (ByteString, Text)
prepareRecordedWith dir tx expect answerEvent = do
    bytes <- recordedBytes tx
    let txid = txIdHex tx
        bodyPath = bodiesDir dir </> T.unpack txid <> ".cbor.hex"
    createDirectoryIfMissing True (bodiesDir dir)
    durableWrite bodyPath (B16.encode bytes)
    appendJournal
        dir
        (recoveryBase txid)
            { journalEvent = "prepared"
            , journalDetail = Just "an interrupted write, replayed offline"
            , journalInputs =
                Just (map txInText (toList (tx ^. bodyTxL . inputsTxBodyL)))
            , journalBody = Just bodyPath
            , journalBodyHash =
                Just (hexT (hashToBytes (hashWith @Blake2b_256 id bytes)))
            , journalNetwork = Just 1
            , journalEra = Just "Conway"
            , journalExpect = Just expect
            }
    appendJournal dir (recoveryBase txid){journalEvent = answerEvent}
    pure (bytes, txid)

recoveryBase :: Text -> JournalEntry
recoveryBase txid =
    JournalEntry
        { journalCommand = "insert"
        , journalStep = "fold"
        , journalTxId = txid
        , journalEvent = "prepared"
        , journalDetail = Nothing
        , journalInputs = Nothing
        , journalBody = Nothing
        , journalBodyHash = Nothing
        , journalNetwork = Nothing
        , journalEra = Nothing
        , journalChainPoint = Nothing
        , journalSession = Nothing
        , journalObservedTip = Nothing
        , journalKey = Nothing
        , journalExpect = Nothing
        , journalEdge = Nothing
        , journalRootBefore = Nothing
        , journalRootAfter = Nothing
        , journalTransitions = Nothing
        , journalTime = Nothing
        }

journalBytes :: FilePath -> IO ByteString
journalBytes dir = BS.readFile (dir </> "journal.jsonl")

savedBody :: FilePath -> Text -> IO ByteString
savedBody dir txid =
    BS.readFile (bodiesDir dir </> T.unpack txid <> ".cbor.hex")

eventsOf :: Text -> FilePath -> IO [Text]
eventsOf txid dir =
    map journalEvent . filter ((== txid) . journalTxId)
        <$> readJournal dir

preparedLines :: FilePath -> IO Int
preparedLines dir =
    length . filter ((== "prepared") . journalEvent) <$> readJournal dir

-- | The saved-body path the one prepared line of a transaction names.
preparedBody :: FilePath -> Text -> IO FilePath
preparedBody dir txid = do
    entries <- readJournal dir
    case [ p
         | e <- entries
         , journalTxId e == txid
         , journalEvent e == "prepared"
         , Just p <- [journalBody e]
         ] of
        [path] -> pure path
        _ -> fail "the journal does not hold exactly one prepared body"

-- ---------------------------------------------------------
-- Writes over recorded inputs
-- ---------------------------------------------------------

-- | The chain evidence a body this suite builds carries.
data BodyEvidence
    = {- | Its inputs are live at the recorded address and its finite
      upper bound the recorded tip has passed: exclusion evidence.
      -}
      PastBound
    | {- | Its inputs are live and its finite upper bound lies beyond
      the recorded tip: the bound is not reached, so no exclusion.
      -}
      FutureBound
    | {- | Its inputs are live and it names no upper bound: it may
      still be included.
      -}
      LiveInputsNoBound
    | {- | It spends inputs a recorded transaction already spent: no
      evidence in either direction.
      -}
      SpentInputsNoBound

-- | Whether the injected submitter's answer ever arrives.
data WriteAnswer = LostAnswer | AnsweredAndConfirmed

{- | One write through the production 'submitBuilt' seam over the
recorded view: build from a live recorded read, sign with a
deterministic test key, save the body, journal @prepared@, and then
either lose the node's answer or hear an acceptance and its
confirmation. Returns your state directory, the journalled
transaction's id, and the saved body read back from disk.
-}
withRecordedWrite
    :: Recorded
    -> BodyEvidence
    -> WriteAnswer
    -> (FilePath -> Text -> ConwayTx -> IO a)
    -> IO a
withRecordedWrite r evidence answer story =
    case recordedCandidates r of
        [] -> fail "the recorded set holds no candidate transaction"
        (producer : _) -> writeWith producer
  where
    writeWith producer =
        withSystemTempDirectory "singular-recovery" $ \dir -> do
            wallet <- storyWallet dir
            let registry = dir </> "registry"
            ctx <- storyContext registry wallet (recordedProvider r) answer
            outcome <-
                try @CommandFailure
                    ( submitBuilt
                        ctx
                        "fold"
                        (const (expecting "state"))
                        ( \v -> do
                            SlotNo tip <- Cage.observedSlot <$> Cage.tip v
                            live <- liveAt v (firstAddress producer)
                            pure
                                ( spendingBody
                                    (inputsFor evidence producer live)
                                    (firstAddress producer)
                                    (upperFor evidence tip)
                                , ()
                                )
                        )
                    )
            txid <- case outcome of
                Left _ -> preparedTxId registry
                Right (signed, _) -> pure (txIdHex (confirmedTx signed))
            (_, saved) <- savedTx registry txid
            story registry txid saved

-- | The inputs a body spends for its evidence.
inputsFor
    :: BodyEvidence -> ConwayTx -> Set.Set TxIn -> [TxIn]
inputsFor = \case
    SpentInputsNoBound ->
        \producer _ -> toList (producer ^. bodyTxL . inputsTxBodyL)
    _ -> \_ live -> take 2 (Set.toAscList live)

-- | The validity upper bound a body carries for its evidence.
upperFor :: BodyEvidence -> Word64 -> StrictMaybe SlotNo
upperFor PastBound tip = SJust (SlotNo tip)
upperFor FutureBound tip = SJust (SlotNo (tip + 1))
upperFor _ _ = SNothing

storyWallet :: FilePath -> IO Wallet
storyWallet dir = do
    let keyPath = dir </> "payment.skey"
    BS.writeFile keyPath (B16.encode (BC.replicate 32 'w'))
    loadWallet 1 keyPath

storyContext
    :: FilePath
    -> Wallet
    -> (Cage.Network, Cage.LedgerProvider NoWitness IO)
    -> WriteAnswer
    -> IO WriteContext
storyContext dir wallet recordedReads answer = do
    let submit = case answer of
            LostAnswer -> const (throwIO (userError "the submission connection was lost"))
            AnsweredAndConfirmed -> pure . Cage.SubmitAccepted . txIdTx . signedTx
    pure
        WriteContext
            { wcDir = dir
            , wcCommand = "insert"
            , wcWallet = Just wallet
            , wcCaller = walletAddr wallet
            , wcCapabilities =
                Capabilities
                    { capReads = recordedReads
                    , capSubmit = submit
                    , capConfirm = \_ -> pure ()
                    , capFacts = pure []
                    , capTrace = pure []
                    }
            , wcTimeout = Just 5
            , wcTracer = nullTracer
            , wcSource = "recorded"
            , wcStaged = Nothing
            }

-- | The transaction the journal's one @prepared@ line names.
preparedTxId :: FilePath -> IO Text
preparedTxId dir = do
    entries <- readJournal dir
    case [journalTxId e | e <- entries, journalEvent e == "prepared"] of
        [txid] -> pure txid
        _ -> fail "the journal does not hold exactly one prepared line"

-- | The transaction a @prepared@ line saved, read back and decoded.
savedTx :: FilePath -> Text -> IO (Maybe JournalEntry, ConwayTx)
savedTx dir txid = do
    entries <- readJournal dir
    case [ e | e <- entries, journalTxId e == txid, journalEvent e == "prepared"
         ] of
        [e] -> case journalBody e of
            Just path -> do
                hexBytes <- BS.readFile path
                bytes <-
                    either
                        (fail . ("the saved body is not hex: " <>))
                        pure
                        (B16.decode (BC.filter (not . isSpace) hexBytes))
                either
                    (fail . ("the saved body does not decode: " <>) . show)
                    (\tx -> pure (Just e, tx))
                    ( decodeFullAnnotator
                        (eraProtVerHigh @ConwayEra)
                        "transaction"
                        decCBOR
                        (BSL.fromStrict bytes)
                    )
            Nothing -> fail "the prepared line names no saved body"
        _ -> fail "the journal does not hold exactly one prepared line"

{- | A body spending inputs back to the recorded address it pays, with
the validity upper bound its evidence calls for.
-}
spendingBody :: [TxIn] -> Addr -> StrictMaybe SlotNo -> ConwayTx
spendingBody spent addr upper =
    mkBasicTx
        ( mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList spent
            & outputsTxBodyL
                .~ StrictSeq.fromList
                    [ mkBasicTxOut addr (MaryValue (Coin 5_000_000) mempty)
                    , mkBasicTxOut addr (MaryValue (Coin 4_000_000) mempty)
                    ]
            & vldtTxBodyL .~ ValidityInterval SNothing upper
        )

-- | A body's validity upper bound, as the production reader takes it.
upperBoundOf :: ConwayTx -> Maybe SlotNo
upperBoundOf tx = case tx ^. bodyTxL . vldtTxBodyL of
    ValidityInterval _ (SJust upper) -> Just upper
    ValidityInterval _ SNothing -> Nothing

-- ---------------------------------------------------------
-- Reading the production result
-- ---------------------------------------------------------

recoveryOf :: Text -> Reconciliation -> Recovery
recoveryOf txid r = case [rec | rec <- rcRecovered r, recTx rec == txid] of
    [one] -> one
    _ -> error "the reconciliation does not report exactly one recovery"

refusalOf :: Reconciliation -> IO CommandFailure
refusalOf r = do
    outcome <- try (refuseUnreconciled r)
    case outcome of
        Left failure -> pure failure
        Right () -> error "an unresolved recovery did not refuse the next write"

outcomeClass :: CommandFailure -> OutcomeClass
outcomeClass (CommandFailure cls _ _) = cls

-- | One field of the unresolved object a refusal carries.
unresolvedField :: CommandFailure -> Text -> Aeson.Value
unresolvedField (CommandFailure _ _ fields) key =
    case lookup "unresolved" fields of
        Just (Aeson.Object o) -> case KeyMap.lookup (Key.fromText key) o of
            Just v -> v
            Nothing -> error "the unresolved object carries no such key"
        _ -> error "the refusal carries no unresolved object"

-- | One field of the production reconciliation receipt.
jsonField :: Aeson.Value -> Text -> Maybe Aeson.Value
jsonField value key = case value of
    Aeson.Object o -> KeyMap.lookup (Key.fromText key) o
    _ -> Nothing

-- ---------------------------------------------------------
-- The synthetic saved-registry supplement (not recorded answers)
-- ---------------------------------------------------------

{- | A saved registry this suite synthesizes from the repository's own
fixture facilities, labelled synthetic wherever it is named. Its
provider is a stub session: a booted registry whose state output and
application holding are live at their addresses, and whose public
history serves the boot and one insert-active fold as one recorded
block. It stands in for a recorded booted registry, which no recorded
fixture set holds; nothing here is a recorded chain answer, and no
ledger ever accepted these transactions.
-}
data Synthetic = Synthetic
    { syntheticDir :: FilePath
    , syntheticSaved :: Saved
    , syntheticView :: Cage.Session NoWitness IO
    , syntheticTxId :: Text
    , syntheticKey :: ByteString
    , syntheticExpectation :: Text
    }

{- | Build, sign, journal and confirm one insert-active fold through the
production 'submitBuilt' seam over the synthetic provider, then run
the story with the fold's history published or withheld.
-}
withSyntheticSavedRegistry :: Bool -> (Synthetic -> IO a) -> IO a
withSyntheticSavedRegistry publishHistory story =
    withSystemTempDirectory "singular-synthetic" $ \dir -> do
        wallet <- storyWallet dir
        historyRef <- newIORef emptyPath
        let cfg = Booking.cfg
            seed =
                either
                    (error . ("synthetic fixture: " <>))
                    id
                    (parseOutRef (T.pack (replicate 64 '7' <> "#0")))
            seedOut =
                mkBasicTxOut (walletAddr wallet) (MaryValue (Coin 10_000_000) mempty)
            tid@(TokenId (AssetName name)) =
                TokenId (AssetName (SBS.toShort (deriveAssetName (txInToRef seed))))
            policy = cagePolicyIdFromCfg cfg
            key = "synthetic-key"
            bootRoot = BS.replicate 32 0
            activeRoot =
                evalState
                    (walkEdge stateTrie key edgeInsertActive >> getRoot stateTrie)
                    emptyMPFInMemoryDB
            stateOutAt root =
                mkBasicTxOut
                    (cageAddrFromCfg cfg Testnet)
                    ( MaryValue
                        (Coin 2_000_000)
                        (MultiAsset (Map.singleton policy (Map.singleton (AssetName name) 1)))
                    )
                    & datumTxOutL
                        .~ mkInlineDatum
                            (toPlcData (StateDatum (bootStateFromCfg cfg (OnChainRoot root))))
            bootStateOut = stateOutAt bootRoot
            foldStateOut = stateOutAt (unRoot activeRoot)
            -- The delivered envelope is the datum the request itself
            -- carries (#419): the fold's receiving output presents
            -- exactly what the request names, inline.
            envelopeData = envelopeToData envelope
            destination = (serialiseAddr (applicationAddr saved), Just envelopeData)
            requestOut =
                mkBasicTxOut
                    (requestAddrFromCfg cfg tid Testnet)
                    (MaryValue (Coin 2_000_000) mempty)
                    & datumTxOutL
                        .~ mkInlineDatum
                            ( mkRequestDatumWith
                                tid
                                (walletAddr wallet)
                                key
                                edgeInsertActive
                                2_000_000
                                0
                                destination
                            )
            boot :: ConwayTx
            boot =
                mkBasicTx
                    ( mkBasicTxBody
                        & inputsTxBodyL .~ Set.singleton seed
                        & outputsTxBodyL
                            .~ StrictSeq.fromList [bootStateOut, requestOut]
                        & mintTxBodyL
                            .~ MultiAsset (Map.singleton policy (Map.singleton (AssetName name) 1))
                    )
                    & witsTxL . rdmrsTxWitsL
                        .~ Redeemers
                            ( Map.singleton
                                (ConwayMinting (AsIx 0))
                                (Data (toPlcData (Minting (txInToRef seed))), ExUnits 0 0)
                            )
            bootId = txIdTx boot
            bootStateIn = TxIn bootId (TxIx 0)
            bootRequestIn = TxIn bootId (TxIx 1)
            -- The fold's id is its body's hash: signing changes no
            -- identifier, so the live references are known before the
            -- signed body exists.
            foldStateIn = TxIn (txIdTx unsigned) (TxIx 0)
            foldHoldingIn = TxIn (txIdTx unsigned) (TxIx 1)
            envelope =
                Envelope
                    { envControl =
                        Control
                            { ctlVersion = envelopeVersion
                            , ctlRegistry =
                                StateAsset
                                    (scriptHashBytes (cfgScriptHash cfg))
                                    (SBS.fromShort name)
                            , ctlActivePolicy = SBS.fromShort (cfgActivePolicy cfg)
                            , ctlKey = key
                            , ctlController = addrKeyHashBytes (walletAddr wallet)
                            , ctlDeposit = 2_000_000
                            }
                    , envPayload = PLC.Constr 0 []
                    }
            holding =
                mkBasicTxOut
                    (applicationAddr saved)
                    ( MaryValue
                        (Coin 2_000_000)
                        ( MultiAsset
                            ( Map.singleton
                                (policyIdFromPin (cfgActivePolicy cfg))
                                (Map.singleton (AssetName (SBS.toShort key)) 1)
                            )
                        )
                    )
                    & datumTxOutL .~ mkInlineDatum (envelopeToData envelope)
            unsigned :: ConwayTx
            unsigned =
                mkBasicTx
                    ( mkBasicTxBody
                        & inputsTxBodyL .~ Set.fromList [bootStateIn, bootRequestIn]
                        & outputsTxBodyL .~ StrictSeq.fromList [foldStateOut, holding]
                    )
                    & witsTxL . rdmrsTxWitsL
                        .~ Redeemers
                            ( Map.singleton
                                (ConwaySpending (AsIx 0))
                                (Data (toPlcData (Modify [Update []])), ExUnits 0 0)
                            )
            saved =
                Saved
                    (dir </> "registry")
                    cfg
                    Booking.codes
                    tid
                    []
                    ApplicationPinNotChecked
            expectation = "active:" <> hexT (envelopeHash envelope)
            serve addr
                | addr == cageAddrFromCfg cfg Testnet =
                    pure [(foldStateIn, foldStateOut)]
                | addr == applicationAddr saved = pure [(foldHoldingIn, holding)]
                | otherwise =
                    fail "the synthetic registry serves no other address"
            serving =
                withTip
                    (Cage.TipObservation (SlotNo 7) (BS.replicate 32 3) 7 0)
                    (withAddressOutputs serve stubSession)
            session =
                serving
                    { Cage.tokenPath = \_ _ -> Right <$> readIORef historyRef
                    , -- the chain holds the fold, asked by its identity alone
                      Cage.inclusion = \ids ->
                        pure $
                            if ids == [txIdTx unsigned]
                                then
                                    Right
                                        ( Evidenced
                                            [ Cage.IncludedAt
                                                (Cage.At (SlotNo 1) (BS.replicate 32 1))
                                                3
                                            ]
                                            Nothing
                                        )
                                else
                                    Left
                                        ( Cage.BackendReadFailure
                                            "inclusion was asked of another identity"
                                        )
                    , Cage.outputs = \case
                        Cage.AtTxIn ref
                            | ref == foldStateIn ->
                                pure
                                    (Right (Evidenced [(ref, foldStateOut)] Nothing))
                        -- The resolver finds the registry's state output by
                        -- the token it holds, not by its address.
                        Cage.HoldingAsset asset
                            | asset == (policy, AssetName name) ->
                                pure
                                    ( Right
                                        ( Evidenced
                                            [(foldStateIn, foldStateOut)]
                                            Nothing
                                        )
                                    )
                        requested -> Cage.outputs serving requested
                    }
            provider = servingSession session
            ctx =
                WriteContext
                    { wcDir = dir </> "registry"
                    , wcCommand = "insert"
                    , wcWallet = Just wallet
                    , wcCaller = walletAddr wallet
                    , wcCapabilities =
                        Capabilities
                            { capReads = provider
                            , capSubmit =
                                pure . Cage.SubmitAccepted . txIdTx . signedTx
                            , capConfirm = \_ -> pure ()
                            , capFacts = pure []
                            , capTrace = pure []
                            }
                    , wcTimeout = Just 5
                    , wcTracer = nullTracer
                    , wcSource = "fixture"
                    , wcStaged = Nothing
                    }
        -- Permanent computed guard over the actual constructed request
        -- and holding: absent or foreign carried datum cannot regress
        -- silently while the replay still succeeds.
        case extractCageDatum requestOut of
            Just (RequestDatum request) -> do
                let carried = snd (requestDestination request)
                    delivered =
                        either
                            (const Nothing)
                            (Just . envelopeToData)
                            (liveEnvelope holding)
                when (carried /= delivered) $
                    fail
                        "the synthetic request does not carry the datum \
                        \its delivered holding presents"
            _ ->
                fail
                    "the synthetic request output carries no request datum"
        (signed, _) <-
            submitBuilt
                ctx
                "fold"
                ( \(key', wanted) -> Expectation (Just key') wanted Nothing Nothing Nothing
                )
                (\_ -> pure (unsigned, (key, expectation)))
        when publishHistory $
            writeIORef
                historyRef
                ( syntheticHistory
                    boot
                    [(seed, seedOut)]
                    [(bootStateIn, bootStateOut), (bootRequestIn, requestOut)]
                    (confirmedTx signed)
                )
        story
            Synthetic
                { syntheticDir = dir </> "registry"
                , syntheticSaved = saved
                , syntheticView = session
                , syntheticTxId = txIdHex (confirmedTx signed)
                , syntheticKey = key
                , syntheticExpectation = expectation
                }

-- | A path with no step: history that answers nothing.
emptyPath :: Cage.TokenPath
emptyPath = Cage.TokenPath Cage.MintReached []

{- | The path of the registry's state token: the boot creates the state and
the request, and the fold spends both.
-}
syntheticHistory
    :: ConwayTx
    -> [(TxIn, TxOut ConwayEra)]
    -> [(TxIn, TxOut ConwayEra)]
    -> ConwayTx
    -> Cage.TokenPath
syntheticHistory boot bootSpent foldSpent signed =
    Cage.TokenPath
        Cage.MintReached
        [record boot bootSpent, record signed foldSpent]
  where
    record tx spent =
        Cage.HistoricalTransaction
            { Cage.historicalId = txIdTx tx
            , Cage.historicalCbor = serialize' (eraProtVerHigh @ConwayEra) tx
            , Cage.historicalTx = tx
            , Cage.spentOutputs = spent
            , Cage.referenceOutputs = []
            , Cage.createdOutputs =
                [ (TxIn (txIdTx tx) (TxIx (fromIntegral index)), out)
                | (index, out) <-
                    zip [0 :: Int ..] (toList (tx ^. bodyTxL . outputsTxBodyL))
                ]
            , Cage.scriptValid = True
            }

syntheticRows :: Spec
syntheticRows =
    describe
        "a synthetic saved-registry reconciliation (not recorded answers)"
        $ do
            it "observes the keyed after-state through replayed public history" $
                withSyntheticSavedRegistry True $ \s -> do
                    entries <- readJournal (syntheticDir s)
                    case [e | e <- entries, journalEvent e == "prepared"] of
                        [prepared] -> do
                            journalKey prepared `shouldBe` Just (hexT (syntheticKey s))
                            journalExpect prepared `shouldBe` Just (syntheticExpectation s)
                        _ -> fail "the synthetic journal holds no single prepared line"
                    journalBefore <- journalBytes (syntheticDir s)
                    bodyBefore <- case [journalBody e | e <- entries, journalEvent e == "prepared"] of
                        [Just path] -> BS.readFile path
                        _ -> fail "the prepared line names no saved body"
                    result <-
                        reconcile
                            openDatumApplication
                            "inspect"
                            (syntheticDir s)
                            (syntheticSaved s)
                            (syntheticView s)
                    rcObserved result `shouldBe` [syntheticTxId s]
                    recIncluded (recoveryOf (syntheticTxId s) result) `shouldBe` True
                    eventsOf (syntheticTxId s) (syntheticDir s)
                        `shouldReturn` ["prepared", "submitted", "confirmed", "observed"]
                    journalAfter <- journalBytes (syntheticDir s)
                    BS.isPrefixOf journalBefore journalAfter `shouldBe` True
                    entriesAfter <- readJournal (syntheticDir s)
                    case [journalBody e | e <- entriesAfter, journalEvent e == "prepared"] of
                        [Just path] -> BS.readFile path `shouldReturn` bodyBefore
                        _ -> fail "the prepared line names no saved body"
                    jsonField (reconciledJson result) "observed"
                        `shouldBe` Just (Aeson.toJSON [syntheticTxId s])
                    refuseUnreconciled result -- settled: writing proceeds
            it "refuses without history rather than serving an unreplayed trie" $
                withSyntheticSavedRegistry False $ \s -> do
                    journalBefore <- journalBytes (syntheticDir s)
                    outcome <-
                        try @CommandFailure
                            ( reconcile
                                openDatumApplication
                                "inspect"
                                (syntheticDir s)
                                (syntheticSaved s)
                                (syntheticView s)
                            )
                    case outcome of
                        Right _ -> expectationFailure "an unreplayed trie reconciled"
                        Left failure -> do
                            outcomeClass failure `shouldBe` StaleState
                            fieldsOf failure "trieRefusal" `shouldSatisfy` isJust
                            journalBytes (syntheticDir s) `shouldReturn` journalBefore
                            eventsOf (syntheticTxId s) (syntheticDir s)
                                `shouldReturn` ["prepared", "submitted", "confirmed"]
            it "observes a fold of three transitions once, naming every key" $
                withSystemTempDirectory "singular-fold-observe" $ \dir -> do
                    wallet <- storyWallet dir
                    let addr = walletAddr wallet
                        out0 = foldStateOutput addr foldTestRoot
                        ref = (foldSeedRef, out0)
                        prepared =
                            foldPrepared
                                "fold-tx-three"
                                "fold-rb0"
                                ( ( "fold-req-1"
                                  , hexT foldKeyA
                                  , edgeInsertActive
                                  , "active:" <> hexT foldHashA
                                  , "fold-rmid1"
                                  )
                                    :| [
                                           ( "fold-req-2"
                                           , hexT foldKeyB
                                           , edgeUpdateTerminal
                                           , "terminal"
                                           , "fold-rmid2"
                                           )
                                       ,
                                           ( "fold-req-3"
                                           , hexT foldKeyC
                                           , edgeInsertActive
                                           , "active:" <> hexT foldHashB
                                           , hexT foldTestRoot
                                           )
                                       ]
                                )
                        reader key
                            | key == foldKeyA =
                                pure (Right Active, Right (ref, foldHolding foldKeyA foldHashA))
                            | key == foldKeyB =
                                pure (Right Terminal, Left "no holding of it is live")
                            | key == foldKeyC =
                                pure (Right Active, Right (ref, foldHolding foldKeyC foldHashB))
                            | otherwise = pure (Right Unknown, Left "unknown key")
                    verdicts <- observeVerdicts "inspect" prepared out0 (Just reader)
                    length verdicts `shouldBe` 4
                    let details = Either.rights verdicts
                    length details `shouldBe` 4
                    forM_ [foldKeyA, foldKeyB, foldKeyC] $ \k ->
                        any (T.isInfixOf (hexT k)) details `shouldBe` True
                    observed <-
                        observe "inspect" dir (Just reader) [foldRecovery prepared out0]
                    observed `shouldBe` ["fold-tx-three"]
                    eventsOf "fold-tx-three" dir `shouldReturn` ["observed"]
                    entries <- readJournal dir
                    case entries of
                        [line] -> journalTransitions line `shouldBe` Nothing
                        _ ->
                            expectationFailure "the fold was not journalled observed exactly once"
            it
                "leaves a fold unobserved when any key misses its leaf, naming that key"
                $ withSystemTempDirectory "singular-fold-miss"
                $ \dir -> do
                    wallet <- storyWallet dir
                    let addr = walletAddr wallet
                        out0 = foldStateOutput addr foldTestRoot
                        ref = (foldSeedRef, out0)
                        prepared =
                            foldPrepared
                                "fold-tx-miss"
                                "fold-rb0"
                                ( ( "fold-req-1"
                                  , hexT foldKeyA
                                  , edgeInsertActive
                                  , "active:" <> hexT foldHashA
                                  , "fold-rmid1"
                                  )
                                    :| [
                                           ( "fold-req-2"
                                           , hexT foldKeyB
                                           , edgeUpdateTerminal
                                           , "terminal"
                                           , "fold-rmid2"
                                           )
                                       ,
                                           ( "fold-req-3"
                                           , hexT foldKeyC
                                           , edgeInsertActive
                                           , "active:" <> hexT foldHashB
                                           , hexT foldTestRoot
                                           )
                                       ]
                                )
                        healthy key
                            | key == foldKeyA =
                                (Right Active, Right (ref, foldHolding foldKeyA foldHashA))
                            | key == foldKeyB = (Right Terminal, Left "no holding of it is live")
                            | key == foldKeyC =
                                (Right Active, Right (ref, foldHolding foldKeyC foldHashB))
                            | otherwise = (Right Unknown, Left "unknown key")
                        cases =
                            [
                                ( foldKeyA
                                , \k ->
                                    pure
                                        ( if k == foldKeyA
                                            then (Right Terminal, Left "no holding")
                                            else healthy k
                                        )
                                )
                            ,
                                ( foldKeyB
                                , \k ->
                                    pure
                                        ( if k == foldKeyB
                                            then (Right Active, Right (ref, foldHolding foldKeyB foldHashB))
                                            else healthy k
                                        )
                                )
                            ,
                                ( foldKeyC
                                , \k ->
                                    pure
                                        (if k == foldKeyC then (Right Active, Left "no holding") else healthy k)
                                )
                            ,
                                ( foldKeyC
                                , \k ->
                                    pure
                                        ( if k == foldKeyC
                                            then (Right Active, Right (ref, foldHolding foldKeyC foldHashA))
                                            else healthy k
                                        )
                                )
                            ]
                    forM_ cases $ \(badKey, reader) -> do
                        verdicts <- observeVerdicts "inspect" prepared out0 (Just reader)
                        observe "inspect" dir (Just reader) [foldRecovery prepared out0]
                            `shouldReturn` []
                        let lefts = Either.lefts verdicts
                        lefts `shouldSatisfy` (not . null)
                        any (T.isInfixOf (hexT badKey)) lefts `shouldBe` True
            it
                "leaves a fold unobserved when the state output carries another root"
                $ withSystemTempDirectory "singular-fold-root"
                $ \dir -> do
                    wallet <- storyWallet dir
                    let addr = walletAddr wallet
                        out0 = foldStateOutput addr foldTestRoot
                        ref = (foldSeedRef, out0)
                        prepared =
                            foldPrepared
                                "fold-tx-root"
                                "fold-rb0"
                                ( ( "fold-req-1"
                                  , hexT foldKeyA
                                  , edgeInsertActive
                                  , "active:" <> hexT foldHashA
                                  , "fold-rmid1"
                                  )
                                    :| [
                                           ( "fold-req-2"
                                           , hexT foldKeyB
                                           , edgeUpdateTerminal
                                           , "terminal"
                                           , "fold-other-root"
                                           )
                                       ]
                                )
                        reader key
                            | key == foldKeyA =
                                pure (Right Active, Right (ref, foldHolding foldKeyA foldHashA))
                            | key == foldKeyB =
                                pure (Right Terminal, Left "no holding of it is live")
                            | otherwise = pure (Right Unknown, Left "unknown key")
                    verdicts <- observeVerdicts "inspect" prepared out0 (Just reader)
                    observe "inspect" dir (Just reader) [foldRecovery prepared out0]
                        `shouldReturn` []
                    let lefts = Either.lefts verdicts
                    length lefts `shouldBe` 1
                    any (T.isInfixOf "fold-other-root") lefts `shouldBe` True
            it "reads a key moved twice against its last transition only" $
                withSystemTempDirectory "singular-fold-twice" $ \dir -> do
                    wallet <- storyWallet dir
                    let addr = walletAddr wallet
                        out0 = foldStateOutput addr foldTestRoot
                        prepared =
                            foldPrepared
                                "fold-tx-twice"
                                "fold-rb0"
                                ( ( "fold-req-1"
                                  , hexT foldKeyD
                                  , edgeInsertActive
                                  , "active:" <> hexT foldHashA
                                  , "fold-rmid"
                                  )
                                    :| [
                                           ( "fold-req-2"
                                           , hexT foldKeyD
                                           , edgeUpdateTerminal
                                           , "terminal"
                                           , hexT foldTestRoot
                                           )
                                       ]
                                )
                        reader _ = pure (Right Terminal, Left "no holding of it is live")
                    verdicts <- observeVerdicts "inspect" prepared out0 (Just reader)
                    length verdicts `shouldBe` 2
                    (Either.lefts verdicts :: [Text]) `shouldBe` []
                    observed <-
                        observe "inspect" dir (Just reader) [foldRecovery prepared out0]
                    observed `shouldBe` ["fold-tx-twice"]
            it "observes a line written before the list as a batch of one" $
                withSystemTempDirectory "singular-fold-early" $ \dir -> do
                    wallet <- storyWallet dir
                    let addr = walletAddr wallet
                        out0 = foldStateOutput addr foldTestRoot
                        prepared =
                            (recoveryBase "fold-tx-early")
                                { journalEvent = "prepared"
                                , journalDetail = Just "a line written before the transition list"
                                , journalKey = Just (hexT foldKeyA)
                                , journalExpect = Just ("active:" <> hexT foldHashA)
                                , journalEdge = Just edgeInsertActive
                                , journalRootBefore = Just "fold-rb0"
                                , journalRootAfter = Just (hexT foldTestRoot)
                                }
                        reader _ =
                            pure
                                ( Right Active
                                , Right ((foldSeedRef, out0), foldHolding foldKeyA foldHashA)
                                )
                    verdicts <- observeVerdicts "inspect" prepared out0 (Just reader)
                    length verdicts `shouldBe` 2
                    observed <-
                        observe "inspect" dir (Just reader) [foldRecovery prepared out0]
                    observed `shouldBe` ["fold-tx-early"]
            it "leaves a fold unobserved when its scalars disagree with its list" $
                withSystemTempDirectory "singular-fold-disagree" $ \dir -> do
                    wallet <- storyWallet dir
                    let addr = walletAddr wallet
                        out0 = foldStateOutput addr foldTestRoot
                        ref = (foldSeedRef, out0)
                        healthy =
                            foldPrepared
                                "fold-tx-disagree"
                                "fold-rb0"
                                ( ( "fold-req-1"
                                  , hexT foldKeyA
                                  , edgeInsertActive
                                  , "active:" <> hexT foldHashA
                                  , "fold-rmid"
                                  )
                                    :| [
                                           ( "fold-req-2"
                                           , hexT foldKeyB
                                           , edgeUpdateTerminal
                                           , "terminal"
                                           , hexT foldTestRoot
                                           )
                                       ]
                                )
                        reader key
                            | key == foldKeyA =
                                pure (Right Active, Right (ref, foldHolding foldKeyA foldHashA))
                            | key == foldKeyB =
                                pure (Right Terminal, Left "no holding of it is live")
                            | otherwise = pure (Right Unknown, Left "unknown key")
                        alterations =
                            [ healthy{journalKey = Just (hexT foldKeyC)}
                            , healthy{journalExpect = Just "terminal"}
                            , healthy{journalEdge = Just edgeUpdateTerminal}
                            , healthy{journalRootBefore = Just "fold-other"}
                            , healthy{journalRootAfter = Just "fold-other"}
                            ]
                    forM_ alterations $ \bad -> do
                        verdicts <- observeVerdicts "inspect" bad out0 (Just reader)
                        length verdicts `shouldBe` 1
                        case verdicts of
                            [Left d] -> T.isInfixOf "disagree" d `shouldBe` True
                            _ ->
                                expectationFailure
                                    "a disagreeing line gave no single disagreeing verdict"
                        observe "inspect" dir (Just reader) [foldRecovery bad out0]
                            `shouldReturn` []
            it
                "rolls a two-request fold back to both requests, its first root before and no list"
                $ withSystemTempDirectory "singular-fold-rollback"
                $ \dir -> do
                    wallet <- storyWallet dir
                    let addr = walletAddr wallet
                        seedIn =
                            either
                                (error "fold test: bad seed 0")
                                id
                                (parseOutRef (T.pack (replicate 64 '7' <> "#0")))
                        seedIn2 =
                            either
                                (error "fold test: bad seed 1")
                                id
                                (parseOutRef (T.pack (replicate 64 '7' <> "#1")))
                        body =
                            mkBasicTx
                                ( mkBasicTxBody
                                    & inputsTxBodyL .~ Set.fromList [seedIn, seedIn2]
                                    & outputsTxBodyL
                                        .~ StrictSeq.fromList
                                            [ mkBasicTxOut addr (MaryValue (Coin 3_000_000) mempty)
                                            , mkBasicTxOut addr (MaryValue (Coin 2_000_000) mempty)
                                            ]
                                )
                        raw = serialize' (eraProtVerHigh @ConwayEra) body
                        txid = txIdHex body
                        bodyPath = bodiesDir dir </> T.unpack txid <> ".cbor.hex"
                        ts =
                            chainTransitions
                                "g-rb0"
                                ( ( "g-req-1"
                                  , hexT "g-key-one"
                                  , edgeInsertActive
                                  , "active:" <> hexT foldHashA
                                  , "g-rmid"
                                  )
                                    :| [ ("g-req-2", hexT "g-key-two", edgeUpdateTerminal, "terminal", "g-ra")
                                       ]
                                )
                        (sk, se, sedge, srb, sra) = foldExpectationScalars ts
                    createDirectoryIfMissing True (bodiesDir dir)
                    durableWrite bodyPath (B16.encode raw)
                    appendJournal
                        dir
                        (recoveryBase txid)
                            { journalEvent = "prepared"
                            , journalDetail =
                                Just "a fold of two requests, interrupted after confirmation"
                            , journalInputs = Just (map txInText [seedIn, seedIn2])
                            , journalBody = Just bodyPath
                            , journalBodyHash =
                                Just (hexT (hashToBytes (hashWith @Blake2b_256 id raw)))
                            , journalNetwork = Just 1
                            , journalEra = Just "Conway"
                            , journalKey = Just sk
                            , journalExpect = Just se
                            , journalEdge = Just sedge
                            , journalRootBefore = Just srb
                            , journalRootAfter = Just sra
                            , journalTransitions = Just (toList ts)
                            }
                    let view =
                            withTip
                                (Cage.TipObservation (SlotNo 7) (BS.replicate 32 3) 7 0)
                                stubSession
                        out0In = TxIn (txIdTx body) (TxIx 0)
                    out0 <- case toList (body ^. bodyTxL . outputsTxBodyL) of
                        (o : _) -> pure o
                        [] -> fail "the fold body has no output"
                    let onlyThese refs ref =
                            pure (if ref `elem` refs then Just out0 else Nothing)
                    let has = answering True body (onlyThese [out0In]) view
                    included <- recoverInclusion "inspect" dir has =<< sighted dir has
                    case [r | r <- included, recTx r == txid] of
                        [r] -> recIncluded r `shouldBe` True
                        _ ->
                            expectationFailure
                                "the interrupted fold was not recovered exactly once"
                    eventsOf txid dir `shouldReturn` ["prepared", "confirmed"]
                    entries <- readJournal dir
                    case [e | e <- entries, journalEvent e == "confirmed"] of
                        [confirmed] -> journalTransitions confirmed `shouldBe` Nothing
                        _ -> expectationFailure "the journal holds no single confirmed line"
                    rolled <-
                        rollBack "inspect" dir
                            =<< sighted
                                dir
                                (answering False body (onlyThese [seedIn, seedIn2]) view)
                    rolled `shouldBe` [txid]
                    eventsOf txid dir
                        `shouldReturn` ["prepared", "confirmed", "rolled-back"]
                    entriesAfter <- readJournal dir
                    case [e | e <- entriesAfter, journalEvent e == "rolled-back"] of
                        [line] -> do
                            journalRootBefore line `shouldBe` Just "g-rb0"
                            journalTransitions line `shouldBe` Nothing
                            case journalDetail line of
                                Just detail -> T.isInfixOf "2 request(s)" detail `shouldBe` True
                                Nothing -> expectationFailure "the rolled-back line carries no detail"
                            journalInputs line
                                `shouldBe` Just (map txInText (Set.toAscList (Set.fromList [seedIn, seedIn2])))
                        _ -> expectationFailure "the journal holds no single rolled-back line"
  where
    fieldsOf (CommandFailure _ _ fields) key = lookup key fields

-- ---------------------------------------------------------
-- Folds of several transitions, journalled for observation
-- ---------------------------------------------------------
--
-- These fixtures are synthetic: keys, envelope hashes and roots are fixed
-- bytes, while the state output carries a real state datum built and read
-- through the production constructors, so the root comparison is genuine.
-- Nothing here touches the recorded preprod fixture set.

-- | The root the fixture state outputs carry.
foldTestRoot :: ByteString
foldTestRoot = BS.replicate 32 33

foldKeyA, foldKeyB, foldKeyC, foldKeyD :: ByteString
foldKeyA = "fold-key-a"
foldKeyB = "fold-key-b"
foldKeyC = "fold-key-c"
foldKeyD = "fold-key-twice"

foldHashA, foldHashB :: ByteString
foldHashA = BS.replicate 32 11
foldHashB = BS.replicate 32 22

{- | One spent reference the key-reader fixtures point at; only the leaf
and the holding beside it are ever read.
-}
foldSeedRef :: TxIn
foldSeedRef =
    either
        (error "fold test: bad seed reference")
        id
        (parseOutRef (T.pack (replicate 64 '7' <> "#0")))

{- | A registry state output carrying the given root, through the
production datum constructors.
-}
foldStateOutput :: Addr -> ByteString -> TxOut ConwayEra
foldStateOutput addr root =
    mkBasicTxOut addr (MaryValue (Coin 2_000_000) mempty)
        & datumTxOutL
            .~ mkInlineDatum
                ( toPlcData
                    (StateDatum (bootStateFromCfg Booking.cfg (OnChainRoot root)))
                )

{- | A holding fixture carrying the given envelope hash for the given key.
Only the hash is ever compared; the datum shape is fixed.
-}
foldHolding :: ByteString -> ByteString -> DecodedHolding
foldHolding key hash =
    DecodedHolding
        { dhDatumData = PLC.Constr 0 []
        , dhDatumCbor = BS.empty
        , dhDatumHash = hash
        , dhKey = key
        , dhDeposit = 0
        , dhController = BS.empty
        , dhPayload = PLC.Constr 0 []
        , dhDatumJson = Aeson.Null
        }

{- | A fold's @prepared@ line over the given transitions, with the scalars
the writer derives from them.
-}
foldPrepared
    :: Text
    -> Text
    -> NonEmpty (Text, Text, Integer, Text, Text)
    -> JournalEntry
foldPrepared txid rootBefore tuples =
    let ts = chainTransitions rootBefore tuples
        (key, expect, edge, rb, ra) = foldExpectationScalars ts
    in  (recoveryBase txid)
            { journalEvent = "prepared"
            , journalDetail =
                Just "a fold of several requests, journalled for observation"
            , journalKey = Just key
            , journalExpect = Just expect
            , journalEdge = Just edge
            , journalRootBefore = Just rb
            , journalRootAfter = Just ra
            , journalTransitions = Just (toList ts)
            }

{- | An included recovery over a crafted prepared line and first output,
as `recoverInclusion` reports one: the next command would observe it.
-}
foldRecovery :: JournalEntry -> TxOut ConwayEra -> Recovery
foldRecovery prepared out0 =
    Recovery
        { recTx = journalTxId prepared
        , recStep = journalStep prepared
        , recIncluded = True
        , recUnshown = False
        , recExcluded = False
        , recNote = ""
        , recPrepared = Just prepared
        , recFirstOutput = Just out0
        , recBody = Nothing
        , recLast = prepared
        }
