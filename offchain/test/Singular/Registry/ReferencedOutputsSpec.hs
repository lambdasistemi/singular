{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.ReferencedOutputsSpec
Description : Reading several output references at once, live and missing
License     : Apache-2.0

An application asks a session once for every reference of a deployment and
gets back the live outputs and the name of every missing reference. Every
expectation here is computed from the chain model in this file or from the
session's own exact read in the same session, never from the module under
test:

* the shape of an answer is judged from the asked references alone;
* a reference's answer is compared with @outputs (AtTxIn r)@ of the same
  session;
* the chained view's answer is compared with the staged transactions the
  model applies itself;
* the adapter is exercised over the chain as a haskell-lockness provider,
  which keeps every outputs query it is asked.

Each wrapper that rewrites a session's exact read is exercised through the
same assertions, so a wrapper that leaves the batch read pointing at the
unwrapped session fails the agreement assertion.
-}
module Singular.Registry.ReferencedOutputsSpec (spec) where

import Cardano.Crypto.Hash.Class (hashFromBytes, hashToBytes)
import Cardano.Ledger.Address (serialiseAddr)
import Cardano.Ledger.Api.PParams (emptyPParams)
import Cardano.Ledger.Api.Tx (bodyTxL, mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( feeTxBodyL
    , inputsTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( Datum (..)
    , TxOut
    , addrTxOutL
    , datumTxOutL
    , mkBasicTxOut
    , valueTxOutL
    )
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.BaseTypes qualified as Base
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Hashes
    ( ScriptHash (..)
    , extractHash
    , unsafeMakeSafeHash
    )
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (forM, forM_)
import Control.Tracer (Tracer (..))
import Data.Aeson (Value (..))
import Data.ByteString qualified as BS
import Data.Foldable (toList)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (sort, sortOn)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe, isNothing)
import Data.Sequence.Strict qualified as Seq
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Word (Word16, Word8)
import Lens.Micro ((&), (.~), (^.))
import Test.Hspec
import Test.QuickCheck
    ( Gen
    , Property
    , counterexample
    , elements
    , forAll
    , ioProperty
    , listOf1
    , quickCheckWithResult
    , stdArgs
    , (.&&.)
    , (===)
    )
import Test.QuickCheck qualified as QC

import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Provider qualified as P
import Lockness.Submit (Submitter (..))
import Singular.Provider.Lockness (locknessLedgerProvider)
import Singular.Registry.ChainedView
    ( StagedTransaction (..)
    , chainedSession
    )
import Singular.Registry.Evidence
    ( Evidenced (..)
    , NoWitness
    , SessionId (..)
    , unverifiedVerifier
    )
import Singular.Registry.Ledger (Addr, ConwayEra)
import Singular.Registry.LedgerProvider
import Singular.Registry.Lifecycle (fundingView)
import Singular.Registry.NetworkTimeSpec (loadNetworkFixture)
import Singular.Registry.ProviderTrace (tracedLedgerProvider)
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , advanceChain
    , newRawChain
    , rawChainProvider
    )
import Singular.Registry.SessionEvidence
    ( FactRecord (..)
    , observeSession
    )
import Singular.Registry.SessionIO qualified as Services
import Singular.Registry.StubSession
    ( referencedFromExactReads
    , servingSessionWithId
    , stubSession
    , withAddressOutputs
    , withResolvedOutputs
    )
import Singular.Registry.SyntheticTime (syntheticTime)
import Singular.Registry.TimeSource (TimeSource (..))
import Singular.Registry.Trace
    ( ErrorClass (..)
    , Query (..)
    , QueryEnd (..)
    , ReadEvent (..)
    )
import Singular.Registry.TxBuilder.Internal (addrFromKeyHashBytes)
import Singular.Testing.Transactions (txIdOfByte)

spec :: Spec
spec = describe "reading several output references at once" $ do
    shapeSpec
    agreementSpec
    failureSpec
    endpointSpec
    chainedSpec
    wrapperSpec
    worldSpec
    batchingSpec
    releaseSpec

-- ---------------------------------------------------------------------
-- The chain model
-- ---------------------------------------------------------------------

{- | Transactions with several outputs each, and the references among them
that are spent. A reference is live when its transaction is known, its
index is one of the transaction's outputs and it is not spent.
-}
data Chain = Chain
    { chainTxs :: [ConwayTx]
    , chainSpent :: Set TxIn
    }

addrOne, addrTwo :: Addr
addrOne = addrFromKeyHashBytes Base.Testnet (BS.replicate 28 0x11)
addrTwo = addrFromKeyHashBytes Base.Testnet (BS.replicate 28 0x22)
scriptHashOfByte :: Word8 -> ScriptHash
scriptHashOfByte byte =
    ScriptHash . fromMaybe (error "scriptHashOfByte") $
        hashFromBytes (BS.replicate 28 byte)

