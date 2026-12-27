{- |
Module      : Singular.CLI.Continue
Description : Go on with a run that was saved as a bundle
License     : Apache-2.0

A run that signs from a vault builds every transaction and saves them as one
bundle before the first is sent. 'continueRun' is the way to go on with such
a run after it stopped: it sends what the chain still lacks, one transaction
at a time.
-}
module Singular.CLI.Continue (continueRun) where

import Data.Aeson (Value)
import Data.Text (Text)

import Singular.CLI.Command (WriteSettings)
import Singular.CLI.Failure (Env, failWith)
import Singular.CLI.Receipt (OutcomeClass (..))

{- | Go on with the saved run of this whole bundle hash, looked for under the
state root given, or the usual one, among the signer's folders on this
network; the receipt of what was found and sent.
-}
continueRun
    :: Env
    -> Maybe FilePath
    -> WriteSettings
    -> Text
    -> IO Value
continueRun _ _ _ _ = failWith ProofMissing "continue is not implemented"
