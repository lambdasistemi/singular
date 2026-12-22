-- Must not compile: the address sent to would no longer be the one shown.
module ByUpdateOfGiven (forge) where

import Singular.Registry.ProviderAddress
    ( ProviderAddress (..)
    , addressAsGiven
    )

forge :: ProviderAddress -> ProviderAddress
forge a = a{addressAsGiven = "http://elsewhere.invalid"}
