{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.State.Assemble
Description : What the state builders share: the payer, the chain reads and the assembly
License     : Apache-2.0

A state transaction is built from facts read before it is built: the payer's
funding output, the outputs it spends or reads, and the slot the chain has
reached. This module reads the payer, answers an output query without losing
the difference between an absent output and a failed read, picks a validity
interval that starts at the tip, and hands a transaction program to the
transaction builder with the session's own script evaluator, so a script the
validator refuses stops the build.
-}
module Singular.State.Assemble
    ( -- * Programs
      NoQuery
    , Program

      -- * The payer
    , Payer (..)
    , PayerFault (..)
    , findPayer
    , resolvePayer
    , resolvePayerReserving

      -- * Reading the chain
    , readOutputs
    , inlineDatumOf
    , holdsOnly
    , tipSlot
    , validityFromTip
    , windowFromTip
    , usualSpan
    , noUsableWindow

      -- * Assembly
    , assemble
    , assembleTransaction
    , assembleReserving
    ) where

import Control.Exception (Exception, throwIO, try)
import Control.Monad (guard)
import Data.Bifunctor (first)
import Data.ByteString.Lazy qualified as LBS
import Data.Either (lefts)
import Data.Foldable (toList)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Void (Void)
import Lens.Micro ((&), (.~), (^.))
import PlutusCore.Data qualified as PLC
import PlutusCore.Evaluation.Machine.ExBudget
    ( ExRestrictingBudget (..)
    )
import PlutusCore.Evaluation.Machine.Exception qualified as Machine
import PlutusLedgerApi.Common qualified as Plutus
import UntypedPlutusCore.Evaluation.Machine.Cek qualified as Cek

import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Alonzo.Plutus.Evaluate
    ( TransactionScriptFailure (..)
    )
import Cardano.Ledger.Alonzo.Scripts (AsIx)
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..))
import Cardano.Ledger.Api.PParams (ppMaxTxExUnitsL, ppMaxTxSizeL)
import Cardano.Ledger.Api.Scripts.Data
    ( Data (..)
    , Datum (..)
    , binaryDataToData
    )
import Cardano.Ledger.Api.Tx (bodyTxL, witsTxL)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( addrTxOutL
    , coinTxOutL
    , datumTxOutL
    , getMinCoinTxOut
    , valueTxOutL
    )
import Cardano.Ledger.Api.Tx.Wits (rdmrsTxWitsL)
import Cardano.Ledger.BaseTypes (Network)
import Cardano.Ledger.Binary (serialize)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway.Scripts (ConwayPlutusPurpose)
import Cardano.Ledger.Conway.TxBody (treasuryDonationTxBodyL)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Credential (Credential (..))
import Cardano.Ledger.Keys (KeyHash (..), KeyRole (Guard))
import Cardano.Ledger.Mary.Value
    ( AssetName
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID
    )
import Cardano.Ledger.Plutus.ExUnits (ExUnits (..))
import Cardano.Ledger.Tools (addDummyWitsTx)
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Balance (BalanceError (..))
import Cardano.Tx.Build qualified as Tx
import Cardano.Tx.Deposits (bodyDepositDelta)
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Tx.Witnesses (estimatedKeyWitnessCount)

import Singular.Registry.Evidence (Evidenced (..), NoWitness)
import Singular.Registry.Ledger (ConwayEra, PParams, TxOut)
import Singular.Registry.LedgerProvider
    ( OutputQuery
    , Outputs
    , ReadFailure
    , Session (..)
    , TipObservation (..)
    )
import Singular.Registry.NetworkTime (NetworkTimeFailure (..))
import Singular.Registry.SessionIO
    ( outputsAt
    , parameters
    , validityUpper
    )
import Singular.Registry.SessionIO qualified as Services
import Singular.Registry.TxBuilder.Publication
    ( adaOnlyOut
    , selectFunding
    )
import Singular.Registry.Wallet (bech32Address)
import Singular.State.Refusal
    ( CapacityLimit (..)
    , Missing (..)
    , Refusal (..)
    , Shortfall (..)
    , capacityMessage
    , shortfallMessage
    )

{- | No queries. A state transaction reads the chain before it is built,
never while it is.
-}
data NoQuery a

-- | A transaction program as the state builders write it.
type Program = Tx.TxBuild NoQuery Void

{- | The payer of a transaction: the key that signs it, and the ADA-only output
that funds it and secures it as collateral.
-}
data Payer = Payer
    { payerNetwork :: Network
    , payerKey :: KeyHash Guard
    , payerFunding :: (TxIn, TxOut ConwayEra)
    }

