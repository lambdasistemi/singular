{- |
Module      : Singular.State.StateMeasurementSpec
Description : The serialized size and the execution units of a genesis and of a fold
License     : Apache-2.0

The cost of the transactions the state script judges, measured through the
ledger's own script evaluator on the compiled validator: the serialized size of
the transaction and, for every script the transaction runs, its memory and steps.
The genesis is the builder's, with the stand-in application that mints the
configuration token; the fold is the builder's fold of one booked registration.
Each row prints its numbers as lines starting with @measurement:@ and fails when
a script is refused or reports no cost, so a run that measured nothing does not
pass. The numbers are recorded in
@specs\/855-configuration-token\/evidence\/measurements.md@.
-}
module Singular.State.StateMeasurementSpec (spec) where

import Lens.Micro ((^.))
import Test.Hspec

import Cardano.Ledger.Api.Tx (sizeTxF)
import Cardano.Ledger.Api.Tx.Out (mkBasicTxOut)
import Cardano.Ledger.BaseTypes (Inject (..))
import Cardano.Ledger.Plutus.ExUnits (ExUnits (..))
import Cardano.Tx.Ledger (ConwayTx)

import Singular.State.Fold (buildRegistrationFold)
import Singular.State.Genesis (buildGenesis)
import Singular.State.StateWorld

spec :: Spec
spec = describe "the measured transactions" $ do
    it "measures a genesis: size and the cost of every script it runs" $ do
        script <- stateScriptFor
        let payer = keyAddress 0x41
        world <-
            newWorld
                [ (seedOf, mkBasicTxOut payer (inject (ada 100)))
                , (txInOf '2' 0, mkBasicTxOut payer (inject (ada 10)))
                ]
        (tx, _) <-
            withSession world $ \session ->
                buildGenesis
                    session
                    script
                    seedOf
                    standInPolicy
                    payer
                    []
                    standInCreation
                    >>= expectBuilt
        report world "genesis" tx
    it
        "measures a fold of one booked registration: size and the cost of every script it runs"
        $ do
            rg <- newRegistered
            refs <- book rg 'm' [bookedKey "one" processingDeadline]
            tx <-
                withSession (rgWorld rg) $ \session ->
                    buildRegistrationFold
                        session
                        (rgScript rg)
                        standInApplication
                        (rgRegistry rg)
                        refs
                        (rgFolder rg)
                        >>= expectBuilt
            report (rgWorld rg) "fold" tx

report :: World -> String -> ConwayTx -> Expectation
report world label tx = do
    judged <- judge world tx
    putStrLn
        ( "measurement: "
            <> label
            <> " size="
            <> show (tx ^. sizeTxF)
            <> " bytes"
        )
    mapM_
        ( \(index, (purpose, verdict)) -> case verdict of
            Right (ExUnits memory steps) ->
                putStrLn
                    ( "measurement: "
                        <> label
                        <> " script "
                        <> show (index :: Int)
                        <> " "
                        <> show purpose
                        <> " memory="
                        <> show memory
                        <> " steps="
                        <> show steps
                    )
            Left why -> expectationFailure (label <> ": a script was refused: " <> why)
        )
        (zip [0 ..] judged)
    judged `shouldSatisfy` everyScriptAccepts
