{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.BudgetSpec
Description : What a run's transactions take out of the payer's wallet
License     : Apache-2.0

Each case is a run built by hand, its amounts written out: the balance is
compared with the sum of the case, never with a figure read from the code
under test. Amounts are in lovelace.
-}
module Singular.CLI.BudgetSpec (spec) where

import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Allegra.Scripts (mkRequireAllOfTimelock)
import Cardano.Ledger.Alonzo.Scripts (AlonzoScript (NativeScript))
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , feeTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    , referenceInputsTxBodyL
    , treasuryDonationTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( TxOut
    , mkBasicTxOut
    , referenceScriptTxOutL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (hashScript, mkBasicTx, mkBasicTxBody)
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Lens.Micro ((&), (.~))
import Singular.CLI.Budget
    ( UnknownInput (..)
    , WalletBalance (..)
    , walletBalance
    )
import Singular.Registry.Wallet
    ( Wallet (walletAddr)
    , parseSignKey
    , walletFromSignKey
    )
import Test.Hspec (Spec, describe, it, shouldBe)

spec :: Spec
spec =
    describe "Singular.CLI.Budget: what leaves the payer's wallet" $ do
        it "a creation, publication included: 100 - 49 - 2 = 49" $
            balance
                [
                    ( tx
                        [at 1]
                        [published 40_000_000, script 9_000_000, mine 49_000_000]
                        2_000_000
                    , Map.fromList [(at 1, mine 100_000_000)]
                    )
                ]
                `shouldBe` Right (WalletBalance 49_000_000 2_000_000 False)
        it
            "eight scripts published at the payer, then three records of 3 \
            \ada: 500 - 90.4713 - 5 = 404.5287"
            $ do
                let publication =
                        tx
                            [at 1]
                            ( replicate 7 (published 49_000_000)
                                <> [published 52_528_700, mine 102_471_300]
                            )
                            2_000_000
                    change = madeBy publication 8
                    records =
                        tx
                            [change]
                            ( replicate 3 (script 3_000_000)
                                <> [mine 90_471_300]
                            )
                            3_000_000
                balance
                    [ (publication, Map.fromList [(at 1, mine 500_000_000)])
                    , (records, Map.fromList [(change, mine 102_471_300)])
                    ]
                    `shouldBe` Right (WalletBalance 404_528_700 5_000_000 False)
        it
            "a 5 ada holding replaced by 5 ada: 10 - 9 - 1 = 0, a reference \
            \both spent and collateral counted once, a collateral-only \
            \reference and an untouched 7 ada left out"
            $ do
                let holding = at 2
                    fee = at 3
                    onlyCollateral = at 4
                    untouched = at 5
                    update =
                        tx
                            [holding, fee]
                            [script 5_000_000, mine 9_000_000]
                            1_000_000
                            & bodyTxL . collateralInputsTxBodyL
                                .~ Set.fromList [fee, onlyCollateral]
                            & bodyTxL . referenceInputsTxBodyL
                                .~ Set.singleton untouched
                balance
                    [
                        ( update
                        , Map.fromList
                            [ (holding, script 5_000_000)
                            , (fee, mine 10_000_000)
                            , (onlyCollateral, mine 3_000_000)
                            , (untouched, mine 7_000_000)
                            ]
                        )
                    ]
                    `shouldBe` Right (WalletBalance 0 1_000_000 False)
        it "a deposit of 2: 10 - 7 - 1 = 2 leaves" $
            balance
                [
                    ( tx [at 1] [script 2_000_000, mine 7_000_000] 1_000_000
                    , Map.fromList [(at 1, mine 10_000_000)]
                    )
                ]
                `shouldBe` Right (WalletBalance 2_000_000 1_000_000 False)
        it "its refund: 7 - 8 - 1 = -2 comes back" $
            balance
                [
                    ( tx [at 1, at 2] [mine 8_000_000] 1_000_000
                    , Map.fromList
                        [(at 1, script 2_000_000), (at 2, mine 7_000_000)]
                    )
                ]
                `shouldBe` Right (WalletBalance (-2_000_000) 1_000_000 False)
        it "a script published by the payer, taken back, comes back" $
            balance
                [
                    ( tx [at 1, at 2] [mine 49_000_000] 1_000_000
                    , Map.fromList
                        [(at 1, published 40_000_000), (at 2, mine 10_000_000)]
                    )
                ]
                `shouldBe` Right (WalletBalance (-40_000_000) 1_000_000 False)
        it "a donation of 3 from the wallet: 10 - 6 - 1 = 3" $
            balance
                [
                    ( tx [at 1] [mine 6_000_000] 1_000_000
                        & bodyTxL . treasuryDonationTxBodyL .~ Coin 3_000_000
                    , Map.fromList [(at 1, mine 10_000_000)]
                    )
                ]
                `shouldBe` Right (WalletBalance 3_000_000 1_000_000 False)
        it
            "a token at the payer with its 2 ada stays in the wallet, and \
            \is said: 10 - (2 + 7) - 1 = 0"
            $ balance
                [
                    ( tx [at 1] [token 2_000_000, mine 7_000_000] 1_000_000
                    , Map.fromList [(at 1, mine 10_000_000)]
                    )
                ]
                `shouldBe` Right (WalletBalance 0 1_000_000 True)
        it
            "an output made and spent inside the run is on neither side: 100 \
            \in, 40 published, 59 change spent again, 9 to a record, 49 \
            \change: 100 - 49 - 2 = 49"
            $ do
                let first =
                        tx
                            [at 1]
                            [published 40_000_000, mine 59_000_000]
                            1_000_000
                    change = madeBy first 1
                    second =
                        tx
                            [change]
                            [script 9_000_000, mine 49_000_000]
                            1_000_000
                balance
                    [ (first, Map.fromList [(at 1, mine 100_000_000)])
                    , (second, Map.fromList [(change, mine 59_000_000)])
                    ]
                    `shouldBe` Right (WalletBalance 49_000_000 2_000_000 False)
        it
            "of two outputs a transaction makes for the payer, only the one \
            \spent again drops out: 100 in, 40 spent again, 59 left: 100 - 59 - \
            \2 = 39"
            $ do
                let first =
                        tx [at 1] [mine 40_000_000, mine 59_000_000] 1_000_000
                    spent = madeBy first 0
                    second =
                        tx [spent] [script 39_000_000] 1_000_000
                balance
                    [ (first, Map.fromList [(at 1, mine 100_000_000)])
                    , (second, Map.fromList [(spent, mine 40_000_000)])
                    ]
                    `shouldBe` Right (WalletBalance 39_000_000 2_000_000 False)
        it
            "an input that is not known gives no amount, and names the \
            \transaction and the reference"
            $ do
                let known =
                        tx [at 1] [mine 9_000_000] 1_000_000
                    unknown =
                        tx [at 2] [mine 1_000_000] 1_000_000
                balance
                    [ (known, Map.fromList [(at 1, mine 10_000_000)])
                    , (unknown, Map.empty)
                    ]
                    `shouldBe` Left (UnknownInput 2 (at 2))

balance
    :: [(ConwayTx, Map TxIn (TxOut ConwayEra))]
    -> Either UnknownInput WalletBalance
balance = walletBalance payer

payer :: Addr
payer = addressOf 'p'

elsewhere :: Addr
elsewhere = addressOf 'q'

addressOf :: Char -> Addr
addressOf letter =
    either
        (error . ("address: " <>))
        (walletAddr . walletFromSignKey 42)
        (parseSignKey (B16.encode (BC.replicate 32 letter)))

tx :: [TxIn] -> [TxOut ConwayEra] -> Integer -> ConwayTx
tx spent made fee =
    mkBasicTx
        ( mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList spent
            & outputsTxBodyL .~ StrictSeq.fromList made
            & feeTxBodyL .~ Coin fee
        )

-- | An output a transaction of the run made.
madeBy :: ConwayTx -> Int -> TxIn
madeBy made = TxIn (txIdTx made) . TxIx . fromIntegral

-- | A reference no transaction of a case makes.
at :: Integer -> TxIn
at n = TxIn (txIdTx (tx [] [mine n] 0)) (TxIx 0)

ada :: Integer -> MaryValue
ada n = MaryValue (Coin n) mempty

mine, published, script, token :: Integer -> TxOut ConwayEra
mine = mkBasicTxOut payer . ada
published n = mine n & referenceScriptTxOutL .~ SJust anyScript
script = mkBasicTxOut elsewhere . ada
token n =
    mkBasicTxOut
        payer
        ( MaryValue
            (Coin n)
            ( MultiAsset
                ( Map.singleton
                    (PolicyID (hashScript @ConwayEra anyScript))
                    (Map.singleton (AssetName "a token") 1)
                )
            )
        )

anyScript :: AlonzoScript ConwayEra
anyScript = NativeScript (mkRequireAllOfTimelock StrictSeq.empty)
