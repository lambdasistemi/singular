{- |
Module      : Singular.Registry.BundleInspection
Description : What a wallet owner checks in an unsigned bundle before signing it
License     : Apache-2.0

The transactions of a bundle are unsigned. Before they are signed, each one
is read against the chain it will leave for: the live protocol parameters,
the tip, and the outputs its inputs, reference inputs and collateral name.
A transaction of the bundle may spend what an earlier one of the same bundle
creates, so those outputs are laid over what the chain holds, in the bundle's
order.

Every check names one thing the owner would otherwise take on trust:

* @inputs-resolved@: every input, reference input and collateral input is a
  live output of the chain or an output an earlier transaction of the bundle
  creates, as the ledger applies it (a body whose validity flag is false
  creates only its collateral return); an output the chain holds the
  producing transaction of but does not return as live has no known value and
  is not resolved;
* @inputs-unspent@: none of the chain outputs it names is gone from the chain
  although the chain holds the transaction that made it, and no earlier
  transaction of the bundle spends it (a body whose validity flag is false
  spends only its collateral);
* @minimum-fee@: the fee is at least the minimum recomputed from the size the
  signed transaction will have (dummy witnesses of the expected key count),
  the execution prices and the bytes of the reference scripts it reads;
* @script-integrity@: the integrity hash the body states is the one
  recomputed from the live cost models of the languages it uses, its
  redeemers and its datums;
* @signed-size@: the signed size is within the transaction size limit;
* @execution-budget@: the redeemers' budgets are evaluated (none is the
  placeholder) and their total is within the transaction limits;
* @collateral@: a transaction with scripts names collateral within the limit
  at key addresses of the payer, whose net lovelace covers the percentage of
  the fee, carries no assets, and agrees with the total collateral the body
  states;
* @balance@: inputs and minted value equal outputs and fee, exactly;
* @payer@: the fee is paid from the payer's outputs and the collateral return
  goes back to the payer;
* @validity@: the validity upper bound is finite, is the deadline the bundle
  records, and is after the tip.

A check that cannot be computed because an input is not resolved fails; it is
never skipped. The module is pure: the chain is read elsewhere, once, into a
'ChainView'.
-}
module Singular.Registry.BundleInspection
    ( ChainView (..)
    , Verdict (..)
    , Finding (..)
    , TransactionReport (..)
    , Report (..)
    , checkNames
    , inspectBundle
    , inspectDecoded
    , reportPasses
    , reportValue
    ) where

import Cardano.Crypto.DSIGN
    ( SignedDSIGN (..)
    , rawDeserialiseSigDSIGN
    , rawDeserialiseVerKeyDSIGN
    )
import Cardano.Crypto.Hash.Class (hashToTextAsHex)
import Cardano.Ledger.Address (Addr (..), Withdrawals (..))
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Alonzo.PParams
    ( ppCollateralPercentageL
    , ppMaxCollateralInputsL
    , ppMaxTxExUnitsL
    )
import Cardano.Ledger.Alonzo.Scripts (ExUnits (..))
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..))
import Cardano.Ledger.Api
    ( PParams
    , addrTxWitsL
    , bodyTxL
    , certsTxBodyL
    , collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , datsTxWitsL
    , feeTxBodyL
    , inputsTxBodyL
    , isValidTxL
    , mintTxBodyL
    , outputsTxBodyL
    , ppMaxTxSizeL
    , rdmrsTxWitsL
    , referenceInputsTxBodyL
    , scriptIntegrityHashTxBodyL
    , totalCollateralTxBodyL
    , treasuryDonationTxBodyL
    , valueTxOutL
    , vldtTxBodyL
    , withdrawalsTxBodyL
    , witsTxL
    )
import Cardano.Ledger.Api.Tx (estimateMinFeeTx, sizeTxF, txIdTx)
import Cardano.Ledger.Api.Tx.Out (TxOut, addrTxOutL)
import Cardano.Ledger.BaseTypes (StrictMaybe (..), mkTxIxPartial)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Conway.Core (proposalProceduresTxBodyL)
import Cardano.Ledger.Conway.PParams ()
import Cardano.Ledger.Credential (Credential (..))
import Cardano.Ledger.Hashes (extractHash)
import Cardano.Ledger.Keys (VKey (..))
import Cardano.Ledger.Keys.WitVKey (WitVKey (..))
import Cardano.Ledger.Mary.Value
    ( MaryValue (..)
    , MultiAsset
    , filterMultiAsset
    , mapMaybeMultiAsset
    )
