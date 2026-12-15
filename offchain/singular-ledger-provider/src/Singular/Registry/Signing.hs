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
    , detachedWitness
    , signTx
    , signTxWithKey
    , walletWitness
    , signedTx
    , assembleSigned
    ) where

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , SignedDSIGN (..)
    , deriveVerKeyDSIGN
    , rawDeserialiseSigDSIGN
    , rawDeserialiseVerKeyDSIGN
    )
import Cardano.Ledger.Api.Tx (addrTxWitsL, bodyTxL, txIdTx, witsTxL)
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh, extractHash)
import Cardano.Ledger.Keys
    ( KeyRole (..)
    , VKey (..)
    , WitVKey (..)
    , asWitness
    , signedDSIGN
    )
import Cardano.Ledger.TxIn (TxId (..))
import Cardano.Tx.Ledger (ConwayTx)
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Lens.Micro ((%~), (&), (.~), (^.))
import Singular.Registry.Wallet (Wallet (..), walletFromSignKey)

-- | A transaction carrying a witness from the key that signed its body.
newtype SignedTx = SignedTx ConwayTx

{- | The verification-key witness of a transaction's body hash, signed
by the key: the same witness 'signTx' adds to a transaction's witness
set, detached, so the offline bundle-signing path can write it to its
own file. Pure.
-}
detachedWitness
    :: SignKeyDSIGN Ed25519DSIGN
    -> ConwayTx
    -> WitVKey Witness
detachedWitness key tx =
    let TxId bodyHash = txIdTx tx
    in  WitVKey
            (asWitness (VKey (deriveVerKeyDSIGN key)))
            (signedDSIGN key (extractHash bodyHash))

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
'Wallet' of the signer. A key file's wallet is @loadWallet@ of the file's
path; a vault's wallet comes from the key the wallet library opens, by
@walletOfOpenedKey@ of the network magic and that key, and is also the
wallet an opened vault holds (@SignerVaultOpened (OpenedVault wallet)@).
The wallet signs body bytes inside itself; no key leaves it.
-}
signTx :: Wallet -> ConwayTx -> SignedTx
signTx wallet tx =
    SignedTx
        (tx & witsTxL . addrTxWitsL %~ Set.insert (walletWitness wallet tx))

-- | The signed ledger transaction, for identity and durable journalling.
signedTx :: SignedTx -> ConwayTx
signedTx (SignedTx tx) = tx

{- | Assemble a signed transaction from a transaction and its verified
witnesses: the body bytes and identity of the transaction, with
exactly those witnesses — the key witnesses the envelope's
transaction already carries are replaced, not kept, so an envelope
holding a witness that was never supplied (another body's, or an
unneeded key's) does not smuggle it into the submission. The
witnesses must have been verified against the body beforehand — this
boundary adds them without signing and without verifying; the submit
command verifies first and reconstructs the key witnesses it hands
here.
-}
assembleSigned :: ConwayTx -> [WitVKey Witness] -> SignedTx
assembleSigned tx witnesses =
    SignedTx (tx & witsTxL . addrTxWitsL .~ Set.fromList witnesses)

{- | Add the witness of a bare signing key, for the harnesses that hold a
genesis key and no wallet: the same witness 'signTx' adds for a wallet of
that key.
-}
signTxWithKey :: SignKeyDSIGN Ed25519DSIGN -> ConwayTx -> SignedTx
signTxWithKey key = signTx (walletFromSignKey 42 key)
