{- |
Module      : Main
Description : The adapter's specs
License     : Apache-2.0
-}
module Main (main) where

import Singular.Provider.Lockness.SubmitSpec qualified as Submit
import Singular.Provider.Lockness.WalkSpec qualified as Walk
import Singular.Provider.LocknessSpec qualified as Lockness
import Test.Hspec (hspec)

main :: IO ()
main = hspec $ do
    Lockness.spec
    Walk.spec
    Submit.spec
