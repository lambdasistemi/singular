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
* the Koios provider is exercised against an in-memory fake that serves
  one consistent chain and counts every request it receives.

Each wrapper that rewrites a session's exact read is exercised through the
same assertions, so a wrapper that leaves the batch read pointing at the
unwrapped session fails the agreement assertion.
-}
module Singular.Registry.ReferencedOutputsSpec (spec) where

import Cardano.Crypto.Hash.Class (hashFromBytes, hashToTextAsHex)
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
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Hashes (extractHash, unsafeMakeSafeHash)
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (forM, forM_)
import Control.Tracer (Tracer (..), nullTracer)
import Data.Aeson (Value (..), encode, object, (.=))
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types (Pair)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as BL
import Data.Foldable (toList)
import Data.IORef (modifyIORef', newIORef, readIORef)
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

import Singular.Provider.Koios.Client qualified as Client
import Singular.Provider.Koios.Provider (koiosProvider)
import Singular.Provider.Koios.Runtime (newIORuntime)
import Singular.Provider.Koios.Scripted
    ( okJson
    , pageAnswer
    , queryParam
    , scriptHashOfByte
    , scriptedTransport
    , txIdOfByte
    )
import Singular.Provider.Koios.Wire qualified as Wire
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
import Singular.Registry.NetworkTimeSpec (loadNetworkFixture)
import Singular.Registry.ProviderTrace (tracedLedgerProvider)
import Singular.Registry.SessionEvidence
    ( FactRecord (..)
    , observeSession
    )
import Singular.Registry.StubSession
    ( referencedFromExactReads
    , servingSessionWithId
    , stubSession
    , withAddressOutputs
    , withResolvedOutputs
    )
import Singular.Registry.TimeSource (TimeSource (..))
import Singular.Registry.Trace
    ( ErrorClass (..)
    , Query (..)
    , QueryEnd (..)
    , ReadEvent (..)
    )
import Singular.Registry.TxBuilder.Internal (addrFromKeyHashBytes)

spec :: Spec
spec = describe "reading several output references at once" $ do
    shapeSpec
    agreementSpec
    failureSpec
    chainedSpec
    wrapperSpec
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
reads, and has the asked shape.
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
                (const (counterexample "the read was refused" (QC.property False)))
                (oneAnswerEach ask . value)
                batch

-- | Run a property and report its failure by name.
runProperty :: Property -> Expectation
runProperty property' = do
    result <- quickCheckWithResult stdArgs{QC.chatty = False} property'
    case result of
        QC.Success{} -> pure ()
        _ -> expectationFailure (QC.output result)

-- ---------------------------------------------------------------------
-- The fake Koios service: one consistent chain, every request counted
-- ---------------------------------------------------------------------

data Fault
    = Healthy
    | UtxoInfoDown
    | TxInfoDown
    | -- | tx_info names an output index twice with different outputs
      TxInfoRepeatsIndex TxId
    | -- | tx_info has no row for this producer although the chain knows it
      TxInfoOmits TxId

instance Show Fault where
    show = \case
        Healthy -> "Healthy"
        UtxoInfoDown -> "UtxoInfoDown"
        TxInfoDown -> "TxInfoDown"
        TxInfoRepeatsIndex _ -> "TxInfoRepeatsIndex"
        TxInfoOmits _ -> "TxInfoOmits"

fakeKoios
    :: Fault -> Chain -> Client.RawRequest -> Int -> IO Client.Exchange
fakeKoios fault world request _ = pure $ case Client.rawCall request of
    Wire.CallTxInfo -> case fault of
        TxInfoDown -> down
        _ ->
            okJson
                []
                ( rowsBody
                    [ txInfoRow tx
                    | tx <- chainTxs world
                    , Wire.txIdHex (txIdTx tx) `elem` asked "_tx_hashes"
                    , omitted /= Just (txIdTx tx)
                    ]
                )
    Wire.CallUtxoInfo -> case fault of
        UtxoInfoDown -> down
        _ ->
            okJson
                []
                ( rowsBody
                    [ utxoInfoRow (r, out)
                    | tx <- chainTxs world
                    , (r, out) <- outputsOf tx
                    , referenceText r `elem` asked "_utxo_refs"
                    ]
                )
    Wire.CallAddressUtxos ->
        pageAnswer
            [ addressRow (r, out)
            | tx <- chainTxs world
            , (r, out) <- outputsOf tx
            , not (Set.member r (chainSpent world))
            , Wire.renderAddress (out ^. addrTxOutL) `elem` asked "_addresses"
            ]
            (number "offset")
            (number "limit")
    other ->
        Client.singleExchange
            ( Left
                (Client.NoRecording ("unexpected call " <> Wire.callName other))
            )
  where
    down =
        Client.singleExchange
            (Left (Client.NoConnection "the service is down"))
    omitted = case fault of
        TxInfoOmits dropped -> Just dropped
        _ -> Nothing
    asked key = case Client.rawBody request of
        Wire.JsonBody (Object body) -> case KM.lookup (Key.fromText key) body of
            Just (Array items) -> [t | String t <- toList items]
            _ -> []
        _ -> []
    number key = fromMaybe 0 (queryParam key request >>= readInt)
    readInt t = case reads (T.unpack t) of
        [(n, "")] -> Just n
        _ -> Nothing
    txInfoRow tx =
        object
            [ "tx_hash" .= Wire.txIdHex (txIdTx tx)
            , "block_height" .= (20 :: Int)
            , "inputs" .= ([] :: [Value])
            , "reference_inputs" .= ([] :: [Value])
            , "outputs"
                .= ( map txInfoOutput (outputsOf tx)
                        <> [ txInfoOutput
                                ( reference tx 0
                                , mkOutput addrOne 1_234_567 0 Nothing
                                )
                           | TxInfoRepeatsIndex key <- [fault]
                           , key == txIdTx tx
                           ]
                   )
            , "valid_contract" .= True
            ]
    txInfoOutput (r, out) =
        object
            ( ( "payment_addr"
                    .= object ["bech32" .= Wire.renderAddress (out ^. addrTxOutL)]
              )
                : outputFields (r, out)
            )
    addressRow (r, out) =
        object
            ( ("address" .= Wire.renderAddress (out ^. addrTxOutL))
                : outputFields (r, out)
            )
    utxoInfoRow (r, out) =
        object
            ( ("address" .= Wire.renderAddress (out ^. addrTxOutL))
                : ("is_spent" .= Set.member r (chainSpent world))
                : outputFields (r, out)
            )

outputFields :: (TxIn, TxOut ConwayEra) -> [Pair]
outputFields (TxIn key (TxIx index), out) =
    [ "tx_hash" .= Wire.txIdHex key
    , "tx_index" .= index
    , "value" .= show lovelace
    , "asset_list"
        .= [ object
                [ "policy_id" .= Wire.policyHex policy
                , "asset_name" .= Wire.assetNameHex name
                , "quantity" .= show quantity
                ]
           | (policy, names) <- Map.toList assets
           , (name, quantity) <- Map.toList names
           ]
    ]
        <> case out ^. datumTxOutL of
            DatumHash hash -> ["datum_hash" .= hashToTextAsHex (extractHash hash)]
            _ -> []
  where
    MaryValue (Coin lovelace) (MultiAsset assets) = out ^. valueTxOutL

{- | Every text the JSON value holds, at any depth: what a record says,
without the escaping its rendering adds.
-}
stringsOf :: Value -> [Text]
stringsOf = \case
    String t -> [t]
    Array items -> concatMap stringsOf items
    Object fields -> concatMap stringsOf fields
    _ -> []

rowsBody :: [Value] -> BS.ByteString
rowsBody = BL.toStrict . encode

referenceText :: TxIn -> Text
referenceText (TxIn key (TxIx index)) =
    Wire.txIdHex key <> "#" <> T.pack (show index)

{- | A Koios provider session over the fake, handed to the action, with the
requests the fake counted by the time the action returned.
-}
withKoios
    :: Fault
    -> Int
    -> (Session NoWitness IO -> IO a)
    -> IO (a, [Client.RawRequest])
withKoios fault size use = do
    (manifest, genesis, historyBytes, _) <- loadNetworkFixture "preprod"
    runtime <- newIORuntime nullTracer (const (pure ()))
    (transport, requests) <- scriptedTransport (fakeKoios fault chain)
    let provider =
            koiosProvider
                runtime
                (Network 1)
                (pure (Right (TimeSource manifest genesis historyBytes)))
                (Client.Koios (Client.ClientConfig size 200) transport)
    result <-
        acquire provider (Latest (Network 1)) use
            >>= either (fail . show) pure
    seen <- requests
    pure (result, seen)

-- | The same, when the requests are not what is looked at.
inKoios :: Fault -> Int -> (Session NoWitness IO -> IO a) -> IO a
inKoios fault size use = fst <$> withKoios fault size use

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
        "answers the live outputs and the missing references of the Koios provider"
        $ do
            let ask = NE.fromList (reverse pool <> liveRefs)
            answer <- inKoios Healthy 5 $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            answer `shouldBe` Right (modelAnswer chain (NE.toList ask))
            fmap (length . liveOutputs) answer `shouldBe` Right (length liveRefs)
            fmap (length . missingReferences) answer
                `shouldBe` Right (length (spentRefs <> unknownRefs <> beyondRefs))
    it "answers every distinct asked reference once, whatever the ask" $
        inKoios Healthy 5 $ \session ->
            runProperty . forAll (genAsk pool) $ \ask ->
                ioProperty $ do
                    answer <- referencedOutputs session ask
                    pure $ case answer of
                        Left failure ->
                            counterexample (show failure) (QC.property False)
                        Right found -> oneAnswerEach ask (value found)

agreementSpec :: Spec
agreementSpec = describe "agrees with the exact read" $ do
    it "for every ask, in the Koios provider's own session" $
        inKoios Healthy 5 $ \session ->
            runProperty . forAll (genAsk pool) $
                ioProperty . agreesWithExactRead session
    it "for every ask, through the chained view over the Koios provider" $
        inKoios Healthy 5 $ \session -> do
            chained <- chainedSession (pure [stagedOne, stagedTwo]) session
            runProperty . forAll (genAsk stagedPool) $
                ioProperty . agreesWithExactRead chained
    it "says live exactly when the exact read answers the one output" $ do
        result <- inKoios Healthy 5 $ \session ->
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
    it
        "answers an ask of only spent and unknown references, not a refusal"
        $ do
            let ask = NE.fromList (spentRefs <> unknownRefs <> beyondRefs)
            answer <- inKoios Healthy 5 $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            answer
                `shouldBe` Right
                    ReferencedOutputs
                        { liveOutputs = []
                        , missingReferences = sort (NE.toList ask)
                        }
    it "refuses a backend failure by its own name, and never as missing" $
        forM_ [UtxoInfoDown, TxInfoDown] $ \fault -> do
            let ask = NE.fromList liveRefs
            healthy <- inKoios Healthy 5 $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            healthy `shouldBe` Right (modelAnswer chain liveRefs)
            answer <- inKoios fault 5 $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            case answer of
                Left (BackendReadFailure _) -> pure ()
                other -> expectationFailure (show fault <> ": " <> show other)
    it "refuses a conflicting output with the name the exact read gives" $ do
        let conflicted = reference txA 0
        (exact, batch) <-
            inKoios (TxInfoRepeatsIndex (txIdTx txA)) 5 $ \session -> do
                exactRead <- outputs session (AtTxIn conflicted)
                batchRead <-
                    referencedOutputs session (conflicted NE.:| [reference txB 2])
                pure (fmap value exactRead, fmap value batchRead)
        exact `shouldBe` Left (ConflictingOutput conflicted)
        batch `shouldBe` Left (ConflictingOutput conflicted)
    it "leaves a transaction the fault does not touch answerable" $ do
        answer <- inKoios (TxInfoRepeatsIndex (txIdTx txA)) 5 $ \session ->
            fmap
                (fmap value)
                (referencedOutputs session (reference txB 2 NE.:| []))
        answer `shouldBe` Right (modelAnswer chain [reference txB 2])
    it
        "refuses, not misses, a producer the service reports live and then omits"
        $ do
            healthy <- inKoios Healthy 5 $ \session ->
                fmap
                    (fmap value)
                    (referencedOutputs session (reference txB 2 NE.:| []))
            healthy `shouldBe` Right (modelAnswer chain [reference txB 2])
            answer <- inKoios (TxInfoOmits (txIdTx txB)) 5 $ \session ->
                fmap
                    (fmap value)
                    (referencedOutputs session (reference txB 2 NE.:| []))
            case answer of
                Left (BackendReadFailure _) -> pure ()
                other ->
                    expectationFailure ("expected a backend failure, got " <> show other)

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
                answer <- inKoios Healthy 5 $ \session -> do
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
            inKoios Healthy 5 $ \session -> do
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
            answer <- inKoios Healthy 5 $ \session -> do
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
batchingSpec = describe "Koios reads in batches" $ do
    it
        "makes the same requests for one reference as for a whole batch width"
        $ do
            let width = 5
            counts <- forM [1 .. width] $ \n -> do
                let ask = NE.fromList (take n pool)
                (answer, seen) <- withKoios Healthy width $ \session ->
                    fmap (fmap value) (referencedOutputs session ask)
                answer `shouldBe` Right (modelAnswer chain (NE.toList ask))
                pure (length seen)
            case counts of
                first : rest -> do
                    first `shouldSatisfy` (>= 1)
                    rest `shouldSatisfy` all (== first)
                    first `shouldSatisfy` (<= 3)
                [] -> expectationFailure "no asks were made"
    it "sees growth when each reference is read exactly" $ do
        -- the instrument can observe growth: the same references read one
        -- exact read at a time cost more requests as the ask grows
        counts <- forM [1, 3, 5] $ \n -> do
            (_, seen) <- withKoios Healthy 5 $ \session ->
                forM_ (take n liveRefs) $ \r -> outputs session (AtTxIn r)
            pure (length seen)
        counts `shouldSatisfy` (\xs -> and (zipWith (<) xs (drop 1 xs)))

releaseSpec :: Spec
releaseSpec = describe "a released session refuses" $ do
    it "refuses a Koios session after its scope" $ do
        (manifest, genesis, historyBytes, _) <- loadNetworkFixture "preprod"
        runtime <- newIORuntime nullTracer (const (pure ()))
        (transport, _) <- scriptedTransport (fakeKoios Healthy chain)
        let provider =
                koiosProvider
                    runtime
                    (Network 1)
                    (pure (Right (TimeSource manifest genesis historyBytes)))
                    (Client.Koios (Client.ClientConfig 5 200) transport)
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
    it "refuses a chained view over a released session by the same name" $ do
        let (_, provider) =
                servingSessionWithId
                    (pure (SessionId "referenced-outputs"))
                    carryingSession
        leaked <-
            acquire provider (Latest (Network 42)) pure
                >>= either (fail . show) pure
        chained <- chainedSession (pure [stagedOne]) leaked
        answer <- referencedOutputs chained (reference txC 0 NE.:| [])
        fmap value answer `shouldBe` Left (ReleasedSession (sessionId leaked))
