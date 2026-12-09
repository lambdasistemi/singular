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
import Data.Containers.ListUtils (nubOrd)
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

-- | References whose producing transaction the service knows.
knownProducerRefs :: [TxIn]
knownProducerRefs = liveRefs <> spentRefs <> beyondRefs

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
-- The fake Koios service: one consistent chain, every request counted
-- ---------------------------------------------------------------------

-- | How a service misbehaves at one endpoint.
data Damage
    = -- | no answer at all
      Down
    | -- | an answer that has no rows
      Omits
    | -- | rows that disagree with what the other endpoints say
      Alters
    deriving stock (Eq, Show, Enum, Bounded)

data Fault
    = Healthy
    | Damaged Wire.Call Damage
    | -- | tx_info names an output index twice with different outputs
      TxInfoRepeatsIndex TxId

instance Show Fault where
    show = \case
        Healthy -> "Healthy"
        Damaged call damage -> show damage <> " at " <> T.unpack (Wire.callName call)
        TxInfoRepeatsIndex _ -> "TxInfoRepeatsIndex"

-- | The rows an endpoint answers, and whether it pages them.
data Reply = Unpaged [Value] | Paged [Value]

fakeKoios
    :: Fault -> Chain -> Client.RawRequest -> Int -> IO Client.Exchange
fakeKoios fault world request _ = pure $ case healthyReply of
    Nothing ->
        Client.singleExchange
            ( Left
                ( Client.NoRecording
                    ("unexpected call " <> Wire.callName (Client.rawCall request))
                )
            )
    Just reply -> case fault of
        Damaged call damage
            | call == Client.rawCall request -> case damage of
                Down ->
                    Client.singleExchange
                        (Left (Client.NoConnection "the service is down"))
                Omits -> sent (rowsOf (const []) reply)
                Alters -> sent (rowsOf (map alter) reply)
        _ -> sent reply
  where
    healthyReply = case Client.rawCall request of
        Wire.CallTxInfo ->
            Just . Unpaged $
                [ txInfoRow tx
                | tx <- chainTxs world
                , Wire.txIdHex (txIdTx tx) `elem` asked "_tx_hashes"
                ]
        Wire.CallUtxoInfo ->
            Just . Unpaged $
                [ utxoInfoRow (r, out)
                | tx <- chainTxs world
                , (r, out) <- outputsOf tx
                , referenceText r `elem` asked "_utxo_refs"
                ]
        Wire.CallAddressUtxos ->
            Just . Paged $
                [ addressRow (r, out)
                | tx <- chainTxs world
                , (r, out) <- outputsOf tx
                , not (Set.member r (chainSpent world))
                , Wire.renderAddress (out ^. addrTxOutL) `elem` asked "_addresses"
                ]
        _ -> Nothing
    rowsOf change = \case
        Unpaged rows -> Unpaged (change rows)
        Paged rows -> Paged (change rows)
    sent = \case
        Unpaged rows -> okJson [] (rowsBody rows)
        Paged rows -> pageAnswer rows (number "offset") (number "limit")
    asked key = askedIn key request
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

{- | Every lovelace amount in a row, at any depth, one more than it was: the
same output, said differently by this endpoint than by the others.
-}
alter :: Value -> Value
alter = \case
    Object fields -> Object (KM.mapWithKey change fields)
    Array items -> Array (fmap alter items)
    other -> other
  where
    change key = \case
        String t
            | key == Key.fromText "value"
            , Just n <- readInteger t ->
                String (T.pack (show (n + 1)))
        other -> alter other
    readInteger t = case reads (T.unpack t) of
        [(n, "")] -> Just (n :: Integer)
        _ -> Nothing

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

-- | The texts a request's JSON body lists under a key.
askedIn :: Text -> Client.RawRequest -> [Text]
askedIn key request = case Client.rawBody request of
    Wire.JsonBody (Object body) -> case KM.lookup (Key.fromText key) body of
        Just (Array items) -> [t | String t <- toList items]
        _ -> []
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
withKoios fault size = withKoiosConfig fault (Client.ClientConfig size 200)

-- | The same, over any paging configuration.
withKoiosConfig
    :: Fault
    -> Client.ClientConfig
    -> (Session NoWitness IO -> IO a)
    -> IO (a, [Client.RawRequest])
