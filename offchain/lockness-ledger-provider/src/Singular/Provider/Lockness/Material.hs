{- |
Module      : Singular.Provider.Lockness.Material
Description : Transactions rebuilt from the four parts a provider supplies
License     : Apache-2.0

haskell-lockness supplies a transaction as its body, witnesses, auxiliary
data and validity flag. This module rebuilds the bytes a block carries from
them, decodes those bytes as a Conway transaction that must be the one
named, and reads transactions by their exact ids, which the walk of a token
and the read by id share.
-}
module Singular.Provider.Lockness.Material
    ( transactionBytes
    , decodeMaterial
    , isScriptValid
    , archivedTransactions
    ) where

import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx (isValidTxL, txIdTx)
import Cardano.Ledger.Binary (decCBOR, decodeFullAnnotator)
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.TxIn (TxId)
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (unless)
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NE
import Data.Text (Text)
import Data.Text qualified as Text
import Lens.Micro ((^.))
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Reader (ReadRefusal, Reader)
import Lockness.Seam.Reader qualified as R
import Singular.Provider.Lockness.Convert (toTxId)
import Singular.Registry.LedgerProvider
    ( ArchivedTransaction (..)
    , HistoryFailure (..)
    , ReadFailure
    , TransactionLookup (..)
    )

-- | The bytes of a transaction as a block's four parts make it.
transactionBytes :: O.TxMaterial -> ByteString
transactionBytes
    ( O.TxMaterial
            (O.TransactionBody body)
            (O.WitnessSet witnesses)
            auxiliary
            isValid
        ) =
        BS.concat
            [ BS.singleton 0x84
            , body
            , witnesses
            , BS.singleton (if isValid then 0xf5 else 0xf4)
            , maybe
                (BS.singleton 0xf6)
                (\(O.AuxiliaryData bytes) -> bytes)
                auxiliary
            ]

-- | The transaction of the material, which must be the one named.
decodeMaterial
    :: TxId -> O.TxMaterial -> Either HistoryFailure ConwayTx
decodeMaterial key material = do
    tx <-
        first (mismatch . Text.pack . show) $
            decodeFullAnnotator
                (eraProtVerHigh @ConwayEra)
                "ConwayTx"
                decCBOR
                (LBS.fromStrict (transactionBytes material))
    unless (txIdTx tx == key) $
        Left (mismatch "the transaction supplied is not the one named")
    pure tx
  where
    mismatch :: Text -> HistoryFailure
    mismatch = HistoryMaterialMismatch key

-- | Whether the flag the transaction's bytes carry says its scripts passed.
isScriptValid :: ConwayTx -> Bool
isScriptValid tx = tx ^. isValidTxL == IsValid True

{- | The transactions of the asked ids from one read of the provider's
archive, an entry per asked position in the asked order. The reader refuses
an answer of the wrong length or with a body that is not the asked id's; an
id the archive does not hold is an entry, not a refusal, and bytes that are
not the transaction asked refuse the whole read.
-}
archivedTransactions
    :: (ReadRefusal -> ReadFailure)
    -> Reader p
    -> NonEmpty TxId
    -> IO (Either HistoryFailure (NonEmpty TransactionLookup))
archivedTransactions failed reader asked = do
    answered <- R.transactions reader (NE.map toTxId asked)
    pure $ do
        answer <- first (HistoryReadFailure . failed) answered
        traverse (uncurry entry) (NE.zip asked (O.answerValue answer))
  where
    entry key = \case
        O.TransactionNotFound -> Right (NotHeldByArchive key)
        O.TransactionFound material -> do
            tx <- decodeMaterial key material
            pure . HeldByArchive $
                ArchivedTransaction
                    { archivedId = key
                    , archivedCbor = transactionBytes material
                    , archivedTx = tx
                    , archivedScriptValid = isScriptValid tx
                    }
