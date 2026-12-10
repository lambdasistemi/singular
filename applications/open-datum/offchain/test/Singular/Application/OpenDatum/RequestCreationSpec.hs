{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Application.OpenDatum.RequestCreationSpec
Description : The creation of a registry of open datum meets both compiled validators
License     : Apache-2.0

As the creator of a registry of open datum I spend a seed of mine, and one
transaction creates the registry's state and its configuration record. The
state validator and the request validator both run on it and both accept it:
the state token is minted once and the record is the only birth of its token.
The record carries the five parameters I chose and is created once, whatever
the steps of the application ask.
-}
module Singular.Application.OpenDatum.RequestCreationSpec
    ( spec
    ) where

import Control.Monad (void)
import Data.Text qualified as T
import Lens.Micro ((&), (.~))
import PlutusCore.Data qualified as PLC
import Test.Hspec

import Cardano.Ledger.Api.Tx (txIdTx)
import Cardano.Ledger.Api.Tx.Out (addrTxOutL)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Core (hashScript)
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)

import Singular.Application.OpenDatum.CreationWorld
import Singular.Application.OpenDatum.RequestWorld
    ( assetsOf
    , compiledUnapplied
    , inlineDatum
    , keyAddress
    , mapOutput
    , mintedOf
    , network
    , outputsOf
    , tokenQuantity
    , txInOf
    , validityOf
    )
import Singular.Application.OpenDatum.Requests.Configuration
    ( configurationCreate
    )
import Singular.Application.OpenDatum.Requests.Records
    ( decodeConfiguration
    )
import Singular.Application.OpenDatum.Requests.Script
    ( requestPolicy
    )
import Singular.Registry.TrieState (RegistryIdentity (..))
import Singular.State.Genesis (buildGenesis)
import Singular.State.Preimage
    ( configurationTokenName
    , locatorTokenName
    , seedData
    )
import Singular.State.Refusal (CapacityLimit (..), Refusal (..))
import Singular.State.Script (statePolicy)

