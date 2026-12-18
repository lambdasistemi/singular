{- |
Module      : Main
Description : The adapter's specs
License     : Apache-2.0
-}
module Main (main) where

import Singular.Provider.Lockness.SubmitSpec qualified (spec)
import Singular.Provider.Lockness.TransactionsSpec qualified (spec)
import Singular.Provider.Lockness.WalkSpec qualified (spec)
import Singular.Provider.LocknessSpec qualified (spec)
import Test.Hspec (describe, hspec)
import Test.Tags (Area (..), tagged)

main :: IO ()
main = hspec $ do
    describe
        (tagged "Singular.Provider.Lockness" [Provider])
        Singular.Provider.LocknessSpec.spec
    describe
        (tagged "Singular.Provider.Lockness.Walk" [Provider, History])
        Singular.Provider.Lockness.WalkSpec.spec
    describe
        (tagged "Singular.Provider.Lockness.Submit" [Provider, Submit])
        Singular.Provider.Lockness.SubmitSpec.spec
    describe
        (tagged "Singular.Provider.Lockness.Transactions" [Provider, History])
        Singular.Provider.Lockness.TransactionsSpec.spec
