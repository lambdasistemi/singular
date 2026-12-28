{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Application.OpenDatum.Requests.Pending
Description : Return a pending registration by time: reclaim and cleanup
License     : Apache-2.0

A pending registration that nobody folds is spent by time. Inside the reclaim
window the refund address takes the whole request back; once the window has
ended anyone returns the deposit to the refund address and keeps the rest.
Both burn the approval the registration holds.
-}
module Singular.Application.OpenDatum.Requests.Pending
    ( buildReclaim
    , buildCleanup
    , bookedRegistry
    ) where

import Control.Exception (throwIO)
import Control.Monad (when)
import Control.Monad.Trans.Class (lift)
import Control.Monad.Trans.Except (ExceptT (..), runExceptT, throwE)
import Data.Map.Strict qualified as Map
import Lens.Micro ((^.))

import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Api.Tx.Out (addrTxOutL, coinTxOutL)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Credential (Credential (..))
import Cardano.Ledger.Keys (KeyHash (..))
import Cardano.Ledger.Mary.Value (AssetName, MaryValue (..))
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Tx.Build qualified as Tx
import Cardano.Tx.Ledger (ConwayTx)

import Singular.Application.OpenDatum.Requests.Assemble
    ( Payer (..)
    , assembleTransaction
    , holdsOnly
    , inlineDatumOf
    , noUsableWindow
    , readOutputs
    , resolvePayer
    , tipSlot
    , usualSpan
    , validityFromTip
    , windowFromTip
    )
import Singular.Application.OpenDatum.Requests.Records
    ( AsData (..)
    , MintAction (..)
    , RegistrationData (..)
    , SpendAction (..)
    , approvalNameOf
    , decodeRegistration
    , mintRedeemer
    , spendRedeemer
    )
import Singular.Application.OpenDatum.Requests.Refusal
    ( Operation (..)
    , Refusal (..)
    )
import Singular.Application.OpenDatum.Requests.Script
    ( RequestScript
    , referenceOutputs
    , requestPolicy
    , requestScriptHash
    , useScript
    )
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.Ledger (ConwayEra, TxOut)
import Singular.Registry.LedgerProvider
    ( OutputQuery (..)
    , ReadFailure (..)
    , Session
    )
import Singular.Registry.SessionIO
    ( ceilingSlot
    , floorSlot
    )
import Singular.Registry.TrieState (RegistryIdentity)

{- | A pending registration read from the chain: the output, the
registration its datum carries and the approval token it holds.
-}
data Held = Held
    { heldOutput :: TxOut ConwayEra
    , heldRegistration :: RegistrationData
    , heldApproval :: AssetName
    }

{- | Spend a pending registration inside its reclaim window: the whole request
value goes to the refund address, which signs; the approval is burned. The
payer is the refund address, whose one signature funds the transaction and
authorises the reclaim, and collects the change.
-}
buildReclaim
    :: Session NoWitness IO
    -> RequestScript
    -> TxIn
    -- ^ The pending registration
    -> Addr
    -- ^ The payer
    -> IO (Either Refusal ConwayTx)
buildReclaim session script pending payerAddress = runExceptT $ do
    held <- ExceptT (readPending session script pending)
    let registration = heldRegistration held
    refundKey <- case rdRefundAddress registration of
        Addr _ (KeyHashObj key) _ -> pure key
        _ -> throwE RefundAddressIsScript
    case payerAddress of
        Addr _ (KeyHashObj key) _
            | key == refundKey -> pure ()
            | otherwise -> throwE PayerIsNotRefundAddress
        _ -> throwE PayerIsNotAKey
    payer <- ExceptT (resolvePayer session payerAddress)
    now <- lift (tipSlot session)
    opens <- lift (ceilingSlot session (rdProcessDeadline registration))
    closes <- lift (floorSlot session (rdReclaimEnd registration))
    when (now < opens) $ throwE (WindowNotOpen Reclaim)
    upper <-
        lift (validityFromTip session now closes)
            >>= maybe (throwE (WindowClosed Reclaim)) pure
    scriptOutputs <- ExceptT (referenceOutputs session script)
    let Coin request = heldOutput held ^. coinTxOutL
        KeyHash refundHash = refundKey
        funding = payerFunding payer
    ExceptT $
        assembleTransaction
            session
            [funding, (pending, heldOutput held)]
            scriptOutputs
            payerAddress
            ( do
                _ <- Tx.spendScript pending (AsData (spendRedeemer OwnerReclaim))
                burnApproval script held
                useScript script
                _ <-
                    Tx.payTo
                        (rdRefundAddress registration)
                        (MaryValue (Coin request) mempty)
                Tx.requireSignature (KeyHash refundHash)
                Tx.validFrom now
                Tx.validTo upper
                Tx.collateral (fst funding)
            )

