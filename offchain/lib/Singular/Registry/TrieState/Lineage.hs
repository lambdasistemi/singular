{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NamedFieldPuns #-}
{-# LANGUAGE TypeApplications #-}

-- | Fresh, session-bound public replay. No nodes or selections survive a read.
module Singular.Registry.TrieState.Lineage
    ( lineageTrieState
    , lineageTrieStateObserved
    , publicHistory
    ) where

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx (bodyTxL, isValidTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body (outputsTxBodyL)
import Cardano.Ledger.Api.Tx.Out (TxOut)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Binary (decCBOR, decodeFullAnnotator)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value (PolicyID (..))
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (foldM, unless)
import Control.Monad.State.Strict (runState)
import Data.ByteString.Lazy qualified as BSL
import Data.Foldable (toList)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text qualified as T
import Lens.Micro ((^.))
import MPF.Backend.Pure (emptyMPFInMemoryDB)
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider qualified as LP
import Singular.Registry.Replay
    ( Replayed (..)
    , replayLineage
    , replayedLineage
    )
import Singular.Registry.Trie.Pure (stateTrie)
import Singular.Registry.TrieState.Core (snapshotObserved)
import Singular.Registry.TrieState.Types

lineageTrieState :: (Monad m) => LP.Session w m -> TrieState m
lineageTrieState session = lineageTrieStateObserved session (const (pure ()))

lineageTrieStateObserved
    :: (Monad m)
    => LP.Session w m
    -> (TrieObservation -> m ())
    -> TrieState m
lineageTrieStateObserved session emit = TrieState select accept
  where
    select chosen use
        | pointSession point /= LP.sessionId session
            || pointBinding point /= LP.sessionBinding session =
            pure (Left (StaleState who Nothing NoSelection))
        | otherwise =
            publicHistory session who >>= \case
                Left why -> pure (Left why)
                Right (resolved, transactions) -> do
                    let (answer, nodes) =
                            runState
                                ( replayLineage
                                    stateTrie
                                    who
                                    (pointOutput point)
                                    (trieSelectionRoot chosen)
                                    resolved
                                    transactions
                                )
                                emptyMPFInMemoryDB
                    case answer of
                        Left why -> pure (Left why)
                        Right replayed@Replayed{replayedFolds} -> do
                            emit (Selected chosen)
                            Right
                                <$> use
                                    ( snapshotObserved
                                        emit
                                        chosen
                                        nodes
                                        (CompleteFromCreate (length replayedFolds))
                                        (Just (replayedLineage replayed))
                                    )
      where
        who = trieSelectionIdentity chosen
        point = trieSelectionPoint chosen
    -- Inclusion is established by the caller. It creates no cache, so the
    -- next selection must obtain and replay public history again.
    accept (ObservedFold from to _) = do
        emit (FoldAccepted from to)
        pure (Right ())

{- | The public history of a registry's state token, read from a session as
the token's path back to its mint: the outputs it resolves and the
transactions oldest first, checked against what the provider claims of them.
The replay of either line starts from it.
-}
publicHistory
    :: (Monad m)
    => LP.Session w m
    -> RegistryIdentity
    -> m (Either TrieFailure (Map TxIn (TxOut ConwayEra), [ConwayTx]))
publicHistory session who = case assetOf who of
    Nothing -> pure (Left (WrongRegistry who Nothing UnknownRegistry))
    Just asset ->
        LP.tokenPath session asset [] >>= \case
            Left failure -> pure (Left (providerRefusal who failure))
            Right path -> pure (checkSteps who (LP.pathSteps path))

assetOf :: RegistryIdentity -> Maybe LP.Asset
assetOf (RegistryIdentity (StatePolicyId policy) name) =
    (,name) . PolicyID . ScriptHash <$> hashFromBytes policy

checkSteps
    :: RegistryIdentity
    -> [LP.HistoricalTransaction]
    -> Either TrieFailure (Map TxIn (TxOut ConwayEra), [ConwayTx])
checkSteps who steps = do
    (resolved, reversed) <- foldM transaction (Map.empty, []) steps
    pure (resolved, reverse reversed)
  where
    transaction (resolved, transactions) record = do
        tx <- decode record
        let produced =
                zipWith
                    (\index output -> (TxIn (txIdTx tx) (TxIx index), output))
                    [0 ..]
                    (toList (tx ^. bodyTxL . outputsTxBodyL))
        unless (produced == LP.createdOutputs record) $
            mismatch record "created outputs disagree with transaction CBOR"
        after <-
            foldM
                merge
                resolved
                (LP.spentOutputs record <> LP.referenceOutputs record <> produced)
        pure (after, tx : transactions)
    decode record = do
        tx <-
            either
                ( \why ->
                    mismatch
                        record
                        ("transaction CBOR cannot be decoded: " <> T.pack (show why))
                )
                Right
                ( decodeFullAnnotator
                    (eraProtVerHigh @ConwayEra)
                    "ConwayTx"
                    decCBOR
                    (BSL.fromStrict (LP.historicalCbor record))
                )
        unless
            (tx == LP.historicalTx record && txIdTx tx == LP.historicalId record)
            $ mismatch record "transaction body or identity disagrees with CBOR"
        unless ((tx ^. isValidTxL == IsValid True) == LP.scriptValid record) $
            mismatch record "script validity disagrees with CBOR"
        pure tx
    mismatch record message =
        Left
            ( providerRefusal
                who
                (LP.HistoryMaterialMismatch (LP.historicalId record) message)
            )
    merge resolved (input, output) = case Map.lookup input resolved of
        Just old
            | old /= output ->
                Left
                    ( HistoryIncomplete
                        who
                        (Just (inputId input))
                        (ConflictingResolution input)
                    )
        _ -> Right (Map.insert input output resolved)

inputId :: TxIn -> TxId
inputId (TxIn tx _) = tx

providerRefusal
    :: RegistryIdentity -> LP.HistoryFailure -> TrieFailure
providerRefusal who failure = HistoryIncomplete who transaction (ProviderHistoryFailure failure)
  where
    transaction = case failure of
        LP.HistoryReadFailure (LP.MissingOutput input) -> Just (inputId input)
        LP.HistoryReadFailure (LP.ConflictingOutput input) -> Just (inputId input)
        LP.HistoryDependencyCycle (tx NE.:| _) -> Just tx
        LP.MissingInBlockParent tx _ -> Just tx
        LP.DuplicateSpend input -> Just (inputId input)
        LP.HistoryMaterialMismatch tx _ -> Just tx
        LP.HistoryTransactionUnavailable tx -> Just tx
        _ -> Nothing
