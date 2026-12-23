-- What another package may do with an address: make it from a text and read it.
module ByReading (reading) where

import Singular.Registry.ProviderAddress
    ( addressAsGiven
    , providerAddress
    , shownAddress
    )

reading :: String -> Maybe (String, String)
reading given =
    fmap
        (\a -> (addressAsGiven a, shownAddress a))
        (providerAddress given)
