{- |
Module      : Singular.CLI.Budget
Description : What a run's transactions take out of the payer's wallet
License     : Apache-2.0

One balance over all the transactions of a run that builds them before
sending any, by exact output references: what the payer's outputs that were
there before the run and that it spends hold, less what the payer's outputs
it leaves at its end hold, less the fees. It assumes every transaction
succeeds.

A payer's output is one at the payer's address that carries no script; an
output carrying a script is held, on both sides. An output made and spent
inside the run is on neither side. Collateral and reference inputs are never
counted.
-}
module Singular.CLI.Budget
    ( Budget (..)
    , TransactionCost (..)
    , Collateral (..)
    , runBudget
    , budgetLines
    , budgetSummary
    , walletSaid
    , budgetValue
    , adaText
    , shownClock
    , wholeEnd
    , WalletBalance (..)
    , UnknownInput (..)
    , walletBalance
    ) where

import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , feeTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    , totalCollateralTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( TxOut
    , addrTxOutL
    , coinTxOutL
    , referenceScriptTxOutL
    , valueTxOutL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Mary.Value (MaryValue (..), MultiAsset (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , bodyDeadline
    , bodyIdentity
    , renderBundleRefusal
    )
import Cardano.Wallet.Tools.Ledger.Resolution
    ( resolveBundle
    , resolvedOutputs
    , resolvedSoFar
    )
import Control.Monad (zipWithM)
import Data.Aeson (Value, object, (.=))
import Data.Bifunctor (first)
import Data.ByteString.Base16 qualified as B16
import Data.Foldable (toList)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (listToMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Time.Clock.POSIX (posixSecondsToUTCTime)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Data.Word (Word64)
import Lens.Micro ((^.))
import Singular.Registry.Deployment (renderOutRef)

-- | What a run's transactions do to the payer's wallet, in lovelace.
data WalletBalance = WalletBalance
    { leavesWallet :: Integer
    -- ^ negative when more comes back than leaves
    , runFees :: Integer
    , walletHoldsTokens :: Bool
    -- ^ an output counted as the payer's carries a token
    }
    deriving stock (Eq, Show)

{- | A spent input whose output is not known: the position of the transaction
in the run, from 1, and the reference.
-}
data UnknownInput = UnknownInput Int TxIn
    deriving stock (Eq, Show)

{- | The balance of the transactions in submission order, each with the
outputs its inputs resolve to.
-}
walletBalance
    :: Addr
    -> [(ConwayTx, Map TxIn (TxOut ConwayEra))]
    -> Either UnknownInput WalletBalance
walletBalance payer run = do
    before <- Map.unions <$> zipWithM broughtIn [1 ..] run
    let wallet = filter ofThePayer (Map.elems before)
        kept = filter ofThePayer (Map.elems unspent)
        fees = sum [unCoin (tx ^. bodyTxL . feeTxBodyL) | (tx, _) <- run]
    pure
        WalletBalance
            { leavesWallet = lovelace wallet - lovelace kept - fees
            , runFees = fees
            , walletHoldsTokens = any carriesTokens (wallet <> kept)
            }
  where
    members = Set.fromList [txIdTx tx | (tx, _) <- run]
    spentInRun =
        Set.unions [tx ^. bodyTxL . inputsTxBodyL | (tx, _) <- run]

    -- the outputs a transaction spends that were there before the run
    broughtIn position (tx, resolved) =
        Map.fromList
            <$> traverse
                ( \ref -> case Map.lookup ref resolved of
                    Just output -> Right (ref, output)
                    Nothing -> Left (UnknownInput position ref)
                )
                [ ref
                | ref@(TxIn made _) <- Set.toList (tx ^. bodyTxL . inputsTxBodyL)
                , made `Set.notMember` members
                ]

    -- the outputs the run makes and leaves
    unspent =
        Map.fromList
            [ (ref, output)
            | (tx, _) <- run
            , (index, output) <-
                zip [0 ..] (toList (tx ^. bodyTxL . outputsTxBodyL))
            , let ref = TxIn (txIdTx tx) (TxIx index)
            , ref `Set.notMember` spentInRun
            ]

    ofThePayer output =
        output ^. addrTxOutL == payer
            && output ^. referenceScriptTxOutL == SNothing

    lovelace outputs =
        sum [unCoin (output ^. coinTxOutL) | output <- outputs]

    carriesTokens output = case output ^. valueTxOutL of
        MaryValue _ (MultiAsset assets) -> not (Map.null assets)

-- | What a transaction loses if its script fails.
data Collateral
    = -- | it puts up none
      NoCollateral
    | -- | this much, in lovelace
      AtRisk Integer
    | -- | it puts some up and what that holds is not known
      CollateralUnknown
    deriving stock (Eq, Show)

-- | One transaction's part of the cost, in submission order.
data TransactionCost = TransactionCost
    { costStep :: Text
    , costIdentity :: Text
    , costFee :: Integer
    , costCollateral :: Collateral
    , costUntilSlot :: Maybe Word64
    }
    deriving stock (Eq, Show)

-- | What a run that builds everything before it sends will cost.
data Budget = Budget
    { budgetTransactions :: [TransactionCost]
    , budgetSignatures :: Int
    , budgetFees :: Integer
    , budgetWallet :: Either Text WalletBalance
    }
    deriving stock (Eq, Show)

{- | The cost of these transactions, the bundle's own, in submission order and
each with the step that built it. An amount is given only when the wallet
library resolves every reference of the bundle.
-}
runBudget :: Addr -> Bundle -> [(Text, ConwayTx)] -> Budget
runBudget payer bundle run =
    Budget
        { budgetTransactions = costs
        , budgetSignatures = length (bundleSigners bundle) * length run
        , budgetFees = sum (map costFee costs)
        , budgetWallet = amount
        }
  where
    (resolution, refusals) = case resolveBundle bundle of
        Right resolved -> (resolved, [])
        Left refused -> (resolvedSoFar bundle, toList refused)

    members =
        [ (step, tx, resolvedOutputs resolution (bundleTxIdentity entry))
        | (entry, (step, tx)) <-
            zip (toList (bundleTransactions bundle)) run
        ]

    costs =
        [ TransactionCost
            { costStep = step
            , costIdentity = TE.decodeUtf8 (B16.encode (bodyIdentity tx))
            , costFee = unCoin (tx ^. bodyTxL . feeTxBodyL)
            , costCollateral = collateralAtRisk inputs tx
            , costUntilSlot = bodyDeadline tx
            }
        | (step, tx, inputs) <- members
        ]

    amount = case refusals of
        [] ->
            first unknown $
                walletBalance payer [(tx, inputs) | (_, tx, inputs) <- members]
        _ ->
            Left . T.intercalate "; " $
                unresolved <> map (T.pack . renderBundleRefusal) refusals

    -- the inputs no output is known for, each under its transaction
    unresolved =
        [ named position ref
        | (position, (_, tx, inputs)) <- zip [1 ..] members
        , ref <- Set.toList (tx ^. bodyTxL . inputsTxBodyL)
        , ref `Map.notMember` inputs
        ]

    unknown (UnknownInput position ref) = named position ref

    named position ref =
        T.pack (show position)
            <> "/"
            <> T.pack (show (length run))
            <> foldMap
                (\(step, _) -> " " <> step)
                (listToMaybe (drop (position - 1) run))
            <> ": input "
            <> renderOutRef ref
            <> " unknown"

{- | What a transaction loses if its script fails: what the body says, else
what its collateral inputs hold less what comes back.
-}
collateralAtRisk
    :: Map TxIn (TxOut ConwayEra) -> ConwayTx -> Collateral
collateralAtRisk resolved tx =
    case tx ^. bodyTxL . totalCollateralTxBodyL of
        SJust (Coin total) -> AtRisk total
        SNothing
            | Set.null inputs -> NoCollateral
            | otherwise ->
                maybe
                    CollateralUnknown
                    (\put -> AtRisk (sum (map coinOf put) - back))
                    (traverse (`Map.lookup` resolved) (Set.toList inputs))
  where
    inputs = tx ^. bodyTxL . collateralInputsTxBodyL
    back = case tx ^. bodyTxL . collateralReturnTxBodyL of
        SJust output -> coinOf output
        SNothing -> 0

coinOf :: TxOut ConwayEra -> Integer
coinOf output = unCoin (output ^. coinTxOutL)

{- | What a person reads before anything is sent: the transactions, then one
amount for the run. A slot whose time is not known stands alone.
-}
budgetLines :: (Word64 -> Maybe Integer) -> Budget -> [Text]
budgetLines timeOf budget =
    ( counted (length costs) "transaction"
        <> ", "
        <> counted (budgetSignatures budget) "signature"
        <> "; nothing is sent yet; the saved bundle is unsigned"
    )
        : zipWith line [1 :: Int ..] costs
            <> [amountLine budget]
  where
    costs = budgetTransactions budget

    line position cost =
        "  "
            <> T.pack (show position)
            <> "/"
            <> T.pack (show (length costs))
            <> " "
            <> costStep cost
            <> "  fee "
            <> adaText (costFee cost)
            <> case costCollateral cost of
                NoCollateral -> ""
                AtRisk lost ->
                    "  collateral " <> adaText lost <> " if its script fails"
                CollateralUnknown -> "  collateral unknown"
            <> foldMap until_ (costUntilSlot cost)

    -- the slot is the first at which the transaction is no longer valid
    until_ slot =
        "  before slot "
            <> T.pack (show slot)
            <> foldMap
                (\ms -> " (" <> shownClock ms <> ")")
                (timeOf slot)

-- | The amount of a run in one line, as a trace shows it.
budgetSummary :: Budget -> Text
budgetSummary budget =
    "cost of "
        <> counted (length (budgetTransactions budget)) "transaction"
        <> ": "
        <> amountLine budget

amountLine :: Budget -> Text
amountLine budget =
    "fees " <> adaText (budgetFees budget) <> "; " <> case budgetWallet budget of
        Left why -> "no amount is shown: " <> why
        Right balance -> walletSaid balance

-- | What leaves or comes back to the wallet besides the fees, in words.
walletSaid :: WalletBalance -> Text
walletSaid balance =
    said (leavesWallet balance)
        <> if walletHoldsTokens balance
            then "; outputs that carry tokens are counted as your wallet's"
            else ""
  where
    said leaves
        | leaves < 0 =
            adaText (negate leaves)
                <> " comes back to your wallet if every transaction succeeds"
        | otherwise =
            adaText leaves
                <> " leaves your wallet if every transaction succeeds (held \
                   \by scripts, deposits, or paid to others)"

-- | The same facts for the receipt and the trace, amounts in lovelace.
budgetValue :: (Word64 -> Maybe Integer) -> Budget -> Value
budgetValue timeOf budget =
    object $
        [ "transactions" .= map entry (budgetTransactions budget)
        , "signatures" .= budgetSignatures budget
        , "fees" .= budgetFees budget
        ]
            <> case budgetWallet budget of
                Left why -> ["unknownAmount" .= why]
                Right balance ->
                    [ "leavesWallet" .= leavesWallet balance
                    , "walletHoldsTokens" .= walletHoldsTokens balance
                    ]
  where
    entry cost =
        object $
            [ "step" .= costStep cost
            , "identity" .= costIdentity cost
            , "fee" .= costFee cost
            ]
                <> ( case costCollateral cost of
                        NoCollateral -> []
                        AtRisk lost -> ["collateral" .= lost]
                        CollateralUnknown -> ["collateralUnknown" .= True]
                   )
                <> ["untilSlot" .= slot | Just slot <- [costUntilSlot cost]]
                <> [ "until" .= utc "%Y-%m-%dT%H:%M:%SZ" ms
                   | Just slot <- [costUntilSlot cost]
                   , Just ms <- [timeOf slot]
                   ]

counted :: Int -> Text -> Text
counted n thing =
    T.pack (show n) <> " " <> thing <> (if n == 1 then "" else "s")

adaText :: Integer -> Text
adaText lovelace =
    (if lovelace < 0 then "-" else "")
        <> T.pack (show whole)
        <> "."
        <> T.justifyRight 6 '0' (T.pack (show part))
        <> " ADA"
  where
    (whole, part) = abs lovelace `divMod` 1_000_000

-- | A time of day as a person reads it, from milliseconds since 1970.
shownClock :: Integer -> Text
shownClock = utc "%H:%M UTC"

{- | The end of a window where the words lead to a new run: its slot, then the
day and the time to the second, never earlier than the end itself, so that
nobody looks too early. The first argument is the slot, the second its start in
milliseconds where that could be read.
-}
wholeEnd :: Integer -> Maybe Integer -> Text
wholeEnd slot time =
    "slot "
        <> T.pack (show slot)
        <> maybe
            " (its time cannot be read)"
            (\ms -> ", " <> utc "%Y-%m-%d %H:%M:%S UTC" (wholeSecond ms))
            time
  where
    wholeSecond ms = ((ms + 999) `div` 1000) * 1000

utc :: String -> Integer -> Text
utc form ms =
    T.pack . formatTime defaultTimeLocale form $
        posixSecondsToUTCTime (fromIntegral ms / 1000)