-- | Why an address cannot pay for a transaction.
data PayerFault
    = -- | It holds no ADA-only output to fund and secure a transaction.
      NoFunding
    | -- | Its payment credential is a script, which cannot sign.
      NotAKey
    deriving stock (Eq, Show)

{- | The payer at an address: refused when the address is not a key's, or when
it holds no ADA-only output to fund and secure a transaction.
-}
findPayer
    :: Session NoWitness IO -> Addr -> IO (Either PayerFault Payer)
findPayer = findPayerReserving []

-- | Select funding without spending outputs reserved for a later transaction.
findPayerReserving
    :: [TxIn]
    -> Session NoWitness IO
    -> Addr
    -> IO (Either PayerFault Payer)
findPayerReserving reserved session address = case address of
    Addr net (KeyHashObj (KeyHash key)) _ -> do
        known <- outputsAt session address
        pure $ case selectFunding
            Nothing
            [entry | entry@(ref, _) <- known, ref `notElem` reserved] of
            Left _ -> Left NoFunding
            Right funding -> Right (Payer net (KeyHash key) funding)
    _ -> pure (Left NotAKey)

-- | The payer at an address, with the refusal of the state builders.
resolvePayer
    :: Session NoWitness IO -> Addr -> IO (Either Refusal Payer)
resolvePayer = resolvePayerReserving []

{- | The payer of a publication that must leave the reserved outputs unspent
for a later transaction. Selection still uses the session's actual wallet
outputs and the ordinary ADA-only funding rule.
-}
resolvePayerReserving
    :: [TxIn]
    -> Session NoWitness IO
    -> Addr
    -> IO (Either Refusal Payer)
resolvePayerReserving reserved session address =
    first refusal <$> findPayerReserving reserved session address
  where
    refusal = \case
        NoFunding -> PayerHasNoFunding
        NotAKey -> PayerIsNotAKey

{- | The outputs the session answers a query with. An absent exact reference
comes back as a 'ReadFailure' for the caller to name; any other failure is for
the caller to throw.
-}
readOutputs
    :: Session NoWitness IO -> OutputQuery -> IO (Either ReadFailure Outputs)
readOutputs session query = fmap value <$> outputs session query

-- | The inline datum of an output.
inlineDatumOf :: TxOut ConwayEra -> Maybe PLC.Data
inlineDatumOf output = case output ^. datumTxOutL of
    Datum binary -> let Data d = binaryDataToData binary in Just d
    _ -> Nothing

-- | The output holds this token once and nothing but ADA besides.
holdsOnly :: PolicyID -> AssetName -> TxOut ConwayEra -> Bool
holdsOnly policy name output =
    let MaryValue _ (MultiAsset assets) = output ^. valueTxOutL
    in  assets == Map.singleton policy (Map.singleton name 1)

-- | The slot the chain has reached.
tipSlot :: Session NoWitness IO -> IO SlotNo
tipSlot session = observedSlot <$> Services.tip session

{- | The last slot a transaction that starts at the tip can end before, when
it must end no later than @wanted@: nothing when the interval from the tip is
too short to be usable, and the nearer slot when the ledger's horizon is
nearer. The bound is exclusive, as a validity interval's end is.
-}
validityFromTip
    :: Session NoWitness IO -> SlotNo -> SlotNo -> IO (Maybe SlotNo)
validityFromTip session now wanted
    | toInteger (unSlotNo wanted) < toInteger (unSlotNo now) + 2 =
        pure Nothing
    | otherwise = do
        selected <- try (validityUpper session now (Just now) wanted)
        case selected of
            Right upper -> pure (Just upper)
            Left WindowTooShort{} -> pure Nothing
            Left failure -> throwIO (failure :: NetworkTimeFailure)

{- | The window of a transaction built now: from the tip to the end of a span
of the given milliseconds, cut where the ledger's horizon is nearer. Nothing
when the interval from the tip is too short to use. The one place a builder
turns a span of time into slots, so that no builder reads time another way.
-}
windowFromTip
    :: Session NoWitness IO -> Integer -> IO (Maybe (SlotNo, SlotNo))
windowFromTip session width = do
    now <- tipSlot session
    nowMs <- Services.slotStart session now
    wanted <- Services.floorSlot session (nowMs + width)
    fmap (now,) <$> validityFromTip session now wanted

{- | How long a transaction stays valid when its protocol gives it no window of
its own, in milliseconds: an hour from the tip.
-}
usualSpan :: Integer
usualSpan = 3_600_000

