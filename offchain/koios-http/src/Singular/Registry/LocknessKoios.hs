{- |
Module      : Singular.Registry.LocknessKoios
Description : haskell-lockness's Koios provider and submitter for the settings
License     : Apache-2.0

The one place a program names the chain service: the settings give
haskell-lockness's Koios provider and submitter, and the adapter turns them
into Singular's 'LedgerProvider'. Nothing is asked of the service here.
-}
module Singular.Registry.LocknessKoios
    ( locknessKoios
    , locknessKoiosBounded
    , verbatimSubmission
    , boundedAnswers
    , tellingHandOver
    , withLocknessKoios
    , withLocknessKoiosObserved
    ) where

import Control.Exception (finally)
import Data.Bifunctor (first)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.Text (Text)
import Data.Text qualified as Text
import Lockness.Koios (Config (..), defaultConfig, koiosProvider)
import Lockness.Koios.Submitter (koiosSubmitter)
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Provider (Provider)
import Lockness.Submit (Submitter)
import Singular.Provider.Lockness
    ( locknessLedgerProviderObserved
    , submitVerbatim
    , tellingHandOver
    )
import Singular.Provider.Lockness.Verdict (boundedAnswers)
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.LedgerProvider
    ( LedgerProvider (..)
    , Network (..)
    , ReadFailure (..)
    , Session (..)
    , SubmitResult
    )
import Singular.Registry.NetworkTime (validateNetworkTime)
import Singular.Registry.ProviderAddress
    ( addressAsGiven
    , shownAddress
    )
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.ServiceEvidence (ServiceEvent (..))
import Singular.Registry.Signing (SignedTx)
import Singular.Registry.TimeSource
    ( TimeSource (..)
    , loadPinnedSource
    )
import Singular.Registry.Trace (startTimer)
import Singular.Registry.Wait (boundedSignedSubmission)

{- | The provider and the submitter for the settings. A URL that is none or
a token file that cannot be read is the reason neither is built.
-}
locknessKoios
    :: ProviderSettings -> IO (Either Text (Provider, Submitter))
locknessKoios settings = do
    provider <- koiosProvider config
    submitter <- koiosSubmitter config
    pure (first unnamed ((,) <$> provider <*> submitter))
  where
    config =
        ( defaultConfig
            (O.Network (fromIntegral (providerMagic settings)))
            (Text.pack (addressAsGiven address))
        )
            { configTokenFile = providerTokenFile settings
            }
    address = providerUrl settings
    -- the library's refusals may name the address or the token file: neither
    -- the address's secret parts nor the file's path reach what the command
    -- writes
    unnamed = unnamedToken . unnamedAddress
    unnamedAddress =
        Text.replace
            (Text.pack (addressAsGiven address))
            (Text.pack (shownAddress address))
    unnamedToken reason = case providerTokenFile settings of
        -- an empty path names nothing, and 'Text.replace' raises on one
        Just path@(_ : _) ->
            Text.replace (Text.pack path) "(not shown)" reason
        _ -> reason

{- | 'locknessKoios' for a caller that publishes the submitter's own answer: no
answer carries the service's words.
-}
locknessKoiosBounded
    :: ProviderSettings -> IO (Either Text (Provider, Submitter))
locknessKoiosBounded =
    fmap (fmap (fmap boundedAnswers)) . locknessKoios

{- | A submission whose refusal is the node's answer word for word, bounded in
time as the commands' own submissions are: for a diagnostic tool that judges
that answer, never for a receipt, a journal or a trace.
-}
verbatimSubmission
    :: ProviderSettings -> IO (Either Text (SignedTx -> IO SubmitResult))
verbatimSubmission settings =
    fmap (boundedSignedSubmission 300 . submitVerbatim . snd)
        <$> locknessKoios settings

-- | Run an action with Singular's provider over the settings.
withLocknessKoios
    :: ProviderSettings
    -> (LedgerProvider NoWitness IO -> IO a)
    -> IO (Either Text a)
withLocknessKoios = withLocknessKoiosObserved (\_ -> pure ())

{- | 'withLocknessKoios' with every session's events reported: its opening,
the network time it read, the operations asked of the service and its
closing. Operations asked while a session is acquired are reported before
its opening.
-}
withLocknessKoiosObserved
    :: (ServiceEvent -> IO ())
    -> ProviderSettings
    -> (LedgerProvider NoWitness IO -> IO a)
    -> IO (Either Text a)
withLocknessKoiosObserved report settings use =
    locknessKoios settings >>= traverse (use . built)
  where
    magic = providerMagic settings
    network = Network magic
    time = loadPinnedSource magic (providerTimeDirectory settings)
    built (provider, submitter) =
        LedgerProvider
            { acquire = \requested action -> do
                -- each acquisition keeps the time it read, so that the
                -- session it opens is reported with it
                loaded <- newIORef Nothing
                let keeping = do
                        elapsed <- startTimer
                        source <- time
                        milliseconds <- elapsed
                        writeIORef loaded (Just (milliseconds, validated source))
                        pure source
                acquire
                    (adapted keeping)
                    requested
                    (reported loaded action)
            , submitTx = submitTx (adapted time)
            }
      where
        adapted source =
            locknessLedgerProviderObserved
                (\identity -> report . ServiceAsked identity)
                network
                source
                provider
                submitter
    -- the source as a session reports it: read and validated, or refused
    validated source = do
        whole@(TimeSource manifest genesis eras) <- source
        _ <-
            first
                NetworkTimeRefusal
                (validateNetworkTime magic manifest genesis eras)
        pure whole
    reported loaded action session = do
        let identity = sessionId session
        report (ServiceOpened identity network)
        readIORef loaded
            >>= mapM_
                ( \(milliseconds, source) ->
                    report $ case source of
                        Left failure ->
                            ServiceTimeRefused identity milliseconds failure
                        Right whole ->
                            ServiceTimeRead identity milliseconds whole
                )
        action session
            `finally` report (ServiceClosed identity)
