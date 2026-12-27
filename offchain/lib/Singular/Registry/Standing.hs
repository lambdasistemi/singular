{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE TupleSections #-}

{- | Reading where one transaction stands on the chain of one acquired session,
and whether its window is shut. What follows from either is the caller's.
-}
module Singular.Registry.Standing
    ( Standing (..)
    , Place
    , placesOf
    , standingOf
    , includedStanding
    , windowShut
    , windowClosed
    , windowMargin
    ) where

import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Api.Tx
    ( bodyTxL
    , outputsTxBodyL
    , txIdTx
    , vldtTxBodyL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Word (Word64)
import Lens.Micro ((^.))
import Singular.Registry.Evidence (Evidenced (..), value)
import Singular.Registry.LedgerProvider
import Singular.Registry.SessionServices qualified as Services

data Standing
    = -- | included, and its scripts are shown to have succeeded
      Succeeded ChainPoint Word64
    | -- | included with failed scripts: its collateral was taken
      Failed ChainPoint Word64
    | -- | included, and the provider shows no script result
      Unshown ChainPoint Word64
    | -- | not on the chain; these of the inputs it spends are unspent there
      OffChain [TxIn]
    deriving stock (Eq, Show)

{- | Where the chain has a transaction: the point and confirmations of its
block, or, when the chain does not have it, the inputs it spends that are
unspent there.
-}
type Place = Either [TxIn] (ChainPoint, Word64)

{- | The place of each transaction, in the order given, their identities asked
together. A failed read of the inclusion or of an input is a failure of the
whole answer: nothing follows from data that is missing.

A caller that judges a window reads the tip first, in the same session: an
input seen unspent after a tip past the window was unspent when no later block
could take the transaction.
-}
placesOf
    :: (Monad m)
    => Session w m
    -> [ConwayTx]
    -> m (Either ReadFailure [Place])
placesOf _ [] = pure (Right [])
placesOf session txs =
    inclusion session (map txIdTx txs) >>= \case
        Left failure -> pure (Left failure)
        Right (Evidenced statuses _)
            | length statuses == length txs ->
                sequence <$> mapM place (zip txs statuses)
            | otherwise ->
                pure
                    ( Left
                        ( BackendReadFailure
                            "the inclusion answer does not match what was asked"
                        )
                    )
  where
    place (_, IncludedAt point confirmations) =
        pure (Right (Right (point, confirmations)))
    place (tx, NotOnChain) =
        fmap (\live -> Left [i | (i, True) <- live]) . sequence
            <$> mapM
                (\i -> fmap (i,) <$> unspentIn session i)
                (spentInputsOf tx)

{- | A transaction's standing: its place, and for one the chain has, whether
its scripts succeeded.

A script result is shown by the first output being unspent, since a
transaction whose scripts failed creates only its collateral return, at the
index after its outputs; that needs a body with at least one output.
Otherwise it is the validity the provider's archive holds.
-}
standingOf
    :: (Monad m) => Session w m -> ConwayTx -> Place -> m Standing
standingOf _ _ (Left live) = pure (OffChain live)
standingOf session tx (Right (point, confirmations)) =
    (\shown -> shown point confirmations) <$> result
  where
    result = do
        landed <- case toList (tx ^. bodyTxL . outputsTxBodyL) of
            [] -> pure (Right False)
            _ : _ -> unspentIn session (TxIn (txIdTx tx) (TxIx 0))
        case landed of
            Right True -> pure Succeeded
            _ ->
                transactions session (txIdTx tx :| []) >>= \case
                    Right (HeldByArchive held :| [])
                        | archivedScriptValid held -> pure Succeeded
                        | otherwise -> pure Failed
                    _ -> pure Unshown

{- | 'standingOf' for a transaction the chain has, keeping a read that was
not answered apart from a script result the provider does not show. A
caller that must not take a failed read for a missing result asks this one.
-}
includedStanding
    :: (Monad m)
    => Session w m
    -> ConwayTx
    -> ChainPoint
    -> Word64
    -> m (Either HistoryFailure Standing)
includedStanding session tx point confirmations = do
    first <- case toList (tx ^. bodyTxL . outputsTxBodyL) of
        [] -> pure (Right False)
        _ : _ -> unspentIn session (TxIn (txIdTx tx) (TxIx 0))
    case first of
        Right True -> shown Succeeded
        _ ->
            transactions session (txIdTx tx :| []) >>= \case
                Left failure -> pure (Left failure)
                Right (HeldByArchive held :| [])
                    | archivedScriptValid held -> shown Succeeded
                    | otherwise -> shown Failed
                -- the history has no result: the output that would have
                -- shown one has to have been read
                Right _ -> case first of
                    Left failure -> pure (Left (HistoryReadFailure failure))
                    Right _ -> shown Unshown
  where
    shown standing = pure (Right (standing point confirmations))

unspentIn
    :: (Monad m) => Session w m -> TxIn -> m (Either ReadFailure Bool)
unspentIn session ref =
    outputs session (AtTxIn ref) >>= \case
        Right fact -> pure (Right (any ((== ref) . fst) (value fact)))
        Left (MissingOutput _) -> pure (Right False)
        Left failure -> pure (Left failure)

{- | How long after the slot that ends a transaction's validity a window is
still open: the provider's index of outputs may trail the chain by that much,
so an output that is on its way is not given up.
-}
windowMargin :: Integer
windowMargin = 120000

{- | Whether the transaction can no longer be included. Only a window whose end
is a resolved upper slot can be closed: once the chain has shown a block at or
after that slot, no later block can take the transaction, and the margin for
the output index has elapsed on the clock. A window made of the clock alone is
never closed, and neither is one the chain has not passed.
-}
windowClosed :: Bool -> Integer -> Integer -> Integer -> Bool
windowClosed resolved now deadline observedMs =
    resolved && now >= deadline && observedMs >= deadline - windowMargin

{- | 'windowClosed' for a body, from its upper slot, a tip and the clock in
milliseconds. A body without an upper slot, or one whose slot has no time, is
not closed.
-}
windowShut
    :: (Monad m)
    => Session w m
    -> Integer
    -> TipObservation
    -> ConwayTx
    -> m Bool
windowShut session now tip tx =
    case invalidHereafter (tx ^. bodyTxL . vldtTxBodyL) of
        SNothing -> pure False
        SJust upper ->
            Services.slotStart session upper >>= \case
                Left _ -> pure False
                Right start ->
                    pure
                        ( windowClosed
                            True
                            now
                            (start + windowMargin)
                            (toInteger (observedBlockTime tip) * 1000)
                        )