-- | Why a build stops when the interval from the tip is too short to use.
noUsableWindow :: Text
noUsableWindow = "no validity interval at the tip is usable"

{- | Build a transaction from a program. The session's own evaluator runs every
script, so a script the validator refuses stops the build with its message.
-}
assemble
    :: Session NoWitness IO
    -> [(TxIn, TxOut ConwayEra)]
    -- ^ The outputs the transaction spends
    -> [(TxIn, TxOut ConwayEra)]
    -- ^ The outputs it reads by reference
    -> Addr
    -- ^ Where the change goes
    -> Program ()
    -> IO (Either Text ConwayTx)
assemble session spent referenced change program =
    first message
        <$> assembleTransaction session spent referenced change program
  where
    message (BuildFailed reason) = reason
    message (CapacityExceeded limit) = capacityMessage limit
    message (WalletTooSmall short) = shortfallMessage short
    message other = Text.pack (show other)

-- The builder's evaluator callback carries strings. A private, narrowly caught
-- exception preserves typed capacity until the builder returns to our boundary.
newtype ProbeCapacity = ProbeCapacity CapacityLimit
    deriving stock (Show)

instance Exception ProbeCapacity

evaluate
    :: PParams ConwayEra
    -> Session NoWitness IO
    -> ConwayTx
    -> IO
        (Map.Map (ConwayPlutusPurpose AsIx ConwayEra) (Either String ExUnits))
evaluate protocol session tx = do
    results <- Services.evaluateTx session tx
    let failures = lefts (Map.elems results)
    case traverse (evaluationCapacity protocol) failures of
        Just (limit : _) -> throwIO (ProbeCapacity limit)
        _ -> pure (Map.map (either (Left . show) Right) results)

-- Only actual CEK exhaustion qualifies. A negative remaining budget records
-- work already attempted, not an estimate of the cost of finishing the script.
evaluationCapacity
    :: PParams ConwayEra
    -> TransactionScriptFailure ConwayEra
    -> Maybe CapacityLimit
evaluationCapacity protocol = \case
    ValidationFailure
        _
        ( Plutus.CekError
                ( Machine.ErrorWithCause
                        ( Machine.OperationalError
                                ( Cek.CekOutOfExError
                                        ( ExRestrictingBudget
                                                (Plutus.ExBudget (Plutus.ExCPU cpu) (Plutus.ExMemory mem))
                                            )
                                    )
                            )
                        _
                    )
            )
        _
        _
            | mem < 0 ->
                Just
                    (ExecutionMemory (memoryLimit - Plutus.fromSatInt mem) memoryLimit)
            | cpu < 0 ->
                Just (ExecutionSteps (stepLimit - Plutus.fromSatInt cpu) stepLimit)
    _ -> Nothing
  where
    ExUnits memory steps = protocol ^. ppMaxTxExUnitsL
    memoryLimit = toInteger memory
    stepLimit = toInteger steps

-- | The transaction of a program, with the refusal of the state builders.
assembleTransaction
    :: Session NoWitness IO
    -> [(TxIn, TxOut ConwayEra)]
    -> [(TxIn, TxOut ConwayEra)]
    -> Addr
    -> Program ()
    -> IO (Either Refusal ConwayTx)
assembleTransaction = assembleReserving []

{- | 'assembleTransaction' for a step that must leave these outputs unspent:
a refusal for a wallet too small counts only what the step may spend.
-}
assembleReserving
    :: [TxIn]
    -> Session NoWitness IO
    -> [(TxIn, TxOut ConwayEra)]
    -> [(TxIn, TxOut ConwayEra)]
    -> Addr
    -> Program ()
    -> IO (Either Refusal ConwayTx)
