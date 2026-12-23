-- Must not compile: the text an address shows would become any text.
module ByUpdateOfShown (forge) where

import Singular.Registry.ProviderAddress
    ( ProviderAddress (..)
    , addressAsGiven
    , shownAddress
    )

forge :: ProviderAddress -> ProviderAddress
forge a = a{shownAddress = addressAsGiven a}
