module Main (main) where

import Singular.Provider.Koios.ClientSpec qualified (spec)
import Singular.Provider.Koios.HttpSpec qualified (spec)
import Singular.Provider.Koios.RecordedSpec qualified (spec)
import Singular.Provider.Koios.RecorderSpec qualified (spec)
import Test.Hspec (describe, hspec)
import Test.Tags (Area (..), tagged)

main :: IO ()
main = hspec $ do
    describe
        (tagged "Singular.Provider.Koios.Client" [Provider])
        Singular.Provider.Koios.ClientSpec.spec
    describe
        (tagged "Singular.Provider.Koios.Http" [Provider])
        Singular.Provider.Koios.HttpSpec.spec
    describe
        (tagged "Singular.Provider.Koios.Recorder" [Provider, History])
        Singular.Provider.Koios.RecorderSpec.spec
    describe
        (tagged "Singular.Provider.Koios.Recorded" [Provider, History])
        Singular.Provider.Koios.RecordedSpec.spec
