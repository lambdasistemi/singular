{-# LANGUAGE LambdaCase #-}

-- | Journal rollback and exclusion decisions from a transaction's standing.
module Singular.CLI.Recovery (rollbackEvidence, excludedBy) where

import Singular.CLI.Receipt (SubmissionCase (..))
import Singular.Registry.Ledger (TxIn)
import Singular.Registry.Standing (Standing (..))

{- | The unspent inputs that show a transaction whose latest case is
included rolled back; nothing for any other case or standing.
-}
rollbackEvidence :: Maybe SubmissionCase -> Standing -> Maybe [TxIn]
rollbackEvidence = \case
    Just CaseIncluded -> \case
        OffChain found@(_ : _) -> Just found
        _ -> Nothing
    _ -> const Nothing

{- | The unspent inputs that show an unresolved transaction can never be
included: it is not on the chain, an input it spends is unspent and its
window is shut. A window without an upper bound never is.
-}
excludedBy
    :: Bool -> Maybe SubmissionCase -> Standing -> Maybe [TxIn]
excludedBy shut c standing = case (c, standing) of
    (Just open, OffChain found@(_ : _))
        | shut, open `elem` unresolvedCases -> Just found
    _ -> Nothing
  where
    unresolvedCases =
        [CaseAcknowledged, CaseUnknown, CaseTimeout, CaseRolledBack]
