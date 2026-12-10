{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.State.StateGenesisSpec
Description : The genesis builder meets the compiled state validator
License     : Apache-2.0

As the creator of a registry I spend a seed of mine and the state validator
accepts the transaction: one state token named from the seed, nothing else
minted under the state policy, one state output at the state address holding
only ADA and the token, with the empty root. The same transaction carries the
steps the application adds to the creation of its registry. Each row judges
the transaction with the ledger's own script evaluator against the compiled
validator, and is refused again when one fact of the transaction is made wrong.
-}
module Singular.State.StateGenesisSpec
    ( spec
    ) where

import Control.Monad (void)
import Data.ByteString qualified as BS
import Data.ByteString.Short qualified as SBS
import Data.List (sort)
import Data.Map.Strict qualified as Map
import Lens.Micro ((&), (.~))
import PlutusCore.Data qualified as PLC
import PlutusTx.Builtins.Internal (BuiltinData (..))
import Test.Hspec

import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Api.Tx.Out
    ( addrTxOutL
    , datumTxOutL
    , mkBasicTxOut
    )
import Cardano.Ledger.BaseTypes (Inject (..))
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    )
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Build qualified as Tx
import Cardano.Tx.Ledger (ConwayTx)

import Singular.Registry.NetworkTime (NetworkTime)
import Singular.Registry.SyntheticTime (syntheticTime)
import Singular.Registry.TrieState (RegistryIdentity (..))
import Singular.Registry.TxBuilder.Internal (mkInlineDatum)
import Singular.State.Assemble (assembleTransaction)
import Singular.State.Genesis (buildGenesis)
import Singular.State.Preimage
    ( configurationTokenName
    , locatorTokenName
    )
import Singular.State.Records
    ( genesisRedeemer
    , locatorDatum
    , stateDatum
    )
import Singular.State.Refusal (Refusal (..))
import Singular.State.Script
    ( StateScript (..)
    , stateAddress
    , statePolicy
    )
import Singular.State.StateWorld