import Cardano.Ledger.Slot (SlotNo (..))
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Tx.Scripts
    ( computeScriptIntegrity
    , languagesUsedInTx
    , refScriptsSize
    )
import Cardano.Tx.Witnesses (estimatedKeyWitnessCount)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( decodeTransactionEnvelope
    )
import Data.Aeson (Value, object, (.=))
import Data.ByteString qualified as BS
import Data.Foldable (toList)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Word (Word64, Word8)
import Lens.Micro ((&), (.~), (^.))

{- | What the chain tells, read once before the inspection: the live
parameters, the tip, the live outputs the bundle names that the chain holds,
and the named outputs the chain no longer holds as live.
-}
data ChainView = ChainView
    { viewParams :: PParams ConwayEra
    , viewTipSlot :: SlotNo
    , viewOutputs :: Map TxIn (TxOut ConwayEra)
    {- ^ the named outputs the chain holds as live: the only ones the
    inspection takes for unspent
    -}
    , viewGone :: Set TxIn
    {- ^ the named outputs the chain does not hold as live although it
    holds the transaction that names them as produced: spent, or no such
    index. The provider does not tell the two apart.
    -}
    , viewPayers :: [Addr]
    -- ^ the addresses that must sign, as the bundle names them
    , viewReads :: [Text]
    -- ^ what was asked of the provider, in order, one line each
    }

-- | The outcome of one check.
data Verdict = Passed | Failed
    deriving stock (Eq, Show)

-- | One check of one transaction: its name, its verdict and the numbers behind it.
data Finding = Finding
    { findingName :: Text
    , findingVerdict :: Verdict
    , findingDetail :: Text
    }
    deriving stock (Eq, Show)

-- | One transaction of the bundle with its ten findings.
data TransactionReport = TransactionReport
    { reportPosition :: Int
    -- ^ the place in the bundle, from 1
    , reportIdentity :: Text
    , reportFindings :: [Finding]
    }
    deriving stock (Eq, Show)

-- | The whole inspection: the bundle's facts, what was read, and every transaction's findings.
data Report = Report
    { reportCommand :: Text
    , reportNetworkMagic :: Int
    , reportTipSlot :: SlotNo
    , reportReads :: [Text]
    , reportTransactions :: [TransactionReport]
    }
    deriving stock (Eq, Show)

-- | The names of the checks, in the order they are reported for each transaction.
checkNames :: [Text]
checkNames =
    [ "inputs-resolved"
    , "inputs-unspent"
    , "minimum-fee"
    , "script-integrity"
    , "signed-size"
    , "execution-budget"
    , "collateral"
    , "balance"
    , "payer"
    , "validity"
    ]

-- | Whether the report holds a transaction and every check of every transaction passed.
reportPasses :: Report -> Bool
reportPasses report =
    not (null transactions)
        && all
            ( \r ->
                map findingName (reportFindings r) == checkNames
                    && all ((== Passed) . findingVerdict) (reportFindings r)
            )
            transactions
  where
    transactions = reportTransactions report

{- | Every transaction of the bundle, in its order, against the chain view,
with the outputs of the earlier transactions of the bundle laid over it. A
transaction whose envelope does not decode is one failed finding for each
check.
-}
inspectBundle :: ChainView -> Bundle -> Report
inspectBundle chain bundle =
    Report
        { reportCommand = bundleCommand bundle
        , reportNetworkMagic = fromIntegral (bundleNetworkMagic bundle)
        , reportTipSlot = viewTipSlot chain
        , reportReads = viewReads chain
        , reportTransactions =
            inspectDecoded
                chain
                [ ( bundleTxDeadline entry
                  , decodeTransactionEnvelope (bundleTxEnvelope entry)
                  )
                | entry <- toList (bundleTransactions bundle)
                ]
        }

{- | The same, for transactions already decoded (or not decodable), each with
the deadline its bundle records.
-}
inspectDecoded
    :: ChainView
    -> [(Maybe Word64, Either String ConwayTx)]
    -> [TransactionReport]