tickets :: Integer -> MultiAsset
tickets 0 = MultiAsset Map.empty
tickets quantity =
    MultiAsset
        ( Map.singleton
            (PolicyID (scriptHashOfByte 0x33))
            (Map.singleton (AssetName "ticket") quantity)
        )

{- | An output at an address with lovelace, some tickets, and a datum hash
when one is named.
-}
mkOutput
    :: Addr -> Integer -> Integer -> Maybe Word8 -> TxOut ConwayEra
mkOutput address lovelace quantity datum =
    mkBasicTxOut address (MaryValue (Coin lovelace) (tickets quantity))
        & datumTxOutL
            .~ maybe
                NoDatum
                (DatumHash . unsafeMakeSafeHash . hashOfByte)
                datum
  where
    hashOfByte byte =
        fromMaybe (error "hashOfByte") (hashFromBytes (BS.replicate 32 byte))

transaction :: Integer -> [TxOut ConwayEra] -> ConwayTx
transaction salt outs =
    mkBasicTx
        ( mkBasicTxBody
            & outputsTxBodyL .~ Seq.fromList outs
            & feeTxBodyL .~ Coin salt
        )

reference :: ConwayTx -> Word16 -> TxIn
reference tx index = TxIn (txIdTx tx) (TxIx index)

outputsOf :: ConwayTx -> [(TxIn, TxOut ConwayEra)]
outputsOf tx =
    zipWith
        (\index out -> (reference tx index, out))
        [0 ..]
        (toList (tx ^. bodyTxL . outputsTxBodyL))

outputAt :: ConwayTx -> Word16 -> TxOut ConwayEra
outputAt tx index =
    fromMaybe
        (error "outputAt")
        (lookup (reference tx index) (outputsOf tx))

txA, txB, txC :: ConwayTx
txA =
    transaction
        1
        [ mkOutput addrOne 5_000_000 2 Nothing
        , mkOutput addrTwo 6_000_000 0 Nothing
        , mkOutput addrOne 7_000_000 0 (Just 0xA1)
        , mkOutput addrTwo 8_000_000 1 Nothing
        ]
txB =
    transaction
        2
        [ mkOutput addrOne 9_000_000 0 Nothing
        , mkOutput addrTwo 10_000_000 3 Nothing
        , mkOutput addrOne 11_000_000 0 (Just 0xB2)
        ]
txC =
    transaction
        3
        [ mkOutput addrTwo 12_000_000 0 Nothing
        , mkOutput addrOne 13_000_000 1 Nothing
        ]

chain :: Chain
chain =
    Chain
        [txA, txB, txC]
        (Set.fromList [reference txA 1, reference txB 0, reference txC 1])

-- | The output of a reference live on the chain, as the model states it.
modelLive :: Chain -> TxIn -> Maybe (TxOut ConwayEra)
modelLive world r
    | Set.member r (chainSpent world) = Nothing
    | otherwise = lookup r (concatMap outputsOf (chainTxs world))

liveRefs, spentRefs, unknownRefs, beyondRefs, pool :: [TxIn]
liveRefs =
    [ reference txA 0
    , reference txA 2
    , reference txA 3
    , reference txB 1
    , reference txB 2
    , reference txC 0
    ]
spentRefs = [reference txA 1, reference txB 0, reference txC 1]
unknownRefs =
    [TxIn (txIdOfByte 0xE1) (TxIx 0), TxIn (txIdOfByte 0xE2) (TxIx 3)]
beyondRefs = [reference txA 9, reference txB 7]
pool = liveRefs <> spentRefs <> unknownRefs <> beyondRefs

-- | What the chain model answers for these references.
modelAnswer :: Chain -> [TxIn] -> ReferencedOutputs
modelAnswer world asked =
    ReferencedOutputs
        { liveOutputs =
            sortOn fst [(r, out) | r <- distinct, Just out <- [modelLive world r]]
        , missingReferences =
            sort [r | r <- distinct, Nothing <- [modelLive world r]]
        }
  where
    distinct = Set.toAscList (Set.fromList asked)

-- | Several asks over some references: any order, repeats allowed.
genAsk :: [TxIn] -> Gen (NonEmpty TxIn)
genAsk from = NE.fromList <$> listOf1 (elements from)

-- ---------------------------------------------------------------------
-- The asserted contract
-- ---------------------------------------------------------------------

