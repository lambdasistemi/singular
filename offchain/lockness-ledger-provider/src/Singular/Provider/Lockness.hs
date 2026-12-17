{- |
Module      : Singular.Provider.Lockness
Description : Singular's ledger provider over haskell-lockness
License     : Apache-2.0

The adapter from a haskell-lockness chain provider and submitter to
Singular's ledger-provider interface.
-}
module Singular.Provider.Lockness
    ( locknessLedgerProvider
    , tokenPath
    ) where

import Cardano.Ledger.TxIn (TxIn)
import Lockness.Seam.Provider (Provider)
import Lockness.Submit (Submitter)
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.LedgerProvider
    ( AcquireFailure (..)
    , Asset
    , HistoryFailure
    , LedgerProvider (..)
    , Network
    , ReadFailure (..)
    , SubmitResult (..)
    , TokenPath
    )
import Singular.Registry.TimeSource (TimeSource)

{- | Every acquisition and read through @provider@, every submission through
@submitter@; a request for another network than @network@ is refused before
anything is asked. @loadSource@ is the pinned network time each session
reads.
-}
locknessLedgerProvider
    :: Network
    -> IO (Either ReadFailure TimeSource)
    -> Provider
    -> Submitter
    -> LedgerProvider NoWitness IO
locknessLedgerProvider _ _ _ _ =
    LedgerProvider
        { acquire = \_ _ ->
            pure
                ( Left
                    ( AcquisitionReadFailure
                        (BackendReadFailure "not implemented")
                    )
                )
        , submitTx = \_ _ -> pure (SubmitFailed "not implemented")
        }

{- | The walk of the token from its live output, at the tip, back to the
newest of the checkpoints on its path or to its mint, each step's outputs
resolved.
-}
tokenPath
    :: Provider
    -> Network
    -> Asset
    -> [TxIn]
    -> IO (Either HistoryFailure TokenPath)
tokenPath _ _ _ _ =
    ioError (userError "tokenPath: not implemented")
