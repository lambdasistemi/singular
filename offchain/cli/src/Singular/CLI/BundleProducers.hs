{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.CLI.BundleProducers
Description : The producing transactions a staged run's bundle carries
License     : Apache-2.0

A version 2 bundle carries the transactions that produced every output its
transactions spend, put up as collateral or read as reference inputs, so that
the rules of a signer run on it with no network. This module owns which
transactions those are ('producerIdsOf', pure) and how they are read through
the session ('readProducers').

The producers of a run are exactly the distinct transactions, other than the
run's own, that made an output one of its transactions uses. A transaction
the session cannot supply is a named refusal that carries its id: there is no
bundle without it.
-}
module Singular.CLI.BundleProducers
    ( -- * Which transactions
      producerIdsOf

      -- * Reading them
    , readProducers
    , producerOfArchived
    , ProducerRefusal (..)
    , renderProducerRefusal
    ) where

import Cardano.Crypto.Hash (hashToBytes)
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , inputsTxBodyL
    , referenceInputsTxBodyL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..))
import Cardano.Ledger.Core (extractHash)
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Producer (..)
    , bodyIdentity
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( TextEnvelope (..)
    , hexText
    )
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (toList)
import Data.List (intercalate)
import Data.List.NonEmpty (nonEmpty)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Lens.Micro ((^.))
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.LedgerProvider
    ( ArchivedTransaction (..)
    , HistoryFailure
    , Session (..)
    , TransactionLookup (..)
    )

{- | The ids of the transactions that produced what a run's transactions
use: the spent inputs, the collateral and the reference inputs of each, in
the order the run builds them, each id once, the run's own transactions left
out. Deterministic: the same run names the same ids in the same order.
-}
producerIdsOf :: [ConwayTx] -> [TxId]
producerIdsOf run =
    nubOrd
        [ produced
        | tx <- run
        , TxIn produced _ <- usedBy tx
        , produced `Set.notMember` own
        ]
  where
    own = Set.fromList (txIdTx <$> run)
    usedBy tx =
        toList (tx ^. bodyTxL . inputsTxBodyL)
            <> toList (tx ^. bodyTxL . collateralInputsTxBodyL)
            <> toList (tx ^. bodyTxL . referenceInputsTxBodyL)

-- | Why the producers of a run cannot be had. Each names what it concerns.
data ProducerRefusal
    = -- | the session's archive does not hold the transaction
      ProducerNotHeld TxId
    | -- | the transaction read of these ids failed
      ProducerReadFailed [TxId] HistoryFailure
    | -- | the archive served a transaction that cannot stand as a producer
      ProducerUnusable TxId Text
    deriving stock (Eq, Show)

-- | The refusal in words, naming the transaction it concerns.
renderProducerRefusal :: ProducerRefusal -> String
renderProducerRefusal = \case
    ProducerNotHeld produced ->
        "the provider does not hold the transaction "
            <> idText produced
            <> ", which made an output the bundle's transactions use: "
            <> "no bundle is written without it"
    ProducerReadFailed asked failure ->
        "the transactions "
            <> intercalate ", " (idText <$> asked)
            <> ", which made outputs the bundle's transactions use, cannot be read: "
            <> show failure
    ProducerUnusable produced why ->
        "the transaction "
            <> idText produced
            <> " cannot stand as a producer of the bundle: "
            <> T.unpack why
  where
    idText (TxId h) = hexText (hashToBytes (extractHash h))

{- | The producers of the named transactions, read by id through the session
in one read, in the order asked. Nothing is read for no id.
-}
readProducers
    :: Session NoWitness IO
    -> [TxId]
    -> IO (Either ProducerRefusal [Producer])
readProducers session ids = case nonEmpty ids of
    Nothing -> pure (Right [])
    Just asked ->
        transactions session asked <&> \case
            Left failure ->
                Left (ProducerReadFailed (toList asked) failure)
            Right found -> traverse entry (toList found)
  where
    entry = \case
        NotHeldByArchive produced -> Left (ProducerNotHeld produced)
        HeldByArchive archived -> producerOfArchived archived
    (<&>) = flip fmap

{- | The producer an archived transaction makes: its complete bytes as the
archive served them, and the hash of its body as its identity. A transaction
whose scripts failed made none of its outputs and is refused.
-}
producerOfArchived
    :: ArchivedTransaction -> Either ProducerRefusal Producer
producerOfArchived archived
    | not (archivedScriptValid archived) =
        Left
            ( ProducerUnusable
                (archivedId archived)
                invalidReason
            )
    | identity /= asked =
        Left
            ( ProducerUnusable
                (archivedId archived)
                "its body does not hash to the id it was read by"
            )
    | otherwise =
        Right
            Producer
                { producerIdentity = identity
                , producerEnvelope =
                    TextEnvelope
                        { envelopeType = "Tx ConwayEra"
                        , envelopeDescription = "Ledger Cddl Format"
                        , envelopeCborHex =
                            T.pack (hexText (archivedCbor archived))
                        }
                }
  where
    invalidReason = case archivedTx archived ^. bodyTxL . collateralReturnTxBodyL of
        SJust _ ->
            "the chain lists it as invalid: its outputs were never made, "
                <> "only its collateral return was, and a bundle cannot use that"
        SNothing ->
            "the chain lists it as invalid, so it made no output"
    identity = bodyIdentity (archivedTx archived)
    TxId h = archivedId archived
    asked = hashToBytes (extractHash h)
