{- |
Module      : Singular.Testing.Transactions
Description : Deterministic transaction values for tests
License     : Apache-2.0
-}
module Singular.Testing.Transactions
    ( signedTransaction
    , txIdOfByte
    ) where

import Cardano.Crypto.DSIGN (genKeyDSIGN)
import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Crypto.Seed (mkSeedFromBytes)
import Cardano.Ledger.Api.Tx (mkBasicTx)
import Cardano.Ledger.Api.Tx.Body (mkBasicTxBody)
import Cardano.Ledger.Hashes (unsafeMakeSafeHash)
import Cardano.Ledger.TxIn (TxId (..))
import Data.ByteString qualified as BS
import Data.Maybe (fromMaybe)
import Data.Word (Word8)

import Singular.Registry.Signing (SignedTx, signTxWithKey)

{- | An empty transaction with a real witness from a deterministic test key.
It exercises signed serialization, not ledger acceptance or funding.
-}
signedTransaction :: SignedTx
signedTransaction =
    signTxWithKey
        (genKeyDSIGN (mkSeedFromBytes (BS.replicate 32 1)))
        (mkBasicTx mkBasicTxBody)

-- | A transaction id of 32 copies of one byte.
txIdOfByte :: Word8 -> TxId
txIdOfByte b =
    TxId . unsafeMakeSafeHash . fromMaybe (error "txIdOfByte") $
        hashFromBytes (BS.replicate 32 b)
