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
    ( WalletBalance (..)
    , UnknownInput (..)
    , walletBalance
    ) where

import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( feeTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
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
import Control.Monad (zipWithM)
import Data.Foldable (toList)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Lens.Micro ((^.))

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