spec :: Spec
spec = do
    describe "the compiled validator the rows judge with" $ do
        it "is the validator the identity manifest pins" $ do
            unapplied <- unappliedHash
            pinned <- pinnedUnappliedHash
            unapplied `shouldBe` pinned

        it
            "accepts a genesis assembled by hand and refuses it for another seed"
            $ do
                sc <- creation
                let hand = handGenesis (scScript sc) (scSeed sc) (ada 100)
                accepted <- judge (scWorld sc) hand
                everyScriptAccepts accepted `shouldBe` True
                purposesRun accepted `shouldBe` [(Mint, 2)]
                judgedOther <-
                    judge
                        (scWorld sc)
                        ( mapRedeemers
                            (\_ _ -> genesisRedeemer (txInOf '9' 9) standInBytes)
                            hand
                        )
                refusedBy judgedOther `shouldBe` True

    describe "the built genesis" $ do
        it "is accepted by the compiled validator" $ do
            sc <- creation
            (tx, _) <- built sc
            judged <- judge (scWorld sc) tx
            everyScriptAccepts judged `shouldBe` True
            purposesRun judged `shouldBe` [(Mint, 2)]

        it
            "spends the seed and mints the state token named from it and the application, its locator and the configuration token, and nothing else"
            $ do
                sc <- creation
                (tx, registry@(RegistryIdentity _ name)) <- built sc
                inputsOf tx `shouldSatisfy` elem (scSeed sc)
                sort (mintedOf tx)
                    `shouldBe` sort
                        [ (statePolicy (scScript sc), name, 1)
                        , (statePolicy (scScript sc), locatorTokenName registry, 1)
                        , (standInPolicy, configurationTokenName registry, 1)
                        ]

        it
            "creates one state output at the state address with the token alone and the empty root"
            $ do
                sc <- creation
                (tx, RegistryIdentity _ name) <- built sc
                let policy = statePolicy (scScript sc)
                    holders = [out | out <- outputsOf tx, tokenQuantity policy name out == 1]
                length holders `shouldBe` 1
                state <- onlyOne holders
                assetsOf state `shouldBe` [(policy, name, 1)]
                inlineDatum state `shouldBe` Just (stateDatum (BS.replicate 32 0))
                outputAddress state `shouldBe` stateAddress network (scScript sc)

        it "returns the registry the seed creates under the state validator" $ do
            sc <- creation
            (_, registry) <- built sc
            registry `shouldBe` registryOf (scScript sc) (scSeed sc)

        it
            "pays its way: value is conserved, outputs hold their minimum, collateral is declared"
            $ do
                sc <- creation
                (tx, _) <- built sc
                soundnessProblems (scWorld sc) tx `shouldReturn` []

        it
            "ends an hour past the tip, by the session's own conversion, so it can be proved excluded"
            $ do
                sc <- creation
                (tx, _) <- built sc
                (now, later) <- withSession (scWorld sc) hourPastTip
                later `shouldSatisfy` (> now)
                snd (validityOf tx) `shouldBe` Just later

        it
            "ends where the known time ends when an hour reaches past it"
            $ do
                sc <- creationOver shortTime
                setSlot (scWorld sc) 19_000
                (tx, _) <- built sc
                snd (validityOf tx)
                    `shouldSatisfy` maybe
                        False
                        (\upper -> upper > SlotNo 19_000 && upper <= SlotNo 20_000)

    describe "the steps the application adds" $ do
        it
            "are part of the same transaction and receive the registry it creates"
            $ do
                sc <- creation
                let step (RegistryIdentity _ (AssetName name)) = do
                        _ <-
                            Tx.payTo'
                                (keyAddress 0x55)
                                (MaryValue (ada 2) mempty)
                                (BuiltinData (PLC.B (SBS.fromShort name)))
                        pure ()
                (tx, RegistryIdentity _ (AssetName name)) <-
                    withSession (scWorld sc) $ \session ->
                        buildGenesis
                            session
                            (scScript sc)
                            (scSeed sc)
                            standInPolicy
                            (scPayer sc)
                            []
                            (\registry -> standInCreation registry >> step registry)
                            >>= expectBuilt
                [ inlineDatum out
                  | out <- outputsOf tx
                  , outputAddress out == keyAddress 0x55
                  ]
                    `shouldBe` [Just (PLC.B (SBS.fromShort name))]
                judged <- judge (scWorld sc) tx
                everyScriptAccepts judged `shouldBe` True

    describe
        "the validator refuses the genesis once one fact of it is made wrong"
        $ do
            it
                "a second token under the state policy is minted beside every mandatory mint"
                $ do
                    sc <- creation
                    (tx, registry@(RegistryIdentity _ name)) <- built sc
                    let mandatory =
                            [
                                ( statePolicy (scScript sc)
                                , Map.fromList [(name, 1), (locatorTokenName registry, 1)]
                                )
                            , (standInPolicy, Map.singleton (configurationTokenName registry) 1)
                            ]
                        minting extra =
                            MultiAsset $
                                Map.fromList
                                    [ ( policy
                                      , if policy == statePolicy (scScript sc)
                                            then Map.union tokens extra
                                            else tokens
                                      )
                                    | (policy, tokens) <- mandatory
                                    ]
                    -- the control: the same mint without the extra token is accepted
                    judged <- judge (scWorld sc) (withMint (minting Map.empty) tx)
                    everyScriptAccepts judged `shouldBe` True
                    refused
                        sc
                        (withMint (minting (Map.singleton (AssetName "extra") 1)) tx)

            it "the root of the state output is not the empty root" $ do
                sc <- creation
                (tx, _) <- built sc
                refused
                    sc
                    ( mapOutput
                        0
                        ( \out ->
                            out & datumTxOutL .~ mkInlineDatum (stateDatum (BS.replicate 32 1))
                        )
                        tx
                    )

            it "the state token sits at another address" $ do
                sc <- creation
                (tx, _) <- built sc
                refused
                    sc
                    (mapOutput 0 (\out -> out & addrTxOutL .~ keyAddress 0x66) tx)

            it "the locator sits at another address" $ do
                sc <- creation
                (tx, _) <- built sc
                refused
                    sc
                    (mapOutput 1 (\out -> out & addrTxOutL .~ keyAddress 0x66) tx)

            it "the locator records another application than the redeemer names" $ do
                sc <- creation
                (tx, _) <- built sc
                refused
                    sc
                    ( mapOutput
                        1
                        (withDatum (locatorDatum (scSeed sc) (BS.replicate 28 0x42)))
                        tx
                    )

            it "the locator is not minted" $ do
                sc <- creation
                (tx, registry@(RegistryIdentity _ name)) <- built sc
                let tokens =
                        MultiAsset
                            ( Map.fromList
                                [ (statePolicy (scScript sc), Map.singleton name 1)
                                , (standInPolicy, Map.singleton (configurationTokenName registry) 1)
                                ]
                            )
                refused sc (withMint tokens tx)

            it
                "the application mints another token than the configuration token of the registry"
                $ do
                    sc <- creation
                    (tx, registry@(RegistryIdentity _ name)) <- built sc
                    let tokens =
                            MultiAsset
                                ( Map.fromList
                                    [
                                        ( statePolicy (scScript sc)
                                        , Map.fromList [(name, 1), (locatorTokenName registry, 1)]
                                        )
                                    , (standInPolicy, Map.singleton (AssetName "unrelated") 1)
                                    ]
                                )
                    refused sc (withMint tokens tx)

            it
                "the seed the redeemer names is not the one the token is named from"
                $ do
                    sc <- creation
                    (tx, _) <- built sc
                    refused
                        sc
                        (mapRedeemers (\_ _ -> genesisRedeemer (txInOf '9' 9) standInBytes) tx)

            it "the state token is not minted" $ do
                sc <- creation
                (tx, _) <- built sc
                refused sc (withoutMintOf (statePolicy (scScript sc)) tx)

    describe "the fee of a creation" $ do
        it
            "covers the reference script of the application code the creation names"
            $ do
                sc <- creation
                let code = txInOf '8' 0
                    holder = referenceHolder (keyAddress 0x77) applicationCode
                addLive (scWorld sc) [(code, holder)]
                (tx, _) <-
                    withSession (scWorld sc) $ \session ->
                        buildGenesis
                            session
                            (scScript sc)
                            (scSeed sc)
                            standInPolicy
                            (scPayer sc)
                            [(code, holder)]
                            (\registry -> standInCreation registry >> Tx.reference code)
                            >>= expectBuilt
                needed <- ledgerMinimumFee (scWorld sc) tx
                (needed, feeOf tx) `shouldSatisfy` uncurry (<=)

        it "covers the reference script carried by an ordinary spent input" $ do
            sc <- creation
            let ref = txInOf '8' 0
                holder = referenceHolder (scPayer sc) applicationCode
            addLive (scWorld sc) [(ref, holder)]
            tx <- withSession (scWorld sc) $ \session ->
                assembleTransaction session [(ref, holder)] [] (scPayer sc) (pure ())
                    >>= expectBuilt
            inputsOf tx `shouldContain` [ref]
            needed <- ledgerMinimumFee (scWorld sc) tx
            needed `shouldSatisfy` (> 0)
            (needed, feeOf tx) `shouldSatisfy` uncurry (<=)

    describe "the builder declines before it builds" $ do
        it "a seed that the payer does not hold" $ do
            sc <- creation
            outcome <- declined sc (txInOf '7' 7) (scPayer sc)
            outcome `shouldBe` Left (SeedNotAtPayer (txInOf '7' 7))

        it "a payer whose address holds no ADA" $ do
            sc <- creation
            outcome <- declined sc (scSeed sc) (keyAddress 0x99)
            outcome `shouldBe` Left PayerHasNoFunding

        it "a payer that is a script" $ do
            sc <- creation
            outcome <- declined sc (scSeed sc) standInAddress
            outcome `shouldBe` Left PayerIsNotAKey