{- | One answer for every asked reference, judged from the ask alone: every
distinct asked reference once, live or missing and never both, nothing
unasked, both lists strictly ascending.
-}
oneAnswerEach :: NonEmpty TxIn -> ReferencedOutputs -> Property
oneAnswerEach ask answer =
    counterexample
        ("ask " <> show (NE.toList ask) <> " answered " <> show answer)
        ( strictlyAscending liveKeys
            .&&. strictlyAscending missing
            .&&. (Set.intersection liveSet missingSet === Set.empty)
            .&&. (liveSet <> missingSet === Set.fromList (NE.toList ask))
        )
  where
    liveKeys = map fst (liveOutputs answer)
    missing = missingReferences answer
    liveSet = Set.fromList liveKeys
    missingSet = Set.fromList missing
    strictlyAscending xs = and (zipWith (<) xs (drop 1 xs)) === True

{- | The session's batch read equals the answer assembled from its own exact
reads, and has the asked shape when it answers. A refusal equal to
the exact read's is the agreement; it has no shape to check.
-}
agreesWithExactRead
    :: Session NoWitness IO -> NonEmpty TxIn -> IO Property
agreesWithExactRead session ask = do
    batch <- referencedOutputs session ask
    oracle <- referencedFromExactReads (outputs session) ask
    pure
        $ counterexample
            "the batch read against the exact reads of the same session"
        $ (fmap value batch === fmap value oracle)
            .&&. either
                (const (QC.property True))
                (oneAnswerEach ask . value)
                batch

-- | Whether a property holds, without reporting it.
holds :: Property -> IO Bool
holds property' = do
    result <- quickCheckWithResult stdArgs{QC.chatty = False} property'
    pure $ case result of
        QC.Success{} -> True
        _ -> False

{- | A world holds one reference live and lacks another: the batch read equals
the answer assembled from the exact reads of the same session, and splits the
two as the world holds them (so the agreement is not an agreement on nothing).
-}
agreesOnHeldAndAbsent
    :: Session NoWitness IO -> TxIn -> TxIn -> Expectation
agreesOnHeldAndAbsent session held absent = do
    let ask = held NE.:| [absent]
    exact <- referencedFromExactReads (outputs session) ask
    batch <- referencedOutputs session ask
    fmap (map fst . liveOutputs . value) exact `shouldBe` Right [held]
    fmap (missingReferences . value) exact `shouldBe` Right [absent]
    fmap value batch `shouldBe` fmap value exact

-- | Run a property and report its failure by name.
runProperty :: Property -> Expectation
runProperty property' = do
    result <- quickCheckWithResult stdArgs{QC.chatty = False} property'
    case result of
        QC.Success{} -> pure ()
        _ -> expectationFailure (QC.output result)

-- ---------------------------------------------------------------------
-- The chain as a haskell-lockness provider, every outputs query kept
-- ---------------------------------------------------------------------

-- | How a provider misbehaves when it is asked for outputs.
data Damage
    = -- | it refuses the query
      Down
    | -- | it answers no output
      Omits
    | -- | it answers every output one lovelace richer
      Alters
    deriving stock (Eq, Show, Enum, Bounded)

data Fault
    = Healthy
    | Damaged Damage
    | -- | the transaction's first output is answered twice, differing
      Repeats TxId
    deriving stock (Show)

{- | The chain as a provider of outputs. It answers its profile and outputs
queries; a test that needs anything else fails.
-}
chainProvider
    :: Fault -> Chain -> IORef [O.OutputQuery] -> P.Provider
