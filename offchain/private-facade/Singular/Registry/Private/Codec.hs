{- |
Module      : Singular.Registry.Private.Codec
Description : Text forms of ledger values for the development tools
License     : Apache-2.0

The hex and bech32 text forms the private facade, the development-network
tool and the tests write and read.
-}
module Singular.Registry.Private.Codec
    ( txIdHex
    , policyHex
    , assetNameHex
    , renderAddress
    , parseAddress
    , renderRewardAccount
    , parseRewardAccount
    ) where

import Cardano.Crypto.Hash.Class (hashToTextAsHex)
import Cardano.Ledger.Address
    ( AccountAddress (..)
    , Addr
    , decodeAddrEither
    , deserialiseAccountAddress
    , getNetwork
    , serialiseAccountAddress
    , serialiseAddr
    )
import Cardano.Ledger.BaseTypes (Network (..))
import Cardano.Ledger.Hashes (ScriptHash (..), extractHash)
import Cardano.Ledger.Mary.Value (AssetName (..), PolicyID (..))
import Cardano.Ledger.TxIn (TxId (..))
import Codec.Binary.Bech32 qualified as Bech32
import Control.Monad (unless)
import Data.ByteString (ByteString)
import Data.ByteString.Base16 qualified as Base16
import Data.ByteString.Short qualified as SBS
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE

-- | Hex of a transaction id.
txIdHex :: TxId -> Text
txIdHex (TxId h) = hashToTextAsHex (extractHash h)

-- | Hex of a policy id.
policyHex :: PolicyID -> Text
policyHex (PolicyID (ScriptHash h)) = hashToTextAsHex h

-- | Hex of an asset name.
assetNameHex :: AssetName -> Text
assetNameHex (AssetName n) = TE.decodeUtf8 (Base16.encode (SBS.fromShort n))

-- | The bech32 text of an address.
renderAddress :: Addr -> Text
renderAddress a = bech32 hrp (serialiseAddr a)
  where
    hrp = case getNetwork a of
        Mainnet -> "addr"
        Testnet -> "addr_test"

-- | An address from its bech32 text.
parseAddress :: Text -> Either Text Addr
parseAddress t = do
    (hrp, bytes) <- unbech32 t
    unless (hrp `elem` ["addr", "addr_test"]) $
        Left ("not an address: " <> hrp)
    either (Left . T.pack) Right (decodeAddrEither bytes)

-- | The bech32 text of a reward account.
renderRewardAccount :: AccountAddress -> Text
renderRewardAccount account@(AccountAddress network _) =
    bech32 hrp (serialiseAccountAddress account)
  where
    hrp = case network of
        Mainnet -> "stake"
        Testnet -> "stake_test"

-- | A reward account from its bech32 text.
parseRewardAccount :: Text -> Either Text AccountAddress
parseRewardAccount t = do
    (hrp, bytes) <- unbech32 t
    unless (hrp `elem` ["stake", "stake_test"]) $
        Left ("not a stake address: " <> hrp)
    maybe
        (Left "not a reward account")
        Right
        (deserialiseAccountAddress bytes)

bech32 :: Text -> ByteString -> Text
bech32 hrp bytes = case Bech32.humanReadablePartFromText hrp of
    Right part ->
        Bech32.encodeLenient part (Bech32.dataPartFromBytes bytes)
    Left e -> error ("Singular.Registry.Private.Codec: " <> show e)

unbech32 :: Text -> Either Text (Text, ByteString)
unbech32 t = case Bech32.decodeLenient t of
    Left e -> Left (T.pack (show e))
    Right (hrp, dat) -> case Bech32.dataPartToBytes dat of
        Just bytes ->
            Right (Bech32.humanReadablePartToText hrp, bytes)
        Nothing -> Left "bech32 data part is not bytes"
