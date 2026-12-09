{-# LANGUAGE DataKinds #-}

{- |
Module      : Singular.Registry.BundleInspectionSpec
Description : The ten checks of an unsigned bundle, each shown able to fail alone
License     : Apache-2.0

Small transactions are built here, balanced and paying their fee, so that every
check passes until a case alters one thing. A case names the check that must
fail and the reason it must give; a refusal for another reason is a failure of
the case. Each of the ten checks has a case that makes it, and no other
independent check, fail, beside a passing companion. The one dependence the
inspection declares is tested as such: a transaction naming an output that is
not resolved fails every check that needs its value, as not computed, and no
other.
-}
module Singular.Registry.BundleInspectionSpec (spec) where

import Cardano.Crypto.DSIGN.Class (rawDeserialiseVerKeyDSIGN)
import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Alonzo.PParams
    ( getLanguageView
    , ppCollateralPercentageL
    , ppMaxCollateralInputsL
    , ppMaxTxExUnitsL
    )
import Cardano.Ledger.Alonzo.Scripts
    ( AsIx (..)
    , ExUnits (..)
    , fromPlutusScript
    , mkPlutusScript
    )
import Cardano.Ledger.Alonzo.Tx
    ( IsValid (..)
    , ScriptIntegrity (..)
    , hashScriptIntegrity
    )
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..), TxDats (..))
import Cardano.Ledger.Api
    ( bodyTxL
    , collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , datsTxWitsL
    , feeTxBodyL
    , inputsTxBodyL
    , isValidTxL
    , mkBasicTx
    , mkBasicTxBody
    , mkBasicTxOut
    , outputsTxBodyL
    , ppMaxTxSizeL
    , rdmrsTxWitsL
    , referenceInputsTxBodyL
    , scriptIntegrityHashTxBodyL
    , scriptTxWitsL
    , treasuryDonationTxBodyL
    , txIdTx
    , vldtTxBodyL
    , witsTxL
    )
