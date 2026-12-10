{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Application.OpenDatum.WorldAgreementSpec
Description : Every fixture world that carries the read agrees with its exact read
License     : Apache-2.0

The worlds this package builds over the empty fixture session, and the
fixture helpers copied from the registry package, answer the
several-reference read as their own exact reads answer each reference.
-}
module Singular.Application.OpenDatum.WorldAgreementSpec (spec) where

import Cardano.Ledger.Api.PParams (emptyPParams)
import Cardano.Ledger.Api.Tx.Out (mkBasicTxOut)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Mary.Value (MaryValue (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Data.IORef (newIORef)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Singular.Application.OpenDatum.RequestWorld
    ( ada
    , keyAddress
    , newChain
    , txInOf
    )
import Singular.Application.OpenDatum.RequestWorld qualified as World
import Singular.Application.OpenDatum.StateTokenFixture qualified as Token
import Singular.Application.OpenDatum.WorldAgreement
    ( agreesOnHeldAndAbsent
    )
import Singular.Registry.Evidence (NoWitness, SessionId (..))
import Singular.Registry.Ledger (ConwayEra, TxOut)
import Singular.Registry.LedgerProvider
    ( Acquisition (..)
    , Network (..)
    , Outputs
    , Session
    , acquire
    )
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , advanceChain
    , newRawChain
    , rawChainProvider
    )
import Singular.Registry.SessionIO qualified as Services
import Singular.Registry.StubSession
    ( servingSessionWithId
    , stubSession
    , withAddressOutputs
    , withResolvedOutputs
    )
import Singular.Registry.SyntheticTime (syntheticTime)
import Test.Hspec

spec :: Spec
spec = describe
    "a session world that carries the read agrees with its exact read"
    $ do
        it "the request world" $ do
            chain <- newChain (SlotNo 1) world
            agreesOnHeldAndAbsent (World.chainSession chain) held absent
        it "the state-token fixture's chain" $ do
            logRef <- newIORef []
            let (key, _) = Map.findMin (Token.chainOutputs Token.honestChain)
                TxIn producer (TxIx index) = key
            agreesOnHeldAndAbsent
                (Token.chainSession logRef Token.honestChain)
                key
                (TxIn producer (TxIx (index + 7)))
        it "the fixture helper that resolves references" $
            agreesOnHeldAndAbsent resolving held absent
        it
            "the fixture helper that serves addresses, over one that resolves references"
            $ agreesOnHeldAndAbsent
                (withAddressOutputs (const (pure world)) resolving)
                held
                absent
        it "the serving fixture session, within its scope" $ do
            let (_, provider) =
                    servingSessionWithId (pure (SessionId "world-agreement")) resolving
            acquire
                provider
                (Latest (Network 42))
                (\session -> agreesOnHeldAndAbsent session held absent)
                >>= either (fail . show) pure
        it "the raw chain fixture" $ do
            raw <- newRawChain facts
            advanceChain raw id
            Services.withLatest (rawChainProvider raw) $ \session ->
                agreesOnHeldAndAbsent session held absent
  where
    held = txInOf '4' 0
    absent = txInOf '4' 1
    world :: Outputs
    world =
        [
            ( held
            , mkBasicTxOut (keyAddress 1) (MaryValue (ada 5) mempty)
                :: TxOut ConwayEra
            )
        ]
    resolving :: Session NoWitness IO
    resolving =
        withResolvedOutputs
            (\wanted -> pure [pair | pair@(r, _) <- world, Set.member r wanted])
            stubSession
    facts =
        ChainFacts
            { csNetwork = 42
            , csTip = Nothing
            , csPParams = emptyPParams
            , csUTxO = Map.fromList world
            , csRegistered = Set.empty
            , csNetworkTime = syntheticTime
            }