inspectDecoded chain decoded =
    go Map.empty Map.empty (zip [1 ..] decoded)
  where
    go _ _ [] = []
    go created consumed ((position, (deadlineOf, parsed)) : rest) =
        case parsed of
            Left refusal ->
                TransactionReport
                    position
                    "undecodable"
                    [Finding name Failed (Text.pack refusal) | name <- checkNames]
                    : go created consumed rest
            Right tx ->
                let known = Map.union created (viewOutputs chain)
                    report =
                        TransactionReport
                            position
                            (txIdHex tx)
                            (inspectTransaction chain known created consumed deadlineOf tx)
                    -- what this body spends is gone for the later ones, and
                    -- what it creates is there for them, as the ledger applies
                    -- it: a valid transaction spends its inputs (a reference
                    -- input and a collateral input are not spent) and creates
                    -- its outputs; one whose validity flag is false spends its
                    -- collateral and creates its collateral return alone,
                    -- after the outputs it never made
                    valid = tx ^. isValidTxL == IsValid True
                    outputsOfTx = toList (tx ^. bodyTxL . outputsTxBodyL)
                    createdByTx
                        | valid = zip [0 :: Int ..] outputsOfTx
                        | otherwise = case tx ^. bodyTxL . collateralReturnTxBodyL of
                            SJust out -> [(length outputsOfTx, out)]
                            SNothing -> []
                    made =
                        Map.fromList
                            [ (TxIn (txIdTx tx) (mkTxIxPartial (toInteger ix)), out)
                            | (ix, out) <- createdByTx
                            ]
                    spentNow =
                        Map.fromSet
                            (const position)
                            ( if valid
                                then tx ^. bodyTxL . inputsTxBodyL
                                else tx ^. bodyTxL . collateralInputsTxBodyL
                            )
                in  report
                        : go (Map.union made created) (Map.union spentNow consumed) rest

{- | The checks for one transaction, given the outputs it can resolve, the
outputs earlier transactions of the bundle created, where earlier ones spent
what, and the deadline its bundle records for it.
-}
inspectTransaction
    :: ChainView
    -> Map TxIn (TxOut ConwayEra)
    -> Map TxIn (TxOut ConwayEra)
    -> Map TxIn Int
    -> Maybe Word64
    -> ConwayTx
    -> [Finding]
