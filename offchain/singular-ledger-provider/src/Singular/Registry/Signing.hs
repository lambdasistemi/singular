{-# LANGUAGE DataKinds #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.Registry.Signing
Description : Payment-key witnesses and signed transaction capability
License     : Apache-2.0

Signing changes only the witness set. The body and its transaction identity
are preserved. The constructor stays private: submission capabilities accept
only a transaction passed through this payment-key signing boundary.
-}
module Singular.Registry.Signing
    ( SignedTx
    , signTx
    , signTxWithKey
    , signedTx
    ) where

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , SignedDSIGN (..)
    , rawDeserialiseSigDSIGN
    , rawDeserialiseVerKeyDSIGN
    )
import Cardano.Ledger.Api.Tx (addrTxWitsL, bodyTxL, witsTxL)
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Keys
    ( KeyRole (..)
    , VKey (..)
    , WitVKey (..)
    , asWitness
    )
import Cardano.Tx.Ledger (ConwayTx)
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Lens.Micro ((%~), (&), (^.))
import Singular.Registry.Wallet (Wallet (..), walletFromSignKey)

-- | A transaction carrying a witness from the key that signed its body.
newtype SignedTx = SignedTx ConwayTx

{- | The verification-key witness the wallet signs for a transaction: the
wallet signs the bytes of the body, as the ledger holds them, and the
witness is made of the raw key and signature it answers. Pure.
-}
walletWitness :: Wallet -> ConwayTx -> WitVKey Witness
walletWitness wallet tx =
    WitVKey
        (asWitness (VKey vkey))
        (SignedDSIGN signature)
  where
    (rawKey, rawSignature) =
        walletSignBody
            wallet
            (serialize' (eraProtVerHigh @ConwayEra) (tx ^. bodyTxL))
    vkey =
        fromMaybe
            (error "walletWitness: the wallet's key is not a verification key")
            (rawDeserialiseVerKeyDSIGN rawKey)
    signature =
        fromMaybe
            (error "walletWitness: the wallet's signature is not a signature")
            (rawDeserialiseSigDSIGN rawSignature)

{- | Add the wallet's witness, preserving the body and other witnesses.

This is the signing hook of a registry write for a program that carries the
write's reads and submission itself (a deployment runtime): hand it the
'Wallet' of the signer. A key file's wallet is @openKeyFileWallet@ of the
network magic and the file's path (Singular.CLI.Session); a vault's wallet
comes from the key the wallet library opens, by @walletOfOpenedKey@ of the
network magic and that key, and is also the wallet an opened vault holds
(@SignerVaultOpened (OpenedVault wallet)@).
The wallet signs body bytes inside itself; no key leaves it.
-}
signTx :: Wallet -> ConwayTx -> SignedTx
signTx wallet tx =
    SignedTx
        (tx & witsTxL . addrTxWitsL %~ Set.insert (walletWitness wallet tx))

-- | The signed ledger transaction, for identity and durable journalling.
signedTx :: SignedTx -> ConwayTx
signedTx (SignedTx tx) = tx

{- | Add the witness of a bare signing key, for the harnesses that hold a
genesis key and no wallet: the same witness 'signTx' adds for a wallet of
that key.
-}
signTxWithKey :: SignKeyDSIGN Ed25519DSIGN -> ConwayTx -> SignedTx
signTxWithKey key = signTx (walletFromSignKey 42 key)