spec :: Spec
spec = do
    describe
        "the creation of a registry, built with its configuration record"
        $ do
            it
                "refuses attaching both scripts and accepts their public references under the same byte limit"
                $ do
                    raw <- newCreation
                    attached <- createRegistry raw
                    case attached of
                        Left (CapacityExceeded (TransactionSize bytes limit)) -> bytes `shouldSatisfy` (> limit)
                        other -> expectationFailure (show other)
                    world <- withPublicScripts raw
                    (tx, _) <- createRegistry world >>= either (fail . show) pure
                    judge world tx >>= (`shouldSatisfy` everyScriptAccepts)
                    soundnessProblems world tx `shouldReturn` []

            it "is accepted by both compiled validators" $ do
                world <- newCreation >>= withPublicScripts
                (tx, _) <- createRegistry world >>= either (fail . show) pure
                judged <- judge world tx
                everyScriptAccepts judged `shouldBe` True
                purposesRun judged `shouldBe` [(Mint, 2)]

            it
                "mints the state token, its locator and the configuration token once each, and nothing else"
                $ do
                    world <- newCreation >>= withPublicScripts
                    (tx, registry@(RegistryIdentity _ stateName)) <-
                        createRegistry world >>= either (fail . show) pure
                    mintedOf tx
                        `shouldMatchList` [ (statePolicy (crState world), stateName, 1)
                                          , (statePolicy (crState world), locatorTokenName registry, 1)
                                          , (requestPolicy (crRequest world), configurationTokenName registry, 1)
                                          ]

            it
                "creates one configuration record at the request address, holding its token alone, with the parameters inline"
                $ do
                    world <- newCreation >>= withPublicScripts
                    (tx, registry) <- createRegistry world >>= either (fail . show) pure
                    let policy = requestPolicy (crRequest world)
                        name = configurationTokenName registry
                        records = [out | out <- outputsOf tx, tokenQuantity policy name out == 1]
                    length records `shouldBe` 1
                    case records of
                        [found] -> do
                            assetsOf found `shouldBe` [(policy, name, 1)]
                            (inlineDatum found >>= decodeConfiguration) `shouldBe` Just parameters
                        _ -> expectationFailure "not exactly one record"

            it
                "pays its way: value is conserved, outputs hold their minimum, collateral is declared"
                $ do
                    world <- newCreation >>= withPublicScripts
                    (tx, _) <- createRegistry world >>= either (fail . show) pure
                    soundnessProblems world tx `shouldReturn` []

    describe "the creation carries the window the cleanup carries" $ do
        it
            "ends an hour past the tip, by the session's own conversion, and both validators still accept it"
            $ do
                world <- newCreation >>= withPublicScripts
                (tx, _) <- createRegistry world >>= either (fail . show) pure
                (now, later) <- withSession world hourPastTip
                later `shouldSatisfy` (> now)
                snd (validityOf tx) `shouldBe` Just later
                judge world tx >>= (`shouldSatisfy` everyScriptAccepts)

    describe "the two validators judge the same transaction" $ do
        it
            "the request validator refuses once the record sits at another address"
            $ do
                world <- newCreation >>= withPublicScripts
                (tx, registry) <- createRegistry world >>= either (fail . show) pure
                refused world (moveRecord world registry tx)

        it
            "the request validator refuses a creation whose state token is minted under another state validator than the one it is applied to"
            $ do
                genuine <- newCreation >>= withPublicScripts
                (control, _) <- createRegistry genuine >>= either (fail . show) pure
                judge genuine control >>= (`shouldSatisfy` everyScriptAccepts)
                other <- compiledUnapplied
                world <- newCreationAppliedOn (hashScript other) >>= withPublicScripts
                outcome <- createRegistry world
                case outcome of
                    Left refusal ->
                        T.pack (show refusal) `shouldSatisfy` T.isInfixOf "EvalFailure"
                    Right _ -> expectationFailure "the request validator accepted the creation"

        it
            "the request validator refuses a transaction that spends a configuration record beside an otherwise valid creation"
            $ do
                world <- newCreation >>= withPublicScripts
                (first, registry) <-
                    createRegistry world >>= either (fail . show) pure
                applyTx world first
                let policy = requestPolicy (crRequest world)
                    name = configurationTokenName registry
                    recordRef =
                        TxIn
                            (txIdTx first)
                            ( TxIx
                                ( fromIntegral
                                    (holderIndex policy name first)
                                )
                            )
                second <- withFreshSeed world 'f'
                (control, _) <- createRegistry second >>= either (fail . show) pure
                judge second control >>= (`shouldSatisfy` everyScriptAccepts)
                -- the spend of the configuration input is itself the purpose
                -- that is refused, whatever the mints say
                spent <- judge second (withSpentOutput recordRef control)
                spent `shouldSatisfy` refusedAt Spend

        it
            "the request validator refuses the spend of a configuration record in a transaction that mints nothing under the application"
            $ do
                world <- newCreation >>= withPublicScripts
                (first, registry) <-
                    createRegistry world >>= either (fail . show) pure
                applyTx world first
                let policy = requestPolicy (crRequest world)
                    name = configurationTokenName registry
                    recordRef =
                        TxIn
                            (txIdTx first)
                            ( TxIx
                                ( fromIntegral
                                    (holderIndex policy name first)
                                )
                            )
                second <- withFreshSeed world 'f'
                (control, _) <- createRegistry second >>= either (fail . show) pure
                -- the control: the creation itself is accepted by every script
                judge second control >>= (`shouldSatisfy` everyScriptAccepts)
                -- the spend alone: no mint, so no application mint can be the
                -- refusal, and only the spend purpose of the record is judged
                alone <-
                    judge second (withSpentOutput recordRef (withoutMint control))
                purposesRun alone `shouldBe` [(Spend, 1)]
                alone `shouldSatisfy` refusedAt Spend

        it
            "the request validator refuses once its redeemer names another seed"
            $ do
                world <- newCreation >>= withPublicScripts
                (tx, _) <- createRegistry world >>= either (fail . show) pure
                refused world (mapRedeemers (otherSeed (txInOf '9' 9)) tx)

    describe "a second configuration record" $ do
        it
            "stops the build: the request validator refuses the creation, which one record passes"
            $ do
                world <- newCreation >>= withPublicScripts
                single <- createRegistry world
                void single `shouldBe` Right ()
                references <- requestReferences world
                outcome <-
                    withSession world $ \session ->
                        buildGenesis
                            session
                            (crState world)
                            (crSeed world)
                            (requestPolicy (crRequest world))
                            (crBooker world)
                            references
                            ( \registry -> do
                                record world registry
                                record world registry
                            )
                case outcome of
                    Left (BuildFailed message) ->
                        T.unpack message `shouldContain` "EvalFailure (ConwayMinting"
                    Left other -> expectationFailure ("another refusal: " <> show other)
                    Right _ -> expectationFailure "the creation with two records was built"
  where
    record world registry =
        configurationCreate
            (crRequest world)
            network
            registry
            (crSeed world)
            parameters
    refused world tx = do
        judged <- judge world tx
        refusedBy judged `shouldBe` True

{- | The transaction with the configuration record at an address that is not
the request validator's.
-}
moveRecord :: Creation -> RegistryIdentity -> ConwayTx -> ConwayTx
moveRecord world registry tx =
    mapOutput
        ( holderIndex
            (requestPolicy (crRequest world))
            (configurationTokenName registry)
            tx
        )
        (\out -> out & addrTxOutL .~ keyAddress 0x66)
        tx

{- | Name another seed in the request validator's redeemer, and leave the
state policy's redeemer as it is.
-}
otherSeed :: TxIn -> a -> PLC.Data -> PLC.Data
otherSeed seed _ = \case
    PLC.List [PLC.Constr 0 [_, output]] ->
        PLC.List [PLC.Constr 0 [seedData seed, output]]
    other -> other