chainProvider fault world asked =
    P.Provider
        { P.providerOutputs = \(O.OutputsRequest network at query) -> do
            modifyIORef' asked (<> [query])
            pure $ case fault of
                Damaged Down ->
                    Left
                        ( O.RefuseUnavailable
                            (O.UnavailableRefusal "the service is down")
                        )
                _ ->
                    Right
                        ( O.OperationAnswer
                            network
                            at
                            (answered query)
                            Nothing
                        )
        , P.providerProfile = \(O.ProfileRequest network) ->
            pure . Right $
                O.OperationAnswer
                    network
                    O.AtTip
                    (O.CapabilityProfile False [] False)
                    ()
        , P.providerProtocolParameters = unasked
        , P.providerNetworkTime = unasked
        , P.providerScriptRegistered = unasked
        , P.providerMintRecord = unasked
        , P.providerHistory = unasked
        , P.providerInclusion = unasked
        , P.providerTransactions = unasked
        , P.providerLineage = unasked
        , P.providerTip = unasked
        , P.providerServedNetwork = unasked
        , P.providerPoints = unasked
        }
  where
    unasked :: request -> IO answer
    unasked _ = fail "a read of outputs asked for something else"
    live =
        [ pair
        | tx <- chainTxs world
        , pair@(r, _) <- outputsOf tx
        , not (Set.member r (chainSpent world))
        ]
    answered query = case fault of
        Damaged Omits -> []
        Damaged Alters -> map (entry . fmap richer) (selected query)
        Repeats key ->
            map entry (selected query)
                <> [ entry
                        (r, mkOutput addrOne 1_234_567 0 Nothing)
                   | (r@(TxIn k (TxIx 0)), _) <- selected query
                   , k == key
                   ]
        _ -> map entry (selected query)
    selected = \case
        O.QueryInput wanted ->
            [pair | pair@(r, _) <- live, inputOf r == wanted]
        O.QueryAddress (O.Address bytes) ->
            [ pair
            | pair@(_, out) <- live
            , serialiseAddr (out ^. addrTxOutL) == bytes
            ]
        O.QueryAnyOf queries -> concatMap selected (NE.toList queries)
        other -> error ("no such query in these tests: " <> show other)
    richer out = case out ^. valueTxOutL of
        MaryValue (Coin lovelace) assets ->
            out & valueTxOutL .~ MaryValue (Coin (lovelace + 1)) assets
    entry (r, out) =
        O.OutputEntry
            (inputOf r)
            (O.Output (serialize' (eraProtVerHigh @ConwayEra) out))

-- | A reference as the provider's queries and answers name it.
inputOf :: TxIn -> O.TxInput
inputOf (TxIn (TxId key) (TxIx index)) =
    O.TxInput
        (O.TxId (hashToBytes (extractHash key)))
        (fromIntegral index)

{- | A session of the adapter over the chain, handed to the action, with the
outputs queries the provider was asked by the time the action returned.
-}
withChain
    :: Fault
    -> (Session NoWitness IO -> IO a)
    -> IO (a, [O.OutputQuery])
withChain fault use = do
    asked <- newIORef []
    provider <- overChain fault asked
    result <-
        acquire provider (Latest (Network 1)) use
            >>= either (fail . show) pure
    (,) result <$> readIORef asked

-- | The same, when the queries are not what is looked at.
inChain :: Fault -> (Session NoWitness IO -> IO a) -> IO a
inChain fault use = fst <$> withChain fault use

overChain
    :: Fault -> IORef [O.OutputQuery] -> IO (LedgerProvider NoWitness IO)
overChain fault asked = do
    (manifest, genesis, historyBytes, _) <- loadNetworkFixture "preprod"
    pure $
        locknessLedgerProvider
            (Network 1)
            (pure (Right (TimeSource manifest genesis historyBytes)))
            (chainProvider fault chain asked)
            (Submitter (\_ -> fail "these tests submit nothing"))

-- ---------------------------------------------------------------------
-- Staged transactions over the chain
-- ---------------------------------------------------------------------

{- | The first staged transaction spends two live outputs of the chain and
creates two; the second spends the first one's first output and another
live output of the chain, and creates one.
-}
stagedOne, stagedTwo :: StagedTransaction
stagedOne =
    StagedTransaction
        { stagedBody =
            mkBasicTx
                ( mkBasicTxBody
                    & inputsTxBodyL
                        .~ Set.fromList [reference txA 0, reference txA 3]
                    & outputsTxBodyL
                        .~ Seq.fromList
                            [ mkOutput addrOne 3_000_000 0 Nothing
                            , mkOutput addrTwo 4_000_000 1 (Just 0xC3)
                            ]
                )
        , stagedSpentOutputs =
            [ (reference txA 0, outputAt txA 0)
            , (reference txA 3, outputAt txA 3)
            ]
        , stagedReferenceOutputs = []
        }
stagedTwo =
    StagedTransaction
        { stagedBody =
            mkBasicTx
                ( mkBasicTxBody
                    & inputsTxBodyL
                        .~ Set.fromList
                            [ stagedReference stagedOne 0
                            , reference txB 1
                            ]
                    & outputsTxBodyL
                        .~ Seq.fromList [mkOutput addrOne 2_000_000 0 Nothing]
                )
        , stagedSpentOutputs =
            [ (stagedReference stagedOne 0, stagedOutput stagedOne 0)
            , (reference txB 1, outputAt txB 1)
            ]
        , stagedReferenceOutputs = []
        }

stagedReference :: StagedTransaction -> Word16 -> TxIn
stagedReference staged = reference (stagedBody staged)

stagedOutput :: StagedTransaction -> Word16 -> TxOut ConwayEra
stagedOutput staged = outputAt (stagedBody staged)

-- | Every reference worth asking through the chained view.
stagedPool :: [TxIn]
stagedPool =
    pool
        <> [ stagedReference stagedOne 0
           , stagedReference stagedOne 1
           , stagedReference stagedTwo 0
           ]

-- ---------------------------------------------------------------------
-- Requirements
-- ---------------------------------------------------------------------

shapeSpec :: Spec
shapeSpec = describe "one answer for every asked reference" $ do
    it
        "answers the live outputs and the missing references of the adapter"
        $ do
            let ask = NE.fromList (reverse pool <> liveRefs)
            answer <- inChain Healthy $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            answer `shouldBe` Right (modelAnswer chain (NE.toList ask))
            fmap (length . liveOutputs) answer `shouldBe` Right (length liveRefs)
            fmap (length . missingReferences) answer
                `shouldBe` Right (length (spentRefs <> unknownRefs <> beyondRefs))
    it "answers every distinct asked reference once, whatever the ask" $
        inChain Healthy $ \session ->
            runProperty . forAll (genAsk pool) $ \ask ->
                ioProperty $ do
                    answer <- referencedOutputs session ask
                    pure $ case answer of
                        Left failure ->
                            counterexample (show failure) (QC.property False)
                        Right found -> oneAnswerEach ask (value found)

agreementSpec :: Spec
agreementSpec = describe "agrees with the exact read" $ do
    it "for every ask, in the adapter's own session" $
        inChain Healthy $ \session ->
            runProperty . forAll (genAsk pool) $
                ioProperty . agreesWithExactRead session
    it "for every ask, through the chained view over the adapter" $
        inChain Healthy $ \session -> do
            chained <- chainedSession (pure [stagedOne, stagedTwo]) session
            runProperty . forAll (genAsk stagedPool) $
                ioProperty . agreesWithExactRead chained
    it "says live exactly when the exact read answers the one output" $ do
        result <- inChain Healthy $ \session ->
            forM pool $ \r -> do
                batch <- referencedOutputs session (r NE.:| [])
                exact <- outputs session (AtTxIn r)
                pure (r, fmap value batch, fmap value exact)
        forM_ result $ \(r, batch, exact) -> case exact of
            Right found ->
                batch
                    `shouldBe` Right
                        ReferencedOutputs{liveOutputs = found, missingReferences = []}
            Left (MissingOutput missing) -> do
                missing `shouldBe` r
                batch
                    `shouldBe` Right
                        ReferencedOutputs{liveOutputs = [], missingReferences = [r]}
            Left other ->
                expectationFailure ("unexpected exact refusal " <> show other)

failureSpec :: Spec
failureSpec = describe "a missing reference is not a failure" $ do
    describe "the agreement property" $ do
        let refusing failure =
                carryingSession
                    { outputs = const (pure (Left failure))
                    , referencedOutputs = const (pure (Left failure))
                    }
            ask = reference txA 0 NE.:| []
            agrees session = holds (ioProperty (agreesWithExactRead session ask))
        it "holds when the batch read refuses as the exact read does" $
            agrees (refusing (BackendReadFailure "down")) `shouldReturn` True
        it "fails when the batch read refuses differently from the exact read" $ do
            let session =
                    (refusing (BackendReadFailure "down"))
                        { referencedOutputs =
                            const (pure (Left (BackendReadFailure "another")))
                        }
            agrees session `shouldReturn` False
        it "fails when the batch read answers where the exact read refuses" $ do
            let session =
                    (refusing (BackendReadFailure "down"))
                        { referencedOutputs =
                            const
                                ( pure
                                    ( Right
                                        ( Evidenced
                                            ReferencedOutputs
                                                { liveOutputs = []
                                                , missingReferences = [reference txA 0]
                                                }
                                            Nothing
                                        )
                                    )
                                )
                        }
            agrees session `shouldReturn` False
    it
        "answers an ask of only spent and unknown references, not a refusal"
        $ do
            let ask = NE.fromList (spentRefs <> unknownRefs <> beyondRefs)
            answer <- inChain Healthy $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            answer
                `shouldBe` Right
                    ReferencedOutputs
                        { liveOutputs = []
                        , missingReferences = sort (NE.toList ask)
                        }
    it "refuses a failing provider by its own name, and never as missing" $
        do
            let ask = NE.fromList liveRefs
            healthy <- inChain Healthy $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            healthy `shouldBe` Right (modelAnswer chain liveRefs)
            answer <- inChain (Damaged Down) $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            case answer of
                Left (ProviderUnavailable _) -> pure ()
                other -> expectationFailure (show other)
    it "refuses a conflicting output with the name the exact read gives" $ do
        let conflicted = reference txA 0
        (exact, batch) <-
            inChain (Repeats (txIdTx txA)) $ \session -> do
                exactRead <- outputs session (AtTxIn conflicted)
                batchRead <-
                    referencedOutputs session (conflicted NE.:| [reference txB 2])
                pure (fmap value exactRead, fmap value batchRead)
        exact `shouldBe` Left (ConflictingOutput conflicted)
        batch `shouldBe` Left (ConflictingOutput conflicted)
    it "leaves a transaction the fault does not touch answerable" $ do
        answer <- inChain (Repeats (txIdTx txA)) $ \session ->
            fmap
                (fmap value)
                (referencedOutputs session (reference txB 2 NE.:| []))
        answer `shouldBe` Right (modelAnswer chain [reference txB 2])
    it
        "answers an output the provider omits as the exact read does: missing"
        $ do
            let asked = reference txB 2
            (batch, exact) <- inChain (Damaged Omits) $ \session -> do
                batchRead <- referencedOutputs session (asked NE.:| [])
                exactRead <- outputs session (AtTxIn asked)
                pure (fmap value batchRead, fmap value exactRead)
            exact `shouldBe` Left (MissingOutput asked)
            batch
                `shouldBe` Right
                    ReferencedOutputs{liveOutputs = [], missingReferences = [asked]}

-- | The exact and the batch answers over the whole pool, under a fault.
answersUnder
    :: Fault
    -> IO
        ( Either ReadFailure ReferencedOutputs
        , Either ReadFailure ReferencedOutputs
        )
answersUnder fault = inChain fault $ \session -> do
    exact <- referencedFromExactReads (outputs session) (NE.fromList pool)
    batch <- referencedOutputs session (NE.fromList pool)
    pure (fmap value exact, fmap value batch)

endpointSpec :: Spec
endpointSpec = describe
    "agrees with the exact read however the provider misbehaves"
    $ do
        it "for every way it misbehaves" $ do
            healthy <- answersUnder Healthy
            forM_
                ( map Damaged [minBound .. maxBound]
                    <> [Repeats (txIdTx txA)]
                )
                $ \fault -> do
                    -- the fault must change an answer, or it tests nothing
                    damaged <- answersUnder fault
                    (show fault, damaged /= healthy) `shouldBe` (show fault, True)
                    inChain fault $ \session ->
                        runProperty . forAll (genAsk pool) $
                            ioProperty . agreesWithExactRead session

chainedSpec :: Spec
chainedSpec = describe
    "the chained view lays the staged transactions over the chain"
    $ do
        it
            "misses what a staged transaction spends and lives what one creates"
            $ do
                let spentByStaged =
                        [reference txA 0, reference txA 3, reference txB 1]
                    ask =
                        NE.fromList
                            ( spentByStaged
                                <> [ reference txA 2 -- untouched, live on the chain
                                   , reference txC 0 -- untouched, live on the chain
                                   , reference txA 1 -- spent on the chain already
                                   , stagedReference stagedOne 0 -- created, then spent
                                   , stagedReference stagedOne 1 -- created, never spent
                                   , stagedReference stagedTwo 0 -- created, never spent
                                   ]
                                <> unknownRefs
                            )
                answer <- inChain Healthy $ \session -> do
                    chained <- chainedSession (pure [stagedOne, stagedTwo]) session
                    fmap (fmap value) (referencedOutputs chained ask)
                answer
                    `shouldBe` Right
                        ReferencedOutputs
                            { liveOutputs =
                                sortOn
                                    fst
                                    [ (reference txA 2, outputAt txA 2)
                                    , (reference txC 0, outputAt txC 0)
                                    , (stagedReference stagedOne 1, stagedOutput stagedOne 1)
                                    , (stagedReference stagedTwo 0, stagedOutput stagedTwo 0)
                                    ]
                            , missingReferences =
                                sort
                                    ( spentByStaged
                                        <> [reference txA 1, stagedReference stagedOne 0]
                                        <> unknownRefs
                                    )
                            }
        it "answers as the chain does when nothing is staged" $
            inChain Healthy $ \session -> do
                chained <- chainedSession (pure []) session
                runProperty . forAll (genAsk pool) $ \ask -> ioProperty $ do
                    viaChained <- referencedOutputs chained ask
                    direct <- referencedOutputs session ask
                    pure
                        ( (fmap value viaChained === fmap value direct)
                            .&&. (fmap value viaChained === Right (modelAnswer chain (NE.toList ask)))
                        )
        it "never asks the chain for what the staged transactions settle" $ do
            let chainDown =
                    stubSession
                        { referencedOutputs =
                            const (pure (Left (BackendReadFailure "the chain is down")))
                        }
            chained <- chainedSession (pure [stagedOne, stagedTwo]) chainDown
            settled <-
                referencedOutputs
                    chained
                    (reference txA 0 NE.:| [stagedReference stagedOne 1])
            fmap value settled
                `shouldBe` Right
                    ReferencedOutputs
                        { liveOutputs =
                            [(stagedReference stagedOne 1, stagedOutput stagedOne 1)]
                        , missingReferences = [reference txA 0]
                        }
            unsettled <-
                referencedOutputs chained (reference txA 0 NE.:| [reference txC 0])
            fmap value unsettled
                `shouldBe` Left (BackendReadFailure "the chain is down")
        it "carries no witness on what it decorates" $ do
            answer <- inChain Healthy $ \session -> do
                chained <- chainedSession (pure [stagedOne]) session
                referencedOutputs chained (reference txA 2 NE.:| [])
            fmap (isNothing . witness) answer `shouldBe` Right True

-- | A session whose exact read answers from the chain model.
modelSession :: Session NoWitness IO
modelSession =
    withResolvedOutputs
        ( \wanted ->
            pure
                [ (r, out)
                | r <- Set.toAscList wanted
                , Just out <- [modelLive chain r]
                ]
        )
        stubSession

{- | The same session with the batch read supplied by the test itself over
its exact read, so a wrapper under test is the only thing that can fail
to carry it.
-}
carryingSession :: Session NoWitness IO
carryingSession =
    modelSession
        { referencedOutputs = referencedFromExactReads (outputs modelSession)
        }

-- | A provider whose only session is this one.
providerOver :: Session NoWitness IO -> LedgerProvider NoWitness IO
providerOver session =
    LedgerProvider
        { acquire = \_ action -> Right <$> action session
        , submitTx = \_ _ -> pure (SubmitFailed "no submission here")
        }

wrapperSpec :: Spec
wrapperSpec = describe "every session wrapper carries the read" $ do
    forM_
        [ ("withResolvedOutputs", modelSession)
        ,
            ( "withAddressOutputs"
            , withAddressOutputs
                ( \address ->
                    pure
                        [ (r, out)
                        | tx <- chainTxs chain
                        , (r, out) <- outputsOf tx
                        , not (Set.member r (chainSpent chain))
                        , out ^. addrTxOutL == address
                        ]
                )
                modelSession
            )
        ]
        $ \(name, wrapped) ->
            it ("agrees with the exact read through " <> name) $
                runProperty . forAll (genAsk pool) $
                    ioProperty . agreesWithExactRead wrapped
    it
        "agrees with the exact read through the funding view, which filters only address answers"
        $ runProperty
            . forAll (genAsk pool)
        $ ioProperty
            . agreesWithExactRead
                (fundingView [reference txA 0] carryingSession)
    it
        "traces the read as one call, with its answer, through the traced provider"
        $ do
            events <- newIORef []
            let collect =
                    Tracer (\event -> modifyIORef' events (event :))
                        :: Tracer IO ReadEvent
                provider = tracedLedgerProvider "test" collect (providerOver carryingSession)
                ask = NE.fromList (liveRefs <> spentRefs)
            answer <-
                acquire provider (Latest (Network 42)) $ \session ->
                    referencedOutputs session ask
            seen <- reverse <$> readIORef events
            let referenced =
                    [ q
                    | Queried q <- seen
                    , queryName q == "referencedOutputs"
                    ]
            fmap (fmap value) answer
                `shouldBe` Right (Right (modelAnswer chain (NE.toList ask)))
            map queryEnd referenced
                `shouldBe` [Answered (Just (length liveRefs + length spentRefs))]
    it "traces a refused read as failed, by the refusal's name" $ do
        events <- newIORef []
        let collect =
                Tracer (\event -> modifyIORef' events (event :))
                    :: Tracer IO ReadEvent
            refusing =
                carryingSession
                    { referencedOutputs =
                        const (pure (Left (ConflictingOutput (reference txA 0))))
                    }
            provider = tracedLedgerProvider "test" collect (providerOver refusing)
        _ <-
            acquire provider (Latest (Network 42)) $ \session ->
                referencedOutputs session (reference txA 0 NE.:| [])
        seen <- reverse <$> readIORef events
        [ queryEnd q
          | Queried q <- seen
          , queryName q == "referencedOutputs"
          ]
            `shouldBe` [QueryFailed (ErrorClass "ConflictingOutput")]
    it
        "records the observed read, its live outputs and its missing references"
        $ do
            facts <- newIORef []
            let ask = NE.fromList (liveRefs <> spentRefs)
                observed =
                    observeSession
                        unverifiedVerifier
                        (\f -> modifyIORef' facts (f :))
                        carryingSession
            answer <- referencedOutputs observed ask
            recorded <- reverse <$> readIORef facts
            let leaves = concatMap (stringsOf . factValue) recorded
                mentions r = T.pack (show r) `elem` leaves
            fmap value answer `shouldBe` Right (modelAnswer chain (NE.toList ask))
            length recorded `shouldBe` 1
            forM_ (liveRefs <> spentRefs) $ \r ->
                (r, mentions r) `shouldBe` (r, True)
    it "records a refusal of the read as refused" $ do
        facts <- newIORef []
        let refusing =
                carryingSession
                    { referencedOutputs =
                        const (pure (Left (ConflictingOutput (reference txA 0))))
                    }
            observed =
                observeSession
                    unverifiedVerifier
                    (\f -> modifyIORef' facts (f :))
                    refusing
        answer <- referencedOutputs observed (reference txA 0 NE.:| [])
        recorded <- reverse <$> readIORef facts
        fmap value answer
            `shouldBe` Left (ConflictingOutput (reference txA 0))
        map factVerdict recorded `shouldBe` ["Refused"]

batchingSpec :: Spec
batchingSpec = describe "one query for a whole batch" $ do
    it "asks the provider once, naming every distinct reference" $
        runProperty . forAll (genAsk pool) $ \ask -> ioProperty $ do
            (answer, asked) <- withChain Healthy $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            let distinct = Set.toAscList (Set.fromList (NE.toList ask))
            pure $
                (answer === Right (modelAnswer chain (NE.toList ask)))
                    .&&. ( asked
                            === [ O.QueryAnyOf
                                    ( NE.fromList
                                        (map (O.QueryInput . inputOf) distinct)
                                    )
                                ]
                         )
    it "sees a query for each reference read exactly" $ do
        -- the instrument can observe growth: the same references read one
        -- exact read at a time ask once each
        counts <- forM [1, 3, 5] $ \n -> do
            (_, asked) <- withChain Healthy $ \session ->
                forM_ (take n liveRefs) $ \r -> outputs session (AtTxIn r)
            pure (length asked)
        counts `shouldBe` [1, 3, 5]

releaseSpec :: Spec
releaseSpec = describe "a released session refuses" $ do
    it "refuses a session of the adapter after its scope" $ do
        asked <- newIORef []
        provider <- overChain Healthy asked
        leaked <-
            acquire provider (Latest (Network 1)) pure
                >>= either (fail . show) pure
        answer <- referencedOutputs leaked (reference txA 0 NE.:| [])
        fmap value answer `shouldBe` Left (ReleasedSession (sessionId leaked))
    it "refuses a serving fixture session after its scope" $ do
        let (_, provider) =
                servingSessionWithId
                    (pure (SessionId "referenced-outputs"))
                    carryingSession
        leaked <-
            acquire provider (Latest (Network 42)) pure
                >>= either (fail . show) pure
        answer <- referencedOutputs leaked (reference txA 0 NE.:| [])
        fmap value answer `shouldBe` Left (ReleasedSession (sessionId leaked))
    it
        "refuses an ask through a chained view over a released session when a reference needs the provider"
        $ do
            let (_, provider) =
                    servingSessionWithId
                        (pure (SessionId "referenced-outputs"))
                        carryingSession
            leaked <-
                acquire provider (Latest (Network 42)) pure
                    >>= either (fail . show) pure
            chained <- chainedSession (pure [stagedOne]) leaked
            -- one staged reference, one reference only the chain can answer
            answer <-
                referencedOutputs
                    chained
                    (stagedReference stagedOne 1 NE.:| [reference txC 0])
            fmap value answer
                `shouldBe` Left (ReleasedSession (sessionId leaked))
    it
        "answers a staged-only ask through a chained view over a released session as its exact reads do"
        $ do
            -- the chained view holds no release guard for what the staged
            -- transactions settle, for either read: the reads keep agreeing
            let (_, provider) =
                    servingSessionWithId
                        (pure (SessionId "referenced-outputs"))
                        carryingSession
                ask = reference txA 0 NE.:| [stagedReference stagedOne 1]
            leaked <-
                acquire provider (Latest (Network 42)) pure
                    >>= either (fail . show) pure
            chained <- chainedSession (pure [stagedOne]) leaked
            exact <- referencedFromExactReads (outputs chained) ask
            batch <- referencedOutputs chained ask
            fmap value exact
                `shouldBe` Right
                    ReferencedOutputs
                        { liveOutputs =
                            [(stagedReference stagedOne 1, stagedOutput stagedOne 1)]
                        , missingReferences = [reference txA 0]
                        }
            fmap value batch `shouldBe` fmap value exact

-- | The raw chain fixture's facts: the live outputs of the chain model.
rawChainFacts :: ChainFacts
rawChainFacts =
    ChainFacts
        { csNetwork = 42
        , csTip = Nothing
        , csPParams = emptyPParams
        , csUTxO =
            Map.fromList
                [ (r, out)
                | tx <- chainTxs chain
                , (r, out) <- outputsOf tx
                , Just _ <- [modelLive chain r]
                ]
        , csRegistered = Set.empty
        , csNetworkTime = syntheticTime
        }

worldSpec :: Spec
worldSpec = describe
    "a session world that carries the read agrees with its exact read"
    $ do
        it "the raw chain fixture" $ do
            world <- newRawChain rawChainFacts
            advanceChain world id
            Services.withLatest (rawChainProvider world) $ \session ->
                agreesOnHeldAndAbsent session (reference txA 0) (reference txA 9)

{- | Every text the JSON value holds, at any depth: what a record says,
without the escaping its rendering adds.
-}
stringsOf :: Value -> [Text]
stringsOf = \case
    String t -> [t]
    Array items -> concatMap stringsOf items
    Object fields -> concatMap stringsOf fields
    _ -> []