assembleReserving reserved session spent referenced change program = do
    protocol <- parameters session
    let run
            :: [(TxIn, TxOut ConwayEra)]
            -> IO
                (Either ProbeCapacity (Either (Tx.BuildError Void) ConwayTx))
        run inputs =
            try $
                Tx.build
                    (Tx.mkPParamsBound protocol)
                    (Tx.InterpretIO noQuery)
                    (evaluate protocol session)
                    inputs
                    referenced
                    change
                    program
    built <- run spent
    case built of
        Left (ProbeCapacity limit) -> pure (Left (CapacityExceeded limit))
        Right (Left failure@(Tx.BalanceFailed lacking))
            | Just missing <- missingFrom protocol lacking ->
                Left . WalletTooSmall <$> tooSmall missing
            | otherwise -> pure (Left (builderFailed failure))
        Right (Left failure) -> pure (Left (builderFailed failure))
        Right (Right tx)
            | Just limit <-
                capacityOf protocol (spent <> referenced) tx ->
                pure (Left (CapacityExceeded limit))
            -- the builder takes a change below its minimum; the ledger does
            -- not, so it is never signed
            | Just (held, least) <- changeBelowLeast protocol tx ->
                Left . WalletTooSmall <$> tooSmall (ChangeShort held least)
            | otherwise -> pure (Right tx)
  where
    noQuery :: NoQuery a -> IO b
    noQuery query = case query of {}
    builderFailed = BuildFailed . Text.pack . show
    lovelaceOf :: TxOut ConwayEra -> Integer
    lovelaceOf out = let Coin c = out ^. coinTxOutL in c
    {- What the failed build says is missing. For the collateral it names
    both figures. For the payment it names the fee and what the spent
    outputs hold, so the rest of what they must pay for is read from the
    program itself, summed as the builder sums it.
    -}
    missingFrom protocol = \case
        CollateralShortfall needed held ->
            Just (CollateralShort held needed)
        InsufficientFee (Coin fee) (Coin available) -> do
            let body = Tx.draft protocol program ^. bodyTxL
                Coin donated = body ^. treasuryDonationTxBodyL
                deposited = bodyDepositDelta protocol body
                paid =
                    sum (map lovelaceOf (toList (body ^. outputsTxBodyL)))
                short = fee + paid + deposited + donated - available
            guard (short > 0)
            Just (PaymentShort (Coin short))
        FeeNotConverged -> Nothing
    -- the change is the last output
    changeBelowLeast protocol tx =
        case reverse (toList (tx ^. bodyTxL . outputsTxBodyL)) of
            out : _
                | out ^. addrTxOutL == change
                , held <- out ^. coinTxOutL
                , least <- leastFor protocol out (Coin 0)
                , held < least ->
                    Just (held, least)
            _ -> Nothing
    -- the least of the output as it would be holding it
    leastFor :: PParams ConwayEra -> TxOut ConwayEra -> Coin -> Coin
    leastFor protocol out at =
        let wanted = getMinCoinTxOut protocol (out & coinTxOutL .~ at)
        in  if wanted <= at then at else leastFor protocol out wanted
    tooSmall missing = do
        atAddress <- outputsAt session change
        pure
            Shortfall
                { shortWallet = Text.pack (bech32Address change)
                , shortOutputs =
                    [ out ^. coinTxOutL
                    | (ref, out) <- atAddress
                    , ref `notElem` reserved
                    , adaOnlyOut out
                    ]
                , shortFunding =
                    [ out ^. coinTxOutL
                    | (_, out) <- spent
                    , out ^. addrTxOutL == change
                    ]
                , shortMissing = missing
                }

{- | Compare bytes including the required key witnesses, and declared execution
units, with the session's parameters. No builder message is interpreted as a
capacity refusal.
-}
capacityOf
    :: PParams ConwayEra
    -> [(TxIn, TxOut ConwayEra)]
    -> ConwayTx
    -> Maybe CapacityLimit
capacityOf protocol resolved tx
    | bytes > byteLimit = Just (TransactionSize bytes byteLimit)
    | memory > memoryLimit = Just (ExecutionMemory memory memoryLimit)
    | steps > stepLimit = Just (ExecutionSteps steps stepLimit)
    | otherwise = Nothing
  where
    -- The builder returns no key witnesses. Count the actual distinct keys
    -- needed by its body and spending/collateral inputs, as the balancer does.
    -- Ledger padding measures their complete encoding without altering the
    -- transaction returned to the signer, including witness-array boundaries.
    body = tx ^. bodyTxL
    requiredKeys =
        estimatedKeyWitnessCount
            body
            (Set.union (body ^. inputsTxBodyL) (body ^. collateralInputsTxBodyL))
            resolved
    submitted = addDummyWitsTx protocol tx requiredKeys []
    bytes =
        toInteger
            (LBS.length (serialize (eraProtVerHigh @ConwayEra) submitted))
    byteLimit = toInteger (protocol ^. ppMaxTxSizeL)
    ExUnits maxMemory maxSteps = protocol ^. ppMaxTxExUnitsL
    memoryLimit = toInteger maxMemory
    stepLimit = toInteger maxSteps
    Redeemers redeemers = tx ^. witsTxL . rdmrsTxWitsL
    budgets = map snd (Map.elems redeemers)
    memory = sum [toInteger used | ExUnits used _ <- budgets]
    steps = sum [toInteger used | ExUnits _ used <- budgets]
