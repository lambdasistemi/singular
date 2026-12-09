{- |
Module      : Singular.Application.OpenDatum.WorldAgreement
Description : A session world's several-reference read agrees with its exact read
License     : Apache-2.0

A fixture world that answers an output reference supplies the
several-reference read over its own exact read. For a reference the world
holds and one it does not, the read equals the answer assembled from the
exact reads of the same session and splits the two as the world holds them.
-}
module Singular.Application.OpenDatum.WorldAgreement
    ( agreesOnHeldAndAbsent
    , neighbourAbsent
    ) where

import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Data.List.NonEmpty (NonEmpty (..))
import Singular.Registry.Evidence (Evidenced (..), NoWitness)
import Singular.Registry.LedgerProvider
    ( ReferencedOutputs (..)
    , Session (..)
    )
import Singular.Registry.StubSession (referencedFromExactReads)
import Test.Hspec (Expectation, shouldBe)

{- | A reference no world holds: the same producing transaction, an output
index far past what any fixture transaction has.
-}
neighbourAbsent :: TxIn -> TxIn
neighbourAbsent (TxIn producer (TxIx index)) = TxIn producer (TxIx (index + 77))

{- | The batch read equals the exact reads of the same session over one held
and one absent reference, and the world holds the first and lacks the
second: the agreement is not an agreement on nothing.
-}
agreesOnHeldAndAbsent
    :: Session NoWitness IO -> TxIn -> TxIn -> Expectation
agreesOnHeldAndAbsent session held absent = do
    let ask = held :| [absent]
    exact <- referencedFromExactReads (outputs session) ask
    batch <- referencedOutputs session ask
    fmap (map fst . liveOutputs . value) exact `shouldBe` Right [held]
    fmap (missingReferences . value) exact `shouldBe` Right [absent]
    fmap value batch `shouldBe` fmap value exact
