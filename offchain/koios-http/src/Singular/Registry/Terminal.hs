{-# LANGUAGE LambdaCase #-}

{- | The sole live terminal composition: shared HTTP/client/Wire, the generic
Koios constructor, pinned time input, and explicit receipt sinks. The signed
raw Koios submitter is the allowlisted composition because the transport
submits sealed bytes without leaking an unsigned node capability.
-}
module Singular.Registry.Terminal
    ( Capabilities (..)
    , withReads
    , withReaderReads
    , withWrites
    , withReadsObserved
    , withWritesObserved
    , newCapabilities
    , submitWithWallet
    , tracedReads
    ) where

import Cardano.Tx.Ledger (ConwayTx)
import Control.Exception (ErrorCall (..), throwIO)
import Control.Monad qualified
import Control.Tracer (Tracer)
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.Text qualified as Text
import Singular.Provider.Koios.Client qualified as Client
import Singular.Provider.Koios.Evidence (publicEvidence)
import Singular.Provider.Koios.Http
    ( HttpConfig (..)
    , defaultHttpConfig
    , newHttpTransport
    )
import Singular.Provider.Koios.Provider (koiosProvider)
import Singular.Provider.Koios.Runtime (koiosSource, newIORuntime)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Confirmation (awaitTransaction)
import Singular.Registry.Evidence (NoWitness, unverifiedVerifier)
import Singular.Registry.LedgerProvider
    ( LedgerProvider
    , Network (..)
    , SubmitResult (..)
    )
import Singular.Registry.LibrarySubmit (librarySubmission)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.ProviderTrace (tracedLedgerProvider)
import Singular.Registry.SessionEvidence (observeProvider)
import Singular.Registry.SessionIO (withLatest)
import Singular.Registry.SessionIO qualified as SessionIO
import Singular.Registry.Signing (signTx, signedTx)
import Singular.Registry.TimeSource (loadPinnedSource)
import Singular.Registry.Trace (BackendEvent, ReadEvent)
import Singular.Registry.Wait (boundedSignedSubmission)
import Singular.Registry.Wallet (Wallet (..))

{- | Owner, lifetime and concurrency contract for the callback buffers.

The two buffers below belong to the single 'Capabilities' value this
function returns. Lifetime: one acquisition via 'withReadsObserved' or 'withReaderReads'
owns one pair; separate capabilities never share a buffer. The
product is single-threaded: callbacks run on the calling thread via
'newIORuntime' and 'observeProvider'; 'atomicModifyIORef'' makes one
callback append atomic, it does not share state across threads and no
thread outlives the command. Buffers store newest-first and reverse on
read, so repeated append is O(1) while 'capFacts' and 'capTrace'
observe call order including partial evidence after exceptions.
-}
newCapabilities
    :: Tracer IO BackendEvent
    -> ProviderSettings
    -> IO (Capabilities NoWitness IO)
newCapabilities backend settings = do
    rawRev <- newIORef []
    factsRev <- newIORef []
    runtime <-
        newIORuntime
            backend
            ( \event ->
                atomicModifyIORef'
                    rawRev
                    (\previous -> (event : previous, ()))
            )
    transport <-
        newHttpTransport
            (defaultHttpConfig (Text.pack (providerUrl settings)))
                { httpTokenFile = providerTokenFile settings
                }
            >>= either (throwIO . ErrorCall . Text.unpack . Client.publicReason) pure
    submission <- librarySubmission settings
    let network = Network (providerMagic settings)
        provider =
            observeProvider
                unverifiedVerifier
                ( \fact ->
                    atomicModifyIORef' factsRev (\previous -> (fact : previous, ()))
                )
                $ koiosProvider
                    runtime
                    network
                    ( loadPinnedSource
                        (providerMagic settings)
                        (providerTimeDirectory settings)
                    )
                    (Client.Koios Client.defaultClientConfig transport)
    pure
        Capabilities
            { capReads = (network, provider)
            , capSubmit = boundedSignedSubmission 300 submission
            , capConfirm = awaitTransaction provider network
            , capFacts = reverse <$> readIORef factsRev
            , capTrace = publicEvidence . reverse <$> readIORef rawRev
            }

{- | The capabilities for the named provider, its own mechanics traced into the
first tracer. Startup validates the pinned network context in its own
acquisition, read into the second tracer; it is never spliced into a built
body.
-}
withReads
    :: Tracer IO BackendEvent
    -> Tracer IO ReadEvent
    -> ProviderSettings
    -> (Capabilities NoWitness IO -> IO a)
    -> IO a
withReads backend reading = withReadsObserved backend reading (const (pure ()))

-- | Register evidence before startup can read or refuse.
withReadsObserved
    :: Tracer IO BackendEvent
    -> Tracer IO ReadEvent
    -> (Capabilities NoWitness IO -> IO ())
    -> ProviderSettings
    -> (Capabilities NoWitness IO -> IO a)
    -> IO a
withReadsObserved backend reading observe settings action = do
    capabilities <- newCapabilities backend settings
    observe capabilities
    withLatest (tracedReads koiosSource reading capabilities) $ \session ->
        Control.Monad.void (SessionIO.parameters session)
    action capabilities

{- | Acquire the reader's capabilities without builder startup.

The reader observes the provider's served network before classifying a key.
It needs neither protocol parameters nor a time conversion. The callback owns
one capability value; each provider acquisition releases its session on return
or exception, and the caller retains that session's measured trace. No worker
or mutable buffer is shared with another command.
-}
withReaderReads
    :: Tracer IO BackendEvent
    -> ProviderSettings
    -> (Capabilities NoWitness IO -> IO a)
    -> IO a
withReaderReads backend settings action =
    newCapabilities backend settings >>= action

{- | The same, opening the provider with no wallet threshold.
Its reads are traced into the second tracer. The wallet argument is
gone: a staged run holds no key at all, so nothing here may demand one.
-}
withWrites
    :: Tracer IO BackendEvent
    -> Tracer IO ReadEvent
    -> ProviderSettings
    -> (Capabilities NoWitness IO -> IO a)
    -> IO a
withWrites backend reading = withWritesObserved backend reading (const (pure ()))

{- | Startup with no wallet threshold. No wallet is demanded: the
operation judges its own signer where it signs. Opening reads the
provider; the operation judges the wallet where its cost
is measured.
-}
withWritesObserved
    :: Tracer IO BackendEvent
    -> Tracer IO ReadEvent
    -> (Capabilities NoWitness IO -> IO ())
    -> ProviderSettings
    -> (Capabilities NoWitness IO -> IO a)
    -> IO a
withWritesObserved = withReadsObserved

-- | Sign with the caller's explicit wallet and confirm only these signed bytes.
submitWithWallet
    :: Wallet -> Capabilities w IO -> ConwayTx -> IO ConwayTx
submitWithWallet wallet capabilities unsigned = do
    let signed = signTx wallet unsigned
    capSubmit capabilities signed >>= \case
        SubmitAccepted _ -> pure ()
        SubmitRefused reason -> throwIO (ErrorCall ("tx rejected: " <> show reason))
        other -> throwIO (ErrorCall ("tx submission unavailable: " <> show other))
    capConfirm capabilities (signedTx signed)
    pure (signedTx signed)

{- | The capabilities' provider with its reads traced into this tracer, under
the source name its reads report.
-}
tracedReads
    :: Text.Text
    -> Tracer IO ReadEvent
    -> Capabilities w IO
    -> (Network, LedgerProvider w IO)
tracedReads source tracer capabilities =
    let (network, provider) = capReads capabilities
    in  (network, tracedLedgerProvider source tracer provider)
