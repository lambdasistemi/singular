-- Must compile: signTx is the way to a SignedTx.
module BySigning (signed) where

import Cardano.Tx.Ledger (ConwayTx)
import Singular.Registry.Signing (SignedTx, signTx)
import Singular.Registry.Wallet (Wallet)

signed :: Wallet -> ConwayTx -> SignedTx
signed = signTx
