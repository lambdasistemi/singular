{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.Registry.LibrarySubmit
Description : A registry write sends its transactions with the wallet library's submitter
License     : Apache-2.0

The submitter of haskell-lockness, reached through the wallet library's chain
backend, is the one way a registry transaction leaves the program: one
transaction per call, never retried. Its three answers keep their meaning in
the answers the write's journal reads: a verdict of the ledger is a refusal, an
accepted transaction is accepted only when the provider names the transaction
that was sent, and every other answer is an outcome nobody knows, neither
refused nor accepted.
-}
module Singular.Registry.LibrarySubmit
    ( libraryProvider
    , librarySubmission
    , submitResultOf
    ) where

import Cardano.Crypto.Hash.Class (hashToBytes)
import Cardano.Ledger.Api.Tx (txIdTx)
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Hashes (extractHash)
import Cardano.Ledger.TxIn (TxId (..))
import Cardano.Wallet.Tools.Wallet.Backend qualified as Lib
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding.Error (lenientDecode)
import Lockness.Seam.Objects qualified as O
import Lockness.Submit qualified as L
import Singular.Registry.LedgerProvider (SubmitResult (..))
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.Signing (SignedTx, signedTx)

-- | The write's provider settings as the wallet library reads them.
libraryProvider :: ProviderSettings -> Lib.ProviderSettings
libraryProvider settings =
    Lib.ProviderSettings
        { Lib.koiosUrl = providerUrl settings
        , Lib.koiosTokenFile = providerTokenFile settings
        , Lib.koiosNetworkTime = providerTimeDirectory settings
        , Lib.koiosMagic = providerMagic settings
        }

{- | Send a signed transaction with the library's submitter: the bytes the
ledger holds for it, once, and what the submitter said of it as the write reads
it. A failure the submitter did not turn into an answer is an outcome nobody
knows.
-}
librarySubmission
    :: ProviderSettings -> IO (SignedTx -> IO SubmitResult)
librarySubmission settings = do
    backend <- Lib.koiosChainBackend (libraryProvider settings)
    pure $ \signed -> do
        let transaction = signedTx signed
            sent =
                L.SignedTransaction
                    (serialize' (eraProtVerHigh @ConwayEra) transaction)
        Lib.trySync (L.submitTx (Lib.chainSubmitter backend) sent) >>= \case
            Left failure -> pure (SubmitUncertain (showFailure failure))
            Right answer -> pure (submitResultOf (txIdTx transaction) answer)
  where
    showFailure = Text.pack . show

-- | What the library's submitter said of the transaction with this identity, as the write reads it.
submitResultOf :: TxId -> L.SubmitResult -> SubmitResult
submitResultOf own = \case
    L.Submitted (O.TxId named)
        | named == ownBytes -> SubmitAccepted own
        | otherwise ->
            SubmitUncertain
                "the provider named another transaction than the one sent"
    L.Rejected answer -> SubmitRefused (decodeUtf8With lenientDecode answer)
    L.NotKnown why -> SubmitUncertain why
  where
    TxId ownHash = own
    ownBytes = hashToBytes (extractHash ownHash)
