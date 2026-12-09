module Main (main) where

import Singular.Provider.Koios.ClientSpec qualified (spec)
import Singular.Provider.Koios.HttpSpec qualified (spec)
import Singular.Provider.Koios.RecordedSpec qualified (spec)
import Singular.Provider.Koios.RecorderSpec qualified (spec)
import Test.Hspec (hspec)

main :: IO ()
main = hspec $ do
    Singular.Provider.Koios.ClientSpec.spec
    Singular.Provider.Koios.HttpSpec.spec
    Singular.Provider.Koios.RecordedSpec.spec
    Singular.Provider.Koios.RecorderSpec.spec
