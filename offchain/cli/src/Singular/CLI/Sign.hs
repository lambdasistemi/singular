{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.Sign
Description : The witnesses a wallet signs for the transactions of a staged bundle
License     : Apache-2.0

A registry write that signs from a vault stages its whole run as one bundle
and signs every member from the opened wallet before sending. This module
checks the bundle offline, requires the wallet's address among the bundle's
signers, and signs each body over its own hash. The signing command of the
program is the mounted wallet tree's; nothing here reads a vault or a
passphrase.
-}
module Singular.CLI.Sign
    ( SignRefusal (..)
    , renderSignRefusal
    , PlannedWitness (..)
    , witnessPlan
    , bundleWitnesses
    ) where

import Control.Monad (forM, unless)
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import Data.List.NonEmpty (toList)
import Data.Text qualified as Text

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , SignedDSIGN (..)
    , rawSerialiseSigDSIGN
    , rawSerialiseVerKeyDSIGN
    )
import Cardano.Ledger.Keys
    ( KeyRole (Witness)
    , VKey (..)
    , WitVKey (..)
    )

import Singular.Registry.Bundle
import Singular.Registry.Signing (walletWitness)
import Singular.Registry.Wallet
    ( Wallet
    , bech32Address
    , walletAddr
    , walletFromSignKey
    )

-- | Why signing a bundle was refused. None names a key.
data SignRefusal
    = -- | the bundle itself was refused, naming its own cause
      SignBundle BundleRefusal
    | {- | the wallet's address is not among the bundle's signers,
      naming the address; nothing is written
      -}
      SignVaultNotAmongSigners String
    deriving stock (Eq, Show)

-- | One line naming the refusal, carrying what it concerns and no secret.
renderSignRefusal :: SignRefusal -> String
renderSignRefusal = \case
    SignBundle refusal -> renderBundleRefusal refusal
    SignVaultNotAmongSigners address ->
        "the vault's address "
            <> address
            <> " is not among the bundle's signers"

{- | One witness to write: its file name, its envelope bytes and the
summary lines it adds to standard error.
-}
data PlannedWitness = PlannedWitness
    { plannedPath :: FilePath
    {- ^ the file name, the transaction's identity in hex with
    @.witness@ appended
    -}
    , plannedBytes :: ByteString
    -- ^ the witness envelope's JSON bytes
    , plannedSummary :: [String]
    -- ^ what standard error says about this transaction
    }
    deriving stock (Eq, Show)

{- | The pure core of the verb: the bundle's bytes and the opened
vault's key become the witnesses to write, or the first named refusal.
The bundle is decoded and checked, the vault's address is derived for
the bundle's network and must be among the signers, and each body's
witness is signed over its own hash. Pure.
-}
witnessPlan
    :: ByteString
    -> SignKeyDSIGN Ed25519DSIGN
    -> Either SignRefusal [PlannedWitness]
witnessPlan bytes key = do
    bundle <- first SignBundle (decodeBundle bytes)
    witnesses <-
        bundleWitnesses
            bundle
            (walletFromSignKey (bundleNetworkMagic bundle) key)
    pure
        [ PlannedWitness
            { plannedPath = hexText (bundleTxIdentity tx) <> ".witness"
            , plannedBytes = encodeTextEnvelope (witnessEnvelope witness)
            , plannedSummary = summaryOf bundle tx
            }
        | (tx, witness) <- zip (toList (bundleTransactions bundle)) witnesses
        ]

{- | The detached witness of every transaction of a checked, in-memory
bundle for the vault's key, in the bundle's order, or the first named
refusal: the bundle is checked, the vault's address is derived for the
bundle's network and must be among the signers, and each body's witness
is signed over its own hash. The witnesses @wallet sign@ writes, and the
ones the vault mode sends without a file. Pure.
-}
bundleWitnesses
    :: Bundle
    -> Wallet
    -> Either SignRefusal [DetachedWitness]
bundleWitnesses bundle wallet = do
    first SignBundle (checkBundle bundle)
    let address = bech32Address (walletAddr wallet)
    unless
        (address `elem` map Text.unpack (toList (bundleSigners bundle)))
        $ Left (SignVaultNotAmongSigners address)
    forM (toList (bundleTransactions bundle)) $ \tx ->
        case decodeTransactionEnvelope (bundleTxEnvelope tx) of
            Left _ ->
                Left
                    ( SignBundle
                        (BundleEnvelopeUndecodable (hexText (bundleTxIdentity tx)))
                    )
            Right transaction -> pure (witnessData (walletWitness wallet transaction))

-- | The witness as the envelope's data: the key and signature bytes.
witnessData :: WitVKey Witness -> DetachedWitness
witnessData (WitVKey (VKey verKey) (SignedDSIGN sig)) =
    DetachedWitness
        { detachedKeyBytes = rawSerialiseVerKeyDSIGN verKey
        , detachedSignatureBytes = rawSerialiseSigDSIGN sig
        }

-- | The vault's enterprise address for the network the bundle names.

{- | What standard error says about one transaction: its identity, its
deadline, the signers and the writer's claimed effects.
-}
summaryOf :: Bundle -> BundleTransaction -> [String]
summaryOf bundle tx =
    ( "signed "
        <> hexText (bundleTxIdentity tx)
        <> ", deadline "
        <> maybe "none" show (bundleTxDeadline tx)
        <> ", among "
        <> show (length (toList (bundleSigners bundle)))
        <> " signer addresses"
        <> maybe
            ""
            ( \token ->
                ", registry "
                    <> Text.unpack token
                    <> " (the name is the bundle writer's statement; submit is where the bundle meets the chain)"
            )
            (bundleStateToken bundle)
    )
        : map (("  effect: " <>) . Text.unpack) (bundleTxEffects tx)