import Cardano.Ledger.Api.Tx.Out (dataHashTxOutL)
import Cardano.Ledger.BaseTypes
    ( Network (..)
    , StrictMaybe (..)
    , mkTxIxPartial
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Conway.Scripts (ConwayPlutusPurpose (..))
import Cardano.Ledger.Core (PParams, Script, TxOut, hashScript)
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes
    ( EraIndependentScriptIntegrity
    , SafeHash
    , unsafeMakeSafeHash
    )
import Cardano.Ledger.Keys (VKey (..), hashKey)
import Cardano.Ledger.Mary.Value (MaryValue (..))
import Cardano.Ledger.Plutus.Data (Data (..), hashData)
import Cardano.Ledger.Plutus.Language
    ( Language (PlutusV3)
    , Plutus (..)
    , PlutusBinary (..)
    )
import Cardano.Ledger.Slot (SlotNo (..))
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Tx.Scripts (computeScriptIntegrity)
import Data.Aeson (Value (..))
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.Foldable (toList)
import Data.List (nub)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Word (Word64, Word8)
import Lens.Micro ((%~), (&), (.~), (^.))
import PlutusLedgerApi.V1 qualified as Plutus
import Singular.Registry.BundleInspection
import Singular.Registry.SyntheticLedger
    ( unitProgram
    , withSyntheticCosts
    )
import Singular.Registry.TxBuilder.BookingFixture (preprodParams)
import Test.Hspec (Spec, describe, it, shouldBe, shouldSatisfy)

payer :: Addr
payer =
    let vk =
            fromMaybe
                (error "verification key")
                (rawDeserialiseVerKeyDSIGN (BS.replicate 32 9))
    in  Addr Testnet (KeyHashObj (hashKey (VKey vk))) StakeRefNull

output :: Integer -> TxOut ConwayEra
output ada = mkBasicTxOut payer (MaryValue (Coin ada) mempty)

chainRef :: Word8 -> TxIn
chainRef n =
    TxIn
        ( TxId
            ( unsafeMakeSafeHash
                (fromMaybe (error "hash") (hashFromBytes (BS.replicate 32 n)))
            )
        )
        (mkTxIxPartial 0)

-- | The ledger parameters the checks read, with room for collateral.
params :: PParams ConwayEra
params = preprodParams & ppMaxCollateralInputsL .~ 3

tip :: Word64
tip = 100

chainValue :: Integer
chainValue = 50_000_000

fee :: Integer
fee = 1_000_000

endsLater :: Word64
endsLater = tip + 100

{- | A transaction that spends the named outputs (worth @inValue@ together),
references others, pays everything but its fee to the payer, and ends at a slot.
-}
transaction :: [TxIn] -> [TxIn] -> Integer -> Word64 -> ConwayTx
transaction spends references inValue upper =
    mkBasicTx
        ( mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList spends
            & referenceInputsTxBodyL .~ Set.fromList references
            & outputsTxBodyL .~ StrictSeq.fromList [output (inValue - fee)]
            & feeTxBodyL .~ Coin fee
            & vldtTxBodyL .~ ValidityInterval SNothing (SJust (SlotNo upper))
        )

{- | A transaction that runs one script: a redeemer with a budget, the integrity
hash recomputed from it, and the collateral named.
-}
scripted :: TxIn -> TxIn -> ConwayTx
scripted spend collateral =
    base
        & witsTxL . rdmrsTxWitsL .~ redeemers
        & bodyTxL . collateralInputsTxBodyL .~ Set.fromList [collateral]
        & bodyTxL . scriptIntegrityHashTxBodyL
            .~ computeScriptIntegrity Set.empty params redeemers mempty
  where
    base = transaction [spend] [] chainValue endsLater
    redeemers =
        Redeemers
            ( Map.singleton
                (ConwaySpending (AsIx 0))
                (Data (Plutus.I 0), ExUnits 1_000 1_000)
            )

-- | The same transaction paying another fee, its output paying the difference.
withFee :: Integer -> ConwayTx -> ConwayTx
withFee f tx =
    tx
        & bodyTxL . feeTxBodyL .~ Coin f
        & bodyTxL . outputsTxBodyL
            .~ StrictSeq.fromList [output (chainValue - f)]

{- | A Plutus V3 script, the address it guards, the datum it is locked with and
the output that holds them: what a body that runs a script over a datum names.
-}
unitScript :: Script ConwayEra
unitScript =
    fromPlutusScript
        ( fromMaybe
            (error "a V3 script")
            (mkPlutusScript (Plutus @PlutusV3 (PlutusBinary (unitProgram 1))))
        )

lockedDatum :: Data ConwayEra
lockedDatum = Data (Plutus.I 7)

lockedOutput :: TxOut ConwayEra
lockedOutput =
    mkBasicTxOut
        (Addr Testnet (ScriptHashObj (hashScript unitScript)) StakeRefNull)
        (MaryValue (Coin chainValue) mempty)
        & dataHashTxOutL .~ SJust (hashData lockedDatum)

-- | The ledger parameters of a chain that has a Plutus V3 cost model.
plutusParams :: PParams ConwayEra
plutusParams = withSyntheticCosts params

lockedRef :: TxIn
lockedRef = chainRef 4

-- | The redeemer a body pays to spend the locked output, at its place among the inputs.
plutusRedeemers :: Redeemers ConwayEra
plutusRedeemers =
    Redeemers
        ( Map.singleton
            ( ConwaySpending
                ( AsIx
                    ( fromIntegral
                        ( length
                            ( takeWhile
                                (/= lockedRef)
                                (Set.toAscList (Set.fromList [chainRef 1, lockedRef]))
                            )
                        )
                    )
                )
            )
            (Data (Plutus.I 0), ExUnits 1_000 1_000)
        )

plutusDatums :: TxDats ConwayEra
plutusDatums = TxDats (Map.singleton (hashData lockedDatum) lockedDatum)

{- | The hash the ledger's own function states for these languages, redeemers
and datums, under the cost model the chain serves: what a wallet and a node
recompute.
-}
integrityFor
    :: [Language]
    -> Redeemers ConwayEra
    -> TxDats ConwayEra
    -> StrictMaybe (SafeHash EraIndependentScriptIntegrity)
integrityFor languages rdmrs dats =
    SJust
        ( hashScriptIntegrity
            ( ScriptIntegrity
                rdmrs
                dats
                (Set.fromList (map (getLanguageView plutusParams) languages))
            )
        )

{- | A body that spends the payer's output and the locked output, running the
script over the datum, with the integrity hash given.
-}
plutusTx
    :: StrictMaybe (SafeHash EraIndependentScriptIntegrity) -> ConwayTx
plutusTx stated =
    transaction [chainRef 1, lockedRef] [] (2 * chainValue) endsLater
        & witsTxL . rdmrsTxWitsL .~ plutusRedeemers
        & witsTxL . datsTxWitsL .~ plutusDatums
        & witsTxL . scriptTxWitsL
            .~ Map.singleton (hashScript unitScript) unitScript
        & bodyTxL . collateralInputsTxBodyL .~ Set.fromList [chainRef 3]
        & bodyTxL . scriptIntegrityHashTxBodyL .~ stated

-- | The view of a chain that holds the payer's outputs and the locked output.
plutusView :: ChainView
plutusView =
    (chain [chainRef 1, chainRef 3])
        { viewParams = plutusParams
        , viewOutputs =
            Map.insert
                lockedRef
                lockedOutput
                (viewOutputs (chain [chainRef 1, chainRef 3]))
        }

-- | A transaction that spends one output and gives part of it to the treasury.
donating :: TxIn -> Integer -> Integer -> ConwayTx -> ConwayTx
donating spend inValue donation base =
    base
        & bodyTxL . inputsTxBodyL .~ Set.fromList [spend]
        & bodyTxL . outputsTxBodyL
            .~ StrictSeq.fromList [output (inValue - fee - donation)]
        & bodyTxL . treasuryDonationTxBodyL .~ Coin donation

-- | The output a transaction creates (its only one).
created :: ConwayTx -> TxIn
created tx = TxIn (txIdTx tx) (mkTxIxPartial 0)

-- | The view of a chain that holds these outputs live, each worth the same.
chain :: [TxIn] -> ChainView
chain held =
    ChainView
        { viewParams = params
        , viewTipSlot = SlotNo tip
        , viewOutputs = Map.fromList [(i, output chainValue) | i <- held]
        , viewGone = mempty
        , viewPayers = [payer]
        , viewReads = []
        }

-- | A transaction of a bundle, valid until the slot, with the same slot as its recorded deadline.
entry :: ConwayTx -> (Maybe Word64, Either String ConwayTx)
entry tx = (Just (upperOf tx), Right tx)
  where
    upperOf t = case t ^. bodyTxL . vldtTxBodyL of
        ValidityInterval _ (SJust (SlotNo n)) -> n
        _ -> 0

-- | The only report of a bundle of one transaction.
only :: [TransactionReport] -> TransactionReport
only [report] = report
only reports = error ("expected one report, found " <> show (length reports))

finding :: Text -> TransactionReport -> Finding
finding name report = case [f | f <- reportFindings report, findingName f == name] of
    f : _ -> f
    [] -> error ("no finding " <> Text.unpack name)

failedChecks :: TransactionReport -> [Text]
failedChecks report =
    [ findingName f | f <- reportFindings report, findingVerdict f == Failed
    ]

refusedFor :: Text -> Text -> TransactionReport -> Bool
refusedFor name reason report =
    findingVerdict f == Failed && reason `Text.isInfixOf` findingDetail f
  where
    f = finding name report

-- | What a case judges: one transaction against a view, as the bundle's first.
judge :: ChainView -> ConwayTx -> TransactionReport
judge view tx = only (inspectDecoded view [entry tx])

-- | The checks that need an output's value, which a missing output leaves not computed.
needingValues :: [Text]
needingValues =
    [ "minimum-fee"
    , "script-integrity"
    , "signed-size"
    , "collateral"
    , "balance"
    , "payer"
    ]

spec :: Spec
spec = do
    let c1 = chainRef 1
        c2 = chainRef 2
        c3 = chainRef 3
        spendC1 = transaction [c1] [] chainValue endsLater
        view = chain [c1, c3]
        scriptTx = scripted c1 c3
    describe "the passing companions" $ do
        it
            "a plain payment passes all ten checks, in the order the report names them"
            $ do
                let report = judge view spendC1
                map findingName (reportFindings report) `shouldBe` checkNames
                failedChecks report `shouldBe` []
        it
            "a payment that runs a script and names its collateral passes all ten checks"
            $ failedChecks (judge view scriptTx) `shouldBe` []
        it "the names are the ten of the issue, spelled as there" $
            checkNames
                `shouldBe` [ "inputs-resolved"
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
    describe "every check can fail, alone" $ do
        it
            "inputs-unspent: a later body spends again what an earlier one spent"
            $ do
                let again = transaction [c1] [] chainValue (endsLater + 1)
                    reports = inspectDecoded (chain [c1]) [entry spendC1, entry again]
                map failedChecks reports `shouldBe` [[], ["inputs-unspent"]]
                (reports !! 1)
                    `shouldSatisfy` refusedFor "inputs-unspent" "already spent by transaction 1"
        it
            "minimum-fee: a fee below the minimum, the outputs paying the difference"
            $ do
                let low =
                        spendC1
                            & bodyTxL . feeTxBodyL .~ Coin 1
                            & bodyTxL . outputsTxBodyL
                                .~ StrictSeq.fromList [output (chainValue - 1)]
                    report = judge view low
                failedChecks report `shouldBe` ["minimum-fee"]
                report
                    `shouldSatisfy` refusedFor "minimum-fee" "fee below the minimum"
        it "script-integrity: the stated hash dropped" $ do
            let report =
                    judge
                        view
                        (scriptTx & bodyTxL . scriptIntegrityHashTxBodyL .~ SNothing)
            failedChecks report `shouldBe` ["script-integrity"]
            report
                `shouldSatisfy` refusedFor
                    "script-integrity"
                    "the stated hash is not the recomputed one"
        it "script-integrity: a hash of other redeemers" $ do
            let other =
                    computeScriptIntegrity
                        Set.empty
                        params
                        ( Redeemers
                            ( Map.singleton
                                (ConwaySpending (AsIx 0))
                                (Data (Plutus.I 1), ExUnits 1_000 1_000)
                            )
                        )
                        mempty
                report =
                    judge view (scriptTx & bodyTxL . scriptIntegrityHashTxBodyL .~ other)
            failedChecks report `shouldBe` ["script-integrity"]
        it "signed-size: a size limit the signed transaction does not fit" $ do
            let small = view{viewParams = params & ppMaxTxSizeL .~ 100}
                report = judge small spendC1
            failedChecks report `shouldBe` ["signed-size"]
            report
                `shouldSatisfy` refusedFor "signed-size" "signed size over the limit"
        it "execution-budget: a redeemer left at the placeholder budget" $ do
            let placeholder =
                    scriptTx
                        & witsTxL . rdmrsTxWitsL %~ \(Redeemers m) -> Redeemers (Map.map (\(d, _) -> (d, ExUnits 0 0)) m)
                report = judge view (restate placeholder)
            failedChecks report `shouldBe` ["execution-budget"]
            report
                `shouldSatisfy` refusedFor
                    "execution-budget"
                    "a redeemer carries the placeholder budget"
        it "execution-budget: a total over the transaction limit" $ do
            let ExUnits limitMemory _ = params ^. ppMaxTxExUnitsL
                over =
                    scriptTx
                        & witsTxL . rdmrsTxWitsL %~ \(Redeemers m) ->
                            Redeemers (Map.map (\(d, _) -> (d, ExUnits (limitMemory + 1) 1)) m)
                -- the fee that pays for the budget the body asks for
                report = judge view (restate (withFee 10_000_000 over))
            failedChecks report `shouldBe` ["execution-budget"]
            report
                `shouldSatisfy` refusedFor
                    "execution-budget"
                    "total budget over the transaction limit"
        it "collateral: a script transaction naming none" $ do
            let report =
                    judge
                        view
                        (restate (scriptTx & bodyTxL . collateralInputsTxBodyL .~ Set.empty))
            failedChecks report `shouldBe` ["collateral"]
            report `shouldSatisfy` refusedFor "collateral" "no collateral input"
        it
            "collateral: a collateral that does not cover the percentage of the fee"
            $ do
                let thin = view{viewParams = params & ppCollateralPercentageL .~ 60_000}
                    report = judge thin scriptTx
                failedChecks report `shouldBe` ["collateral"]
                report
                    `shouldSatisfy` refusedFor
                        "collateral"
                        "collateral below the required percentage of the fee"
        it "balance: a fee the outputs do not account for" $ do
            let report =
                    judge
                        view
                        (spendC1 & bodyTxL . feeTxBodyL %~ \(Coin c) -> Coin (c + 1))
            failedChecks report `shouldBe` ["balance"]
            report
                `shouldSatisfy` refusedFor
                    "balance"
                    "inputs differ from outputs, fee and treasury donation in lovelace"
        it "balance: a treasury donation the outputs do not account for" $ do
            let report = judge view (spendC1 & bodyTxL . treasuryDonationTxBodyL .~ Coin 1)
            failedChecks report `shouldBe` ["balance"]
        it "payer: no spent input is the payer's" $ do
            let report = judge view{viewPayers = []} spendC1
            failedChecks report `shouldBe` ["payer"]
            report
                `shouldSatisfy` refusedFor "payer" "no spent input is the payer's"
        it "validity: a body with no upper bound" $ do
            let report =
                    judge
                        view
                        (spendC1 & bodyTxL . vldtTxBodyL .~ ValidityInterval SNothing SNothing)
            failedChecks report `shouldBe` ["validity"]
            report `shouldSatisfy` refusedFor "validity" "no upper bound"
        it
            "validity: an upper bound that is not after the tip, the deadline agreeing"
            $ do
                let report = judge view (transaction [c1] [] chainValue tip)
                failedChecks report `shouldBe` ["validity"]
                report
                    `shouldSatisfy` refusedFor "validity" "upper bound is not after the tip"
                findingDetail (finding "validity" report)
                    `shouldSatisfy` (not . Text.isInfixOf "upper bound is not the bundle's deadline")
        it
            "validity: an upper bound after the tip that is not the bundle's deadline"
            $ do
                let report = only (inspectDecoded view [(Just (endsLater + 1), Right spendC1)])
                failedChecks report `shouldBe` ["validity"]
                report
                    `shouldSatisfy` refusedFor "validity" "upper bound is not the bundle's deadline"
                findingDetail (finding "validity" report)
                    `shouldSatisfy` (not . Text.isInfixOf "upper bound is not after the tip")
        it
            "validity: an upper bound one slot after the tip equal to the deadline passes (the companion)"
            $ failedChecks (judge view (transaction [c1] [] chainValue (tip + 1)))
                `shouldBe` []
    describe
        "the integrity hash of a body that runs a Plutus V3 script over a datum"
        $ do
            let correct = integrityFor [PlutusV3] plutusRedeemers plutusDatums
                withoutLanguage = integrityFor [] plutusRedeemers plutusDatums
                withoutDatum = integrityFor [PlutusV3] plutusRedeemers (TxDats mempty)
            it
                "is stated by the ledger's own function as four hashes that differ, so omitting either input is seen"
                $ length (nub [correct, withoutLanguage, withoutDatum, SNothing])
                    `shouldBe` 4
            it
                "passes all ten checks when the body states the hash of the language view, the redeemers and the datum (the companion)"
                $ failedChecks (judge plutusView (plutusTx correct)) `shouldBe` []
            it
                "refuses the hash of a recomputation that leaves out the language view"
                $ do
                    let report = judge plutusView (plutusTx withoutLanguage)
                    failedChecks report `shouldBe` ["script-integrity"]
                    report
                        `shouldSatisfy` refusedFor
                            "script-integrity"
                            "the stated hash is not the recomputed one"
            it "refuses the hash of a recomputation that leaves out the datum" $ do
                let report = judge plutusView (plutusTx withoutDatum)
                failedChecks report `shouldBe` ["script-integrity"]
            it "refuses a body that states no hash at all" $
                failedChecks (judge plutusView (plutusTx SNothing))
                    `shouldBe` ["script-integrity"]
    describe
        "an output that is not resolved fails, and so does what needs its value"
        $ do
            it
                "inputs-resolved: an input of no transaction the chain or the bundle knows"
                $ do
                    let report = judge view (transaction [c1, c2] [] (2 * chainValue) endsLater)
                    failedChecks report `shouldBe` "inputs-resolved" : needingValues
                    report
                        `shouldSatisfy` refusedFor "inputs-resolved" "the chain holds no such transaction"
                    map (findingDetail . (`finding` report)) needingValues
                        `shouldSatisfy` all (Text.isInfixOf "not computed")
            it
                "inputs-resolved: a reference input unresolved is refused the same way, never skipped"
                $ do
                    let report = judge view (transaction [c1] [c2] chainValue endsLater)
                    failedChecks report `shouldBe` "inputs-resolved" : needingValues
            it
                "inputs-resolved: an index an earlier transaction of the bundle does not have"
                $ do
                    let first = spendC1
                        bad = TxIn (txIdTx first) (mkTxIxPartial 7)
                        second = transaction [bad] [] chainValue (endsLater + 1)
                        reports = inspectDecoded (chain [c1]) [entry first, entry second]
                    take 1 (map failedChecks reports) `shouldBe` [[]]
                    (reports !! 1)
                        `shouldSatisfy` refusedFor
                            "inputs-resolved"
                            "an earlier transaction of the bundle has no such output"
            it
                "inputs-resolved and inputs-unspent: a named output the chain no longer holds as live, the provider unable to say why"
                $ do
                    let report =
                            judge
                                view{viewGone = Set.fromList [c2]}
                                (transaction [c1, c2] [] (2 * chainValue) endsLater)
                    failedChecks report
                        `shouldBe` "inputs-resolved" : "inputs-unspent" : needingValues
                    report
                        `shouldSatisfy` refusedFor "inputs-unspent" "no longer live on the chain"
                    report
                        `shouldSatisfy` refusedFor "inputs-resolved" "returns no live output"
                    findingDetail (finding "inputs-unspent" report)
                        `shouldSatisfy` (not . Text.isInfixOf "spent by transaction")
    describe "a later body of the bundle reads what the earlier ones did" $ do
        let first = spendC1
            outFirst = created first
            secondOnFirst = transaction [outFirst] [] (chainValue - fee) endsLater
        it "accepts a later body that spends what the earlier one created" $
            map
                failedChecks
                (inspectDecoded (chain [c1]) [entry first, entry secondOnFirst])
                `shouldBe` [[], []]
        it
            "refuses a third body that spends what the second already spent, for that reason"
            $ do
                let third = transaction [outFirst] [] (chainValue - fee) (endsLater + 2)
                    reports =
                        inspectDecoded
                            (chain [c1])
                            [entry first, entry secondOnFirst, entry third]
                map failedChecks reports `shouldBe` [[], [], ["inputs-unspent"]]
                (reports !! 2)
                    `shouldSatisfy` refusedFor "inputs-unspent" "already spent by transaction 2"
        it
            "refuses a body that only references an output an earlier one spent, for that reason"
            $ do
                let pointer = transaction [c2] [c1] chainValue (endsLater + 1)
                    reports = inspectDecoded (chain [c1, c2]) [entry first, entry pointer]
                map failedChecks reports `shouldBe` [[], ["inputs-unspent"]]
        it
            "accepts a third body that spends what the second only referenced: a reference input does not consume"
            $ do
                let second = transaction [c2] [outFirst] chainValue (endsLater + 1)
                    third = transaction [outFirst] [] (chainValue - fee) (endsLater + 2)
                map
                    failedChecks
                    ( inspectDecoded
                        (chain [c1, c2])
                        [entry first, entry second, entry third]
                    )
                    `shouldBe` [[], [], []]
        it
            "reports the transactions in the bundle's order, from position 1, each under its own identity"
            $ do
                let reports = inspectDecoded (chain [c1]) [entry first, entry secondOnFirst]
                map reportPosition reports `shouldBe` [1, 2]
                map reportIdentity reports
                    `shouldSatisfy` ((== 2) . length . Set.fromList)
        it
            "an envelope that does not decode is one failed finding for each check, and the later bodies are still read"
            $ do
                let reports =
                        inspectDecoded
                            (chain [c1])
                            [(Just 1, Left "not a transaction"), entry first]
                map (length . failedChecks) reports `shouldBe` [10, 0]
    describe
        "a body whose validity flag is false is read as the ledger applies it"
        $ do
            let c3' = c3
                -- phase-2 invalid: it is included for its collateral, which it spends, and returns the collateral return alone
                invalid =
                    transaction [c1] [] chainValue endsLater
                        & isValidTxL .~ IsValid False
                        & bodyTxL . collateralInputsTxBodyL .~ Set.fromList [c3']
                        & bodyTxL . collateralReturnTxBodyL .~ SJust (output 5_000_000)
                normalOutput = created invalid
                collateralReturn = TxIn (txIdTx invalid) (mkTxIxPartial 1)
                after refs value =
                    inspectDecoded
                        (chain [c1, c3'])
                        [entry invalid, entry (transaction refs [] value (endsLater + 1))]
            it
                "refuses a later body that spends a normal output of it: it was never created"
                $ do
                    let reports = after [normalOutput] (chainValue - fee)
                    reports `shouldSatisfy` ((== 2) . length)
                    (reports !! 1)
                        `shouldSatisfy` refusedFor
                            "inputs-resolved"
                            "an earlier transaction of the bundle has no such output"
            it
                "accepts a later body that spends its collateral return (the companion)"
                $ do
                    let reports = after [collateralReturn] 5_000_000
                    map failedChecks reports `shouldBe` [[], []]
            it
                "accepts a later body that spends what it names as an input: it consumed only its collateral"
                $ do
                    let reports = after [c1] chainValue
                    map failedChecks reports `shouldBe` [[], []]
            it
                "refuses a later body that spends its collateral input, for that reason"
                $ do
                    let reports = after [c3'] chainValue
                    (reports !! 1)
                        `shouldSatisfy` refusedFor "inputs-unspent" "already spent by transaction 1"
    describe "the donation of a fold is part of the balance" $ do
        let donated = donating c1 chainValue 1_000_000 spendC1
        it
            "accepts a body whose inputs pay its outputs, its fee and its treasury donation"
            $ failedChecks (judge view donated) `shouldBe` []
        it "refuses a donation the inputs do not cover, for that reason" $ do
            let unbalanced =
                    donated
                        & bodyTxL . outputsTxBodyL
                            .~ StrictSeq.fromList [output (chainValue - fee)]
                report = judge view unbalanced
            failedChecks report `shouldBe` ["balance"]
    describe "the report" $ do
        let bodies = [entry spendC1]
            report =
                Report
                    { reportCommand = "insert"
                    , reportNetworkMagic = 42
                    , reportTipSlot = SlotNo tip
                    , reportReads = ["tip: slot 100"]
                    , reportTransactions = inspectDecoded view bodies
                    }
            asObject (Object o) = o
            asObject other = error ("not an object: " <> show other)
        it "passes when every check of every transaction passes" $
            reportPasses report `shouldBe` True
        it "does not pass when one check of one transaction fails" $
            reportPasses
                report
                    { reportTransactions = inspectDecoded view{viewPayers = []} bodies
                    }
                `shouldBe` False
        it "does not pass with no transaction at all" $
            reportPasses report{reportTransactions = []} `shouldBe` False
        it
            "does not pass when a transaction carries fewer than the ten findings"
            $ reportPasses
                report
                    { reportTransactions =
                        [ t{reportFindings = drop 1 (reportFindings t)}
                        | t <- reportTransactions report
                        ]
                    }
                `shouldBe` False
        it
            "is one JSON value naming the command, the network, the tip, the reads, the verdict and every check"
            $ do
                let value = asObject (reportValue report)
                KeyMap.keys value `shouldSatisfy` \ks ->
                    all
                        (`elem` ks)
                        [ "command"
                        , "network-magic"
                        , "tip-slot"
                        , "provider-reads"
                        , "passed"
                        , "transactions"
                        ]
                KeyMap.lookup "passed" value `shouldBe` Just (Bool True)
                KeyMap.lookup "command" value `shouldBe` Just (String "insert")
                case KeyMap.lookup "transactions" value of
                    Just (Array txs) -> do
                        length txs `shouldBe` 1
                        case toList txs of
                            [Object one] -> case KeyMap.lookup "checks" one of
                                Just (Array checks) -> length checks `shouldBe` 10
                                other -> error ("no checks: " <> show other)
                            other -> error ("not one transaction: " <> show other)
                    other -> error ("no transactions: " <> show other)
        it "says a failing report failed" $
            KeyMap.lookup
                "passed"
                ( asObject
                    ( reportValue
                        report
                            { reportTransactions = inspectDecoded view{viewPayers = []} bodies
                            }
                    )
                )
                `shouldBe` Just (Bool False)
  where
    -- a body altered in its redeemers states the integrity hash of the altered
    -- redeemers, so that only the budget is what the case changes
    restate tx =
        tx
            & bodyTxL . scriptIntegrityHashTxBodyL
                .~ computeScriptIntegrity
                    Set.empty
                    params
                    (tx ^. witsTxL . rdmrsTxWitsL)
                    mempty
