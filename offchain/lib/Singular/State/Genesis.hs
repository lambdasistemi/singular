{- |
Module      : Singular.State.Genesis
Description : Create a registry: spend a seed, mint the state token, write the empty root
License     : Apache-2.0

The genesis transaction spends a seed and mints, under the state script, the
one state token named from the seed and the application the registry is opened
with and the one locator token named from that registry. It creates the state
output, which holds the state token at the address of the state script with the
empty root, and the locator output, which holds the locator token at the same
address with the seed and the application as its datum. It ends an hour from the tip, so that a
creation the chain never took can be proved excluded. The application adds its
own steps to the same transaction (for open datum, the registry's
configuration record and the mint of its token, which the state script
requires), and the registry the transaction creates is returned with it.
-}
module Singular.State.Genesis
    ( buildGenesis
    ) where

import Control.Monad.Except (ExceptT (..), runExceptT, throwError)
import Control.Monad.IO.Class (liftIO)
import Data.Map.Strict qualified as Map
import PlutusTx.Builtins.Internal (BuiltinData (..))

import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Mary.Value
    ( MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Tx.Build qualified as Tx
import Cardano.Tx.Ledger (ConwayTx)

import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.Ledger (ConwayEra, TxOut)
import Singular.Registry.LedgerProvider (Session)
import Singular.Registry.SessionIO (outputsAt)
import Singular.Registry.TrieState
    ( RegistryIdentity (..)
    , StatePolicyId (..)
    )
import Singular.Registry.TxBuilder.Internal
    ( emptyRoot
    , scriptHashBytes
    )
import Singular.State.Assemble
    ( Payer (..)
    , Program
    , assembleTransaction
    , noUsableWindow
    , resolvePayer
    , usualSpan
    , windowFromTip
    )
import Singular.State.Preimage (locatorTokenName, stateTokenName)
import Singular.State.Records
    ( genesisRedeemer
    , locatorDatum
    , stateDatum
    )
import Singular.State.Refusal (Refusal (..))
import Singular.State.Script
    ( StateScript (..)
    , referenceOutputs
    , stateAddress
    , statePolicy
    , stateScriptHash
    , useScript
    )

{- | Build the genesis transaction of the registry the seed creates, opened with
the application. The payer funds it and holds the seed. The application's steps receive the registry
being created and add their outputs and mints to the same transaction. The
outputs that carry the application's code, when it is referenced and not
attached, are priced with the state script's, so that the fee covers every
reference script the transaction names.
-}
buildGenesis
    :: Session NoWitness IO
    -> StateScript
    -> TxIn
    -- ^ The seed: an unspent output of the payer, spent by the genesis
    -> PolicyID
    -- ^ The application the registry is opened with: its policy, 28 bytes
    -> Addr
    -- ^ The payer: fee, collateral and change
    -> [(TxIn, TxOut ConwayEra)]
    {- ^ The outputs that carry the application's code, already checked, when
    it is referenced
    -}
    -> (RegistryIdentity -> Program ())
    -- ^ The application's steps of the creation
    -> IO (Either Refusal (ConwayTx, RegistryIdentity))
buildGenesis session script seed (PolicyID applicationHash) payerAddress applicationReferences application = runExceptT $ do
    payer <- ExceptT (resolvePayer session payerAddress)
    owned <- liftIO (outputsAt session payerAddress)
    seedOutput <-
        maybe (throwError (SeedNotAtPayer seed)) pure (lookup seed owned)
    scriptOutputs <-
        ExceptT (referenceOutputs session (ssScript script) (ssSource script))
    upper <-
        liftIO (windowFromTip session usualSpan)
            >>= maybe (throwError (BuildFailed noUsableWindow)) (pure . snd)
    let applicationBytes = scriptHashBytes applicationHash
        name = stateTokenName seed applicationBytes
        policy = statePolicy script
        registry =
            RegistryIdentity
                (StatePolicyId (scriptHashBytes (stateScriptHash script)))
                name
        locatorName = locatorTokenName registry
        funding = payerFunding payer
        spent = (seed, seedOutput) : [funding | fst funding /= seed]
        token assetName =
            MaryValue
                (Coin 0)
                (MultiAsset (Map.singleton policy (Map.singleton assetName 1)))
    tx <-
        ExceptT $
            assembleTransaction
                session
                spent
                (scriptOutputs <> applicationReferences)
                payerAddress
                ( do
                    _ <-
                        Tx.payTo'
                            (stateAddress (payerNetwork payer) script)
                            (token name)
                            (BuiltinData (stateDatum emptyRoot))
                    _ <-
                        Tx.payTo'
                            (stateAddress (payerNetwork payer) script)
                            (token locatorName)
                            ( BuiltinData
                                (locatorDatum seed applicationBytes)
                            )
                    Tx.mint
                        policy
                        (Map.fromList [(name, 1), (locatorName, 1)])
                        ( BuiltinData
                            (genesisRedeemer seed applicationBytes)
                        )
                    useScript (ssScript script) (ssSource script)
                    application registry
                    Tx.validTo upper
                    Tx.collateral (fst funding)
                )
    pure (tx, registry)
