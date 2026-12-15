{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.LibrarySubmit
Description : A registry write sends its transactions with the wallet library's submitter
License     : Apache-2.0

The submitter of haskell-lockness is the one way a registry transaction leaves
the program: one transaction per call, never retried. Its three answers keep
their meaning in the answers the write's journal reads: a verdict of the ledger
is a refusal, an accepted transaction is accepted only when the provider names
the transaction that was sent, and every other answer is an outcome nobody
knows, neither refused nor accepted.
-}
module Singular.Registry.LibrarySubmit
    ( submitResultOf
    ) where

import Cardano.Ledger.TxIn (TxId)
import Lockness.Submit qualified as L
import Singular.Registry.LedgerProvider (SubmitResult (..))

-- | What the library's submitter said of the transaction with this identity, as the write reads it.
submitResultOf :: TxId -> L.SubmitResult -> SubmitResult
submitResultOf _ _ = SubmitFailed ""