{- | Spend a pending registration after its reclaim window: the deposit goes
to the refund address, the rest of the request value to the payer; the
approval is burned. Anyone may build it.
-}
buildCleanup
    :: Session NoWitness IO
    -> RequestScript
    -> TxIn
    -- ^ The pending registration
    -> Addr
    -- ^ The payer
    -> IO (Either Refusal ConwayTx)
buildCleanup session script pending payerAddress = runExceptT $ do
    held <- ExceptT (readPending session script pending)
    let registration = heldRegistration held
    payer <- ExceptT (resolvePayer session payerAddress)
    now <- lift (tipSlot session)
    opens <- lift (ceilingSlot session (rdReclaimEnd registration))
    when (now < opens) $ throwE (WindowNotOpen Cleanup)
    (_, upper) <-
        lift (windowFromTip session usualSpan)
            >>= maybe (throwE (BuildFailed noUsableWindow)) pure
    scriptOutputs <- ExceptT (referenceOutputs session script)
    let funding = payerFunding payer
    ExceptT $
        assembleTransaction
            session
            [funding, (pending, heldOutput held)]
            scriptOutputs
            payerAddress
            ( do
                _ <- Tx.spendScript pending (AsData (spendRedeemer ExpiredCleanup))
                burnApproval script held
                useScript script
                _ <-
                    Tx.payTo
                        (rdRefundAddress registration)
                        (MaryValue (Coin (rdDeposit registration)) mempty)
                Tx.validFrom now
                Tx.validTo upper
                Tx.collateral (fst funding)
            )

-- | Burn the approval a pending registration holds.
burnApproval :: RequestScript -> Held -> Tx.TxBuild q e ()
burnApproval script held =
    Tx.mint
        (requestPolicy script)
        (Map.singleton (heldApproval held) (-1))
        (AsData (mintRedeemer [ApprovalBurn]))

{- | The registry the pending registration at an output was booked in; nothing
for an output that is no pending registration of the script.
-}
bookedRegistry
    :: RequestScript -> TxOut ConwayEra -> Maybe RegistryIdentity
bookedRegistry script =
    fmap (rdRegistry . heldRegistration) . asPending script

{- | An output as a pending registration: at the address of the script,
holding the approval its datum commits, with the registration inline.
Anything else is no pending registration.
-}
asPending :: RequestScript -> TxOut ConwayEra -> Maybe Held
asPending script output = case output ^. addrTxOutL of
    Addr net (ScriptHashObj hash) _
        | hash == requestScriptHash script -> do
            registration <- inlineDatumOf output >>= decodeRegistration net
            approval <- approvalNameOf registration
            if holdsOnly (requestPolicy script) approval output
                then Just (Held output registration approval)
                else Nothing
    _ -> Nothing

-- | The pending registration at an output of the chain.
readPending
    :: Session NoWitness IO
    -> RequestScript
    -> TxIn
    -> IO (Either Refusal Held)
readPending session script pending =
    readOutputs session (AtTxIn pending) >>= \case
        Left (MissingOutput _) -> pure (Left (PendingNotFound pending))
        Left failure -> throwIO failure
        Right [(_, output)] ->
            pure
                ( maybe
                    (Left (NotAPendingRegistration pending))
                    Right
                    (asPending script output)
                )
        Right _ -> pure (Left (PendingNotFound pending))