withKoiosConfig fault config use = do
    (manifest, genesis, historyBytes, _) <- loadNetworkFixture "preprod"
    runtime <- newIORuntime nullTracer (const (pure ()))
    (transport, requests) <- scriptedTransport (fakeKoios fault chain)
    let provider =
            koiosProvider
                runtime
                (Network 1)
                (pure (Right (TimeSource manifest genesis historyBytes)))
                (Client.Koios config transport)
    result <-
        acquire provider (Latest (Network 1)) use
            >>= either (fail . show) pure
    seen <- requests
    pure (result, seen)

-- | The same, when the requests are not what is looked at.
inKoios :: Fault -> Int -> (Session NoWitness IO -> IO a) -> IO a
inKoios fault size use = fst <$> withKoios fault size use

inKoiosConfig
    :: Fault -> Client.ClientConfig -> (Session NoWitness IO -> IO a) -> IO a
inKoiosConfig fault config use = fst <$> withKoiosConfig fault config use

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
            answer <- inKoios Healthy 5 $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            answer
                `shouldBe` Right
                    ReferencedOutputs
                        { liveOutputs = []
                        , missingReferences = sort (NE.toList ask)
                        }
    it "refuses a failing endpoint by its own name, and never as missing" $
        forM_ [Wire.CallTxInfo, Wire.CallAddressUtxos] $ \call -> do
            let ask = NE.fromList liveRefs
            healthy <- inKoios Healthy 5 $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            healthy `shouldBe` Right (modelAnswer chain liveRefs)
            answer <- inKoios (Damaged call Down) 5 $ \session ->
                fmap (fmap value) (referencedOutputs session ask)
            case answer of
                Left (BackendReadFailure _) -> pure ()
                other -> expectationFailure (show call <> ": " <> show other)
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
        "answers a producer the service omits as the exact read does: missing"
        $ do
            let asked = reference txB 2
            (batch, exact) <- inKoios (Damaged Wire.CallTxInfo Omits) 5 $ \session -> do
                batchRead <- referencedOutputs session (asked NE.:| [])
                exactRead <- outputs session (AtTxIn asked)
                pure (fmap value batchRead, fmap value exactRead)
            exact `shouldBe` Left (MissingOutput asked)
            batch
                `shouldBe` Right
                    ReferencedOutputs{liveOutputs = [], missingReferences = [asked]}

{- | The endpoints the reads call, discovered by making them over a healthy
service: the exact read of every reference of the pool and the batch read
of all of it. No endpoint is named here.
-}
calledEndpoints :: IO (Set Wire.Call)
calledEndpoints = do
    (_, seen) <- withKoios Healthy 5 $ \session -> do
        forM_ pool $ \r -> outputs session (AtTxIn r)
        referencedOutputs session (NE.fromList pool)
    pure (Set.fromList (map Client.rawCall seen))

-- | The exact and the batch answers over the whole pool, under a fault.
answersUnder
    :: Fault
    -> IO
        ( Either ReadFailure ReferencedOutputs
        , Either ReadFailure ReferencedOutputs
        )
answersUnder fault = inKoios fault 5 $ \session -> do
    exact <- referencedFromExactReads (outputs session) (NE.fromList pool)
    batch <- referencedOutputs session (NE.fromList pool)
    pure (fmap value exact, fmap value batch)