inspectTransaction chain known created consumed deadline tx =
    [ resolved
    , unspent
    , whenResolved minimumFee
    , whenResolved scriptIntegrity
    , whenResolved signedSize
    , executionBudget
    , whenResolved collateral
    , whenResolved balance
    , whenResolved payer
    , validity
    ]
  where
    pp = viewParams chain
    body = tx ^. bodyTxL
    spent = body ^. inputsTxBodyL
    refs = body ^. referenceInputsTxBodyL
    colls = body ^. collateralInputsTxBodyL
    needed = Set.unions [spent, refs, colls]
    missing = Set.filter (`Map.notMember` known) needed
    gone = Set.filter (`Set.member` viewGone chain) missing
    unresolvedRefs = Set.difference missing gone
    -- a reference to an output of an earlier body that body does not have
    fromEarlierBody =
        Set.filter
            (\(TxIn producer _) -> producer `Set.member` earlierIds)
            unresolvedRefs
    earlierIds = Set.fromList [producer | TxIn producer _ <- Map.keys created]
    utxoList = [(i, o) | i <- Set.toList needed, Just o <- [Map.lookup i known]]
    spentList = [(i, o) | (i, o) <- utxoList, Set.member i spent]
    fee = body ^. feeTxBodyL
    Redeemers redeemerMap = tx ^. witsTxL . rdmrsTxWitsL
    hasScripts = not (Map.null redeemerMap)

    whenResolved check
        | Set.null missing = check
        | otherwise =
            Finding
                (findingName check)
                Failed
                ( "not computed: "
                    <> int (Set.size missing)
                    <> " named output(s) unresolved"
                )

    resolved =
        reasoned
            "inputs-resolved"
            [
                ( Set.null fromEarlierBody
                , "an earlier transaction of the bundle has no such output: "
                    <> refsText fromEarlierBody
                )
            ,
                ( Set.null (Set.difference unresolvedRefs fromEarlierBody)
                , "the chain holds no such transaction and no earlier transaction of the bundle creates it: "
                    <> refsText (Set.difference unresolvedRefs fromEarlierBody)
                )
            ,
                ( Set.null gone
                , "the chain holds the producing transaction but returns no live output for: "
                    <> refsText gone
                )
            ]
            ( int (Set.size needed)
                <> " outputs named, "
                <> int (Set.size needed - Set.size missing)
                <> " resolved"
            )
    unspent =
        let live = Set.filter (`Map.member` viewOutputs chain) needed
            earlier =
                [(i, k) | i <- Set.toList needed, Just k <- [Map.lookup i consumed]]
        in  reasoned
                "inputs-unspent"
                [
                    ( Set.null gone
                    , "no longer live on the chain, spent or no such output (the provider does not tell which): "
                        <> refsText gone
                    )
                ,
                    ( null earlier
                    , Text.intercalate
                        ", "
                        [ "already spent by transaction " <> int k <> ": " <> renderIn i
                        | (i, k) <- earlier
                        ]
                    )
                ]
                ( int (Set.size live)
                    <> " live chain output(s) and "
                    <> int (Set.size (Set.intersection needed (Map.keysSet created)))
                    <> " output(s) of earlier bodies named"
                )

    keyWitnessCount = estimatedKeyWitnessCount body (Set.union spent colls) utxoList
    referenceBytes = refScriptsSize (Set.union spent refs) utxoList
    signed =
        tx
            & witsTxL . addrTxWitsL
                .~ Set.fromList (map dummyWitness [1 .. keyWitnessCount])

    minimumFee =
        let minimum' = estimateMinFeeTx pp tx keyWitnessCount 0 referenceBytes
        in  reasoned
                "minimum-fee"
                [(fee >= minimum', "fee below the minimum")]
                ( "fee "
                    <> coin fee
                    <> ", minimum "
                    <> coin minimum'
                    <> " ("
                    <> int keyWitnessCount
                    <> " key witnesses, "
                    <> int referenceBytes
                    <> " reference script bytes)"
                )

    scriptIntegrity =
        let languages = languagesUsedInTx tx utxoList
            expected =
                computeScriptIntegrity
                    languages
                    pp
                    (tx ^. witsTxL . rdmrsTxWitsL)
                    (tx ^. witsTxL . datsTxWitsL)
            stated = body ^. scriptIntegrityHashTxBodyL
        in  reasoned
                "script-integrity"
                [(stated == expected, "the stated hash is not the recomputed one")]
                ( "stated "
                    <> renderHash stated
                    <> ", recomputed "
                    <> renderHash expected
                    <> " from "
                    <> int (Set.size languages)
                    <> " language view(s)"
                )

    signedSize =
        let size = toInteger (signed ^. sizeTxF)
            limit = toInteger (pp ^. ppMaxTxSizeL)
        in  reasoned
                "signed-size"
                [(size <= limit, "signed size over the limit")]
                ("signed size " <> shown size <> " bytes, limit " <> shown limit)

    executionBudget =
        let units = [u | (_, u) <- Map.elems redeemerMap]
            ExUnits memory steps =
                foldr
                    (\(ExUnits m s) (ExUnits m' s') -> ExUnits (m + m') (s + s'))
                    (ExUnits 0 0)
                    units
            ExUnits limitMemory limitSteps = pp ^. ppMaxTxExUnitsL
            placeholders = length [() | ExUnits 0 0 <- units]
        in  reasoned
                "execution-budget"
                [ (placeholders == 0, "a redeemer carries the placeholder budget")
                ,
                    ( memory <= limitMemory && steps <= limitSteps
                    , "total budget over the transaction limit"
                    )
                ]
                ( int (length units)
                    <> " redeemer(s), "
                    <> int placeholders
                    <> " with the placeholder budget; total memory "
                    <> shown memory
                    <> " of "
                    <> shown limitMemory
                    <> ", steps "
                    <> shown steps
                    <> " of "
                    <> shown limitSteps
                )

    collateral
        | not hasScripts =
            Finding "collateral" Passed "no redeemer: no collateral is required"
        | otherwise =
            let inputs = [o | (i, o) <- utxoList, Set.member i colls]
                returned = case body ^. collateralReturnTxBodyL of
                    SJust o -> Just o
                    SNothing -> Nothing
                inputValue = foldMap (^. valueTxOutL) inputs
                MaryValue (Coin inputCoin) _ = inputValue
                MaryValue (Coin returnedCoin) returnedAssets = maybe mempty (^. valueTxOutL) returned
                MaryValue _ inputAssets = inputValue
                netAssets = netMulti inputAssets returnedAssets
                netCoin = inputCoin - returnedCoin
                Coin feeCoin = fee
                percent = toInteger (pp ^. ppCollateralPercentageL)
                required = (feeCoin * percent + 99) `div` 100
                limit = fromIntegral (pp ^. ppMaxCollateralInputsL) :: Int
                atKeys = all (isKeyPayment . (^. addrTxOutL)) inputs
                stated = case body ^. totalCollateralTxBodyL of
                    SJust (Coin c) -> Just c
                    SNothing -> Nothing
                statedOk = maybe True (== netCoin) stated
            in  reasoned
                    "collateral"
                    [ (not (Set.null colls), "no collateral input")
                    , (Set.size colls <= limit, "more collateral inputs than allowed")
                    , (atKeys, "a collateral input is not at a key address")
                    , (netAssets == mempty, "collateral carries assets")
                    ,
                        ( netCoin >= required
                        , "collateral below the required percentage of the fee"
                        )
                    ,
                        ( statedOk
                        , "the total collateral stated is not the collateral net of its return"
                        )
                    ]
                    ( int (Set.size colls)
                        <> " collateral input(s) of "
                        <> int limit
                        <> " allowed, at key addresses "
                        <> shown atKeys
                        <> "; net "
                        <> shown netCoin
                        <> " lovelace against "
                        <> shown required
                        <> " required ("
                        <> shown percent
                        <> "% of the fee), net assets "
                        <> (if netAssets == mempty then "none" else "present")
                        <> ", total collateral stated "
                        <> maybe "none" shown stated
                    )

    balance =
        let inputValue = foldMap ((^. valueTxOutL) . snd) spentList
            outputValue = foldMap (^. valueTxOutL) (body ^. outputsTxBodyL)
            MaryValue (Coin inCoin) inAssets = inputValue
            MaryValue (Coin outCoin) outAssets = outputValue
            Coin feeCoin = fee
            minted = body ^. mintTxBodyL
            producedAssets = outAssets <> negateMulti minted
            Coin donation = body ^. treasuryDonationTxBodyL
            withdrawn =
                sum
                    [c | Coin c <- Map.elems (unWithdrawals (body ^. withdrawalsTxBodyL))]
            movesDeposits =
                not (null (body ^. certsTxBodyL))
                    || not (null (body ^. proposalProceduresTxBodyL))
            coinOk = inCoin + withdrawn == outCoin + feeCoin + donation
            assetsOk = netMulti inAssets producedAssets == mempty
        in  reasoned
                "balance"
                [
                    ( coinOk
                    , "inputs differ from outputs, fee and treasury donation in lovelace"
                    )
                , (assetsOk, "assets do not balance with the mint")
                ,
                    ( not movesDeposits
                    , "the body carries certificates or governance proposals, whose deposits this check does not balance"
                    )
                ]
                ( "inputs "
                    <> shown inCoin
                    <> " lovelace; outputs "
                    <> shown outCoin
                    <> " and fee "
                    <> shown feeCoin
                    <> "; assets balance with the mint: "
                    <> shown assetsOk
                )

    payer =
        let payers = viewPayers chain
            collateralInputs = [o | (i, o) <- utxoList, Set.member i colls]
            collateralAtPayer = all (\o -> (o ^. addrTxOutL) `elem` payers) collateralInputs
            returnAtPayer = case body ^. collateralReturnTxBodyL of
                SJust o -> (o ^. addrTxOutL) `elem` payers
                SNothing -> True
            paidFromPayer = any (\(_, o) -> (o ^. addrTxOutL) `elem` payers) spentList
        in  reasoned
                "payer"
                [ (paidFromPayer, "no spent input is the payer's")
                , (collateralAtPayer, "a collateral input is not the payer's")
                , (returnAtPayer, "the collateral return is not the payer's")
                ]
                ( "a spent input is the payer's: "
                    <> shown paidFromPayer
                    <> "; collateral inputs at the payer: "
                    <> shown collateralAtPayer
                    <> "; collateral return at the payer: "
                    <> shown returnAtPayer
                )

    validity =
        let ValidityInterval lower upper = body ^. vldtTxBodyL
            SlotNo tip = viewTipSlot chain
        in  case upper of
                SNothing -> Finding "validity" Failed "refused: no upper bound"
                SJust (SlotNo end) ->
                    reasoned
                        "validity"
                        [ (deadline == Just end, "upper bound is not the bundle's deadline")
                        , (end > tip, "upper bound is not after the tip")
                        ,
                            ( maybe True (\(SlotNo l) -> l <= end) (strictToMaybe lower)
                            , "lower bound is after the upper bound"
                            )
                        ]
                        ( "upper bound slot "
                            <> shown end
                            <> ", bundle's deadline "
                            <> maybe "none" shown deadline
                            <> ", tip slot "
                            <> shown tip
                        )

    refsText = Text.intercalate ", " . map renderIn . Set.toList
    -- a check with its reasons: it fails when any reason does not hold, and
    -- says each one that fails before the numbers
    reasoned name reasons numbers =
        let broken = [why | (ok, why) <- reasons, not ok]
        in  if null broken
                then Finding name Passed numbers
                else
                    Finding
                        name
                        Failed
                        ("refused: " <> Text.intercalate "; " broken <> " | " <> numbers)
    strictToMaybe (SJust x) = Just x
    strictToMaybe SNothing = Nothing

{- | The report as the one JSON value the command prints: the bundle's
facts, what was read, whether it passed, and each transaction's checks with
their verdicts and numbers.
-}
reportValue :: Report -> Value
reportValue report =
    object
        [ "command" .= reportCommand report
        , "network-magic" .= reportNetworkMagic report
        , "tip-slot" .= show (reportTipSlot report)
        , "provider-reads" .= reportReads report
        , "passed" .= reportPasses report
        , "transactions"
            .= [ object
                    [ "position" .= reportPosition r
                    , "identity" .= reportIdentity r
                    , "checks"
                        .= [ object
                                [ "check" .= findingName f
                                , "verdict"
                                    .= (if findingVerdict f == Passed then "passed" else "failed" :: Text)
                                , "detail" .= findingDetail f
                                ]
                           | f <- reportFindings r
                           ]
                    ]
               | r <- reportTransactions report
               ]
        ]

-- | The body's identity as the bundle and receipts spell it: 64 hexadecimal digits.
txIdHex :: ConwayTx -> Text
txIdHex tx = let TxId h = txIdTx tx in hashToTextAsHex (extractHash h)

renderIn :: TxIn -> Text
renderIn (TxIn txId ix) = shown txId <> "#" <> shown ix

shown :: (Show a) => a -> Text
shown = Text.pack . show

coin :: Coin -> Text
coin (Coin c) = shown c <> " lovelace"

int :: Int -> Text
int = shown

renderHash :: (Show a) => StrictMaybe a -> Text
renderHash (SJust h) = shown h
renderHash SNothing = "none"

isKeyPayment :: Addr -> Bool
isKeyPayment (Addr _ (KeyHashObj _) _) = True
isKeyPayment _ = False

{- | A key witness of no signature at all, distinct by its index: what the
signed transaction will carry, for its size.
-}
dummyWitness :: Int -> WitVKey kr
dummyWitness n =
    let vk =
            fromMaybe
                (error "dummy verification key")
                ( rawDeserialiseVerKeyDSIGN
                    (BS.pack (replicate 31 0 <> [fromIntegral n :: Word8]))
                )
        sig =
            fromMaybe
                (error "dummy signature")
                (rawDeserialiseSigDSIGN (BS.replicate 64 0))
    in  WitVKey (VKey vk) (SignedDSIGN sig)

-- | What is left of the first assets after the second are taken from them, the zero entries dropped.
netMulti :: MultiAsset -> MultiAsset -> MultiAsset
netMulti a b = filterMultiAsset (\_ _ q -> q /= 0) (a <> negateMulti b)

negateMulti :: MultiAsset -> MultiAsset
negateMulti = mapMaybeMultiAsset (\_ _ q -> Just (negate q))
