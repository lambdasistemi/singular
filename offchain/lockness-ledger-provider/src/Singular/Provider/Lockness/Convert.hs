{- |
Module      : Singular.Provider.Lockness.Convert
Description : Ledger values and haskell-lockness values
License     : Apache-2.0

haskell-lockness names chain things with plain bytes and keeps ledger
objects as the bytes it received; these are the two directions between them
and the ledger's types.
-}
module Singular.Provider.Lockness.Convert
    ( toAsset
    , toPolicy
    , toScriptHash
    , toAddress
    , toInput
    , fromInput
    , toTxId
    , fromTxId
    , fromOutput
    , fromEntry
    ) where

import Cardano.Crypto.Hash.Class (hashFromBytes, hashToBytes)
import Cardano.Ledger.Address (serialiseAddr)
import Cardano.Ledger.Api.Tx.Out (TxOut)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Binary (decCBOR, decodeFullDecoder)
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Hashes
    ( ScriptHash (..)
    , extractHash
    , unsafeMakeSafeHash
    )
import Cardano.Ledger.Mary.Value (AssetName (..), PolicyID (..))
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Data.ByteString.Lazy qualified as LBS
import Data.ByteString.Short qualified as SBS
import Data.Text (Text)
import Data.Text qualified as Text
import Lockness.Seam.Objects qualified as O
import Singular.Registry.Ledger (Addr)
import Singular.Registry.LedgerProvider (Asset)

toScriptHash :: ScriptHash -> O.ScriptHash
toScriptHash (ScriptHash h) = O.ScriptHash (hashToBytes h)

toPolicy :: PolicyID -> O.PolicyId
toPolicy (PolicyID (ScriptHash h)) = O.PolicyId (hashToBytes h)

toAsset :: Asset -> O.Asset
toAsset (policy, AssetName name) =
    O.Asset (toPolicy policy) (O.AssetName (SBS.fromShort name))

toAddress :: Addr -> O.Address
toAddress = O.Address . serialiseAddr

toTxId :: TxId -> O.TxId
toTxId (TxId key) = O.TxId (hashToBytes (extractHash key))

fromTxId :: O.TxId -> Either Text TxId
fromTxId (O.TxId bytes) =
    maybe
        (Left "the provider named a transaction id that is not 32 bytes")
        (Right . TxId . unsafeMakeSafeHash)
        (hashFromBytes bytes)

toInput :: TxIn -> O.TxInput
toInput (TxIn key (TxIx index)) =
    O.TxInput (toTxId key) (fromIntegral index)

fromInput :: O.TxInput -> Either Text TxIn
fromInput (O.TxInput key index)
    | index > 0xffff =
        Left "the provider named an output index no transaction has"
    | otherwise = do
        identity <- fromTxId key
        pure (TxIn identity (TxIx (fromIntegral index)))

-- | The ledger's reading of the output bytes the provider holds.
fromOutput :: O.Output -> Either Text (TxOut ConwayEra)
fromOutput (O.Output bytes) =
    either
        (Left . ("an output does not decode: " <>) . Text.pack . show)
        Right
        ( decodeFullDecoder
            (eraProtVerHigh @ConwayEra)
            "TxOut"
            decCBOR
            (LBS.fromStrict bytes)
        )

fromEntry
    :: O.OutputEntry -> Either Text (TxIn, TxOut ConwayEra)
fromEntry (O.OutputEntry input output) =
    (,) <$> fromInput input <*> fromOutput output
