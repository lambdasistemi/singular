-- Must not compile: an address comes from a text, through the reader.
module ByConstructor (forge) where

import Singular.Registry.ProviderAddress (ProviderAddress (..))

forge :: ProviderAddress
forge = ProviderAddress "http://elsewhere.invalid" "http://shown.invalid"
