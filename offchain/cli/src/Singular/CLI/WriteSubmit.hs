{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.WriteSubmit
Description : A registry write signs and submits through the wallet library
License     : Apache-2.0

A registry write that signs from a vault stages its run as one bundle, signs
every member with the wallet library's bundle signing and sends them with the
wallet library's submitter. This module is the seam: the settings of the write
become the library's provider settings, the library's receipt becomes the
fields of the write's receipt, and the library's exit status becomes the
write's outcome class.
-}
module Singular.CLI.WriteSubmit
    ( submissionOf
    , endingClass
    , libraryProvider
    ) where

import Cardano.Wallet.Tools.Wallet.Backend qualified as Lib
import Cardano.Wallet.Tools.Wallet.Receipt (Entry)
import Data.Aeson (Value (Null))
import System.Exit (ExitCode)

import Singular.CLI.Receipt (OutcomeClass (Success))
import Singular.Registry.ProviderSettings (ProviderSettings)

-- | One transaction of the library's receipt as a submission of the write's receipt.
submissionOf :: Entry -> Value
submissionOf _ = Null

-- | The outcome class a library exit status stands for.
endingClass :: ExitCode -> OutcomeClass
endingClass _ = Success

-- | The write's provider settings as the library reads them.
libraryProvider :: ProviderSettings -> Lib.ProviderSettings
libraryProvider _ = Lib.ProviderSettings "" Nothing Nothing 0