endpointSpec :: Spec
endpointSpec = describe
    "agrees with the exact read when the service misbehaves at an endpoint"
    $ do
        it "discovers the endpoints the reads call" $ do
            calls <- calledEndpoints
            Set.fromList [Wire.CallTxInfo, Wire.CallAddressUtxos]
                `shouldSatisfy` (`Set.isSubsetOf` calls)
        it "for every endpoint a read calls and every way it misbehaves" $ do
            calls <- calledEndpoints
            healthy <- answersUnder Healthy
            forM_
                [ Damaged call damage
                | call <- Set.toList calls
                , damage <- [minBound .. maxBound]
                ]
                $ \fault -> do
                    -- the fault must change an answer, or it tests nothing
                    damaged <- answersUnder fault
                    (show fault, damaged /= healthy) `shouldBe` (show fault, True)
                    inKoios fault 5 $ \session ->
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
batchingSpec = describe "Koios reads in batches" $ do
    it
        "answers what the exact reads say when the page limit would refuse a grouped listing"
        $ do
            -- two addresses, each with three live rows, at two rows a page
            -- and two pages: each exact read fits, one listing of both would not
            let ask = reference txA 0 NE.:| [reference txA 3]
            (batch, exact) <-
                inKoiosConfig Healthy (Client.ClientConfig 2 2) $ \session -> do
                    batchRead <- referencedOutputs session ask
                    exactReads <- referencedFromExactReads (outputs session) ask
                    pure (fmap value batchRead, fmap value exactReads)
            exact `shouldBe` Right (modelAnswer chain (NE.toList ask))
            batch `shouldBe` exact
    it "reads each address as the exact read reads it, once per address" $ do
        let ask = NE.fromList [reference txA 0, reference txA 3, reference txB 2]
        (_, seen) <- withKoios Healthy 20 $ \session ->
            referencedOutputs session ask
        let addressReads =
                [r | r <- seen, Client.rawCall r == Wire.CallAddressUtxos]
        -- three references at two addresses: two reads, one address in each
        map (length . askedIn "_addresses") addressReads `shouldBe` [1, 1]
        length [() | r <- seen, Client.rawCall r == Wire.CallTxInfo]
            `shouldBe` 1
    it
        "makes the same requests for references that share their producers and addresses"
        $ do
            -- A0, A2 and B2 sit at one address and come from two transactions
            counts <-
                forM
                    [ [reference txA 0]
                    , [reference txA 0, reference txA 2]
                    , [reference txA 0, reference txA 2, reference txB 2]
                    ]
                    $ \asked -> do
                        (answer, seen) <- withKoios Healthy 20 $ \session ->
                            fmap (fmap value) (referencedOutputs session (NE.fromList asked))
                        answer `shouldBe` Right (modelAnswer chain asked)
                        pure (length seen)
            case counts of
                first : rest -> do
                    first `shouldSatisfy` (>= 1)
                    rest `shouldSatisfy` all (== first)
                [] -> expectationFailure "no asks were made"
    it "makes more requests for more distinct addresses" $ do
        counts <-
            forM [[reference txA 0], [reference txA 0, reference txA 3]] $ \asked -> do
                (_, seen) <- withKoios Healthy 20 $ \session ->
                    referencedOutputs session (NE.fromList asked)
                pure (length seen)
        counts `shouldSatisfy` (\xs -> and (zipWith (<) xs (drop 1 xs)))
    it
        "makes requests by the distinct producers and addresses of the whole ask, at any width"
        $ runProperty
            . forAll ((,) <$> genAsk knownProducerRefs <*> elements [1, 2, 3, 5])
        $ \(ask, width) -> ioProperty $ do
            let refs = NE.toList ask
                producers = nubOrd [key | TxIn key _ <- refs]
                addresses =
                    nubOrd
                        [ out ^. addrTxOutL
                        | r <- refs
                        , Just out <- [lookup r (concatMap outputsOf (chainTxs chain))]
                        ]
            (answer, seen) <-
                withKoiosConfig Healthy (Client.ClientConfig width 200) $ \session ->
                    fmap (fmap value) (referencedOutputs session ask)
            let called call = [r | r <- seen, Client.rawCall r == call]
                transactionReads = called Wire.CallTxInfo
                -- a listing starts at offset 0; later pages continue it
                addressReads =
                    [ r
                    | r <- called Wire.CallAddressUtxos
                    , queryParam "offset" r == Just "0"
                    ]
            pure $
                counterexample
                    (show (width, length producers, length addresses, length seen))
                    ( (answer === Right (modelAnswer chain refs))
                        .&&. (length transactionReads === (length producers + width - 1) `div` width)
                        .&&. (length addressReads === length addresses)
                        .&&. (all ((== 1) . length . askedIn "_addresses") addressReads === True)
                    )
    it
        "adds no request for a reference that shares a producer and an address, at width one"
        $ do
            counts <-
                forM [[reference txA 0], [reference txA 0, reference txA 2]] $ \asked -> do
                    (_, seen) <-
                        withKoiosConfig Healthy (Client.ClientConfig 1 200) $ \session ->
                            referencedOutputs session (NE.fromList asked)
                    pure (length seen)
            case counts of
                [alone, shared] -> shared `shouldBe` alone
                _ -> expectationFailure "two asks were made"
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