-- | A chain with a payer who holds the seed, and the state validator of the stand-in.
data Scenario = Scenario
    { scWorld :: World
    , scScript :: StateScript
    , scPayer :: Addr
    , scSeed :: TxIn
    }

creation :: IO Scenario
creation = creationOver syntheticTime

-- | The same scenario over another network's time.
creationOver :: NetworkTime -> IO Scenario
creationOver time = do
    script <- stateScriptFor
    let payer = keyAddress 0x41
    world <-
        newWorldOver
            time
            [ (seedOf, mkBasicTxOut payer (inject (ada 100)))
            , (txInOf '2' 0, mkBasicTxOut payer (inject (ada 10)))
            ]
    pure (Scenario world script payer seedOf)

-- | The genesis the builder returns for the scenario's seed, with no steps of the application.
built :: Scenario -> IO (ConwayTx, RegistryIdentity)
built sc =
    withSession (scWorld sc) $ \session ->
        buildGenesis
            session
            (scScript sc)
            (scSeed sc)
            standInPolicy
            (scPayer sc)
            []
            standInCreation
            >>= expectBuilt

-- | The builder's answer for a seed and a payer, reduced to its refusal.
declined :: Scenario -> TxIn -> Addr -> IO (Either Refusal ())
declined sc seed payer =
    withSession (scWorld sc) $ \session ->
        void
            <$> buildGenesis
                session
                (scScript sc)
                seed
                standInPolicy
                payer
                []
                standInCreation

-- | The validator refuses the transaction: some script purpose answers with a failure.
refused :: Scenario -> ConwayTx -> Expectation
refused sc tx = do
    judged <- judge (scWorld sc) tx
    refusedBy judged `shouldBe` True

-- | The single element of a list, or a failed row.
onlyOne :: [a] -> IO a
onlyOne = \case
    [one] -> pure one
    other -> do
        expectationFailure ("expected one, found " <> show (length other))
        fail "not one"
