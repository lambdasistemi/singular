{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

{- | End-to-end startup over the generated private node's raw HTTP facade.
The source actor owns LSQ, full-block history and independent genesis funding;
the specs receive the shipping shared HTTP capabilities and use explicit
private genesis signing material for their transactions. Source-bound runs
retain every independent source exchange and the actual constructor's facts,
including when an accepting or refusing assertion fails.
-}
module Singular.Registry.E2E.Fixture
    ( withDevnetCapabilities
    , withDevnetSource
    , withDevnetObserved
    , Posted (..)
    , withRecordedWrites
    , keepPrivateValue
    ) where

import Cardano.Ledger.Api.Tx (txIdTx)
import Cardano.Ledger.Binary
    ( DecoderError
    , decCBOR
    , decodeFullAnnotator
    )
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Node.Client.E2E.Setup
    ( genesisAddr
    , genesisDir
    , genesisSignKey
    )
import Cardano.Tx.Ledger (ConwayTx)
import Control.Concurrent.MVar (newMVar, withMVar)
import Control.Exception (finally)
import Control.Monad (guard)
import Data.Aeson (Value, encode, object, withObject, (.:), (.=))
import Data.Aeson.Types (Parser, parseMaybe)
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Lazy qualified as LBS
import Data.IORef
    ( atomicModifyIORef'
    , newIORef
    , readIORef
    , writeIORef
    )
import Data.Text (Text)
import Data.Text.Encoding qualified as TE
import Data.Unique (hashUnique, newUnique)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.Private.Codec (txIdHex)
import Singular.Registry.Private.Facade
    ( Facade (..)
    , GenesisFunding (..)
    , withGeneratedFacade
    )
import Singular.Registry.ProviderSettings (ProviderSettings)
import Singular.Registry.Terminal (withWritesObserved)
import Singular.Registry.Wallet (Wallet (..), walletFromSignKey)
import System.Directory (createDirectoryIfMissing)
import System.Environment (lookupEnv)
import System.FilePath ((</>))
import System.IO (IOMode (AppendMode), hFlush, withBinaryFile)

withDevnetCapabilities
    :: (Integer -> Capabilities NoWitness IO -> IO a) -> IO a
withDevnetCapabilities action =
    withDevnetSource (\start _ _ caps -> action start caps)

{- | Private source inspection is confined to the E2E fixture callback.
Ordinary consumers still receive only withDevnetCapabilities.
-}
withDevnetSource
    :: (Integer -> Facade -> Wallet -> Capabilities NoWitness IO -> IO a)
    -> IO a
withDevnetSource action =
    withDevnetObserved
        (\start facade wallet caps _ -> action start facade wallet caps)

{- | One transaction the facade received on its submit endpoint, in the order
received: its identity in hex and the status of the answer it was given.
-}
data Posted = Posted
    { postedIdentity :: Text
    , postedStatus :: Int
    }
    deriving stock (Eq, Show)

{- | 'withDevnetSource', and the transactions the facade received so far on its
submit endpoint, read from the facade's own record of its exchanges: what a
program under test sent, seen from outside the program.
-}
withDevnetObserved
    :: ( Integer
         -> Facade
         -> Wallet
         -> Capabilities NoWitness IO
         -> IO [Posted]
         -> IO a
       )
    -> IO a
withDevnetObserved action = do
    directory <- genesisDir
    posts <- newIORef []
    let wallet = (walletFromSignKey 42 genesisSignKey){walletAddr = genesisAddr}
        received = readIORef posts
        remember event = case postedOf event of
            Just posted -> atomicModifyIORef' posts (\seen -> (seen <> [posted], ()))
            Nothing -> pure ()
        run observer =
            withGeneratedFacade
                FundGenesis
                directory
                (\event -> remember event >> observer event)
                $ \start facade ->
                    withRecordedWrites (facadeSettings facade) $ \caps ->
                        action start facade wallet caps received
    evidence <- lookupEnv "SINGULAR_PROVIDER_CONTROL_EVIDENCE"
    case evidence of
        Nothing -> run (const (pure ()))
        Just root -> do
            identity <- hashUnique <$> newUnique
            let destination = root </> ("e2e-source-" <> show identity)
            createDirectoryIfMissing True destination
            serial <- newMVar ()
            withBinaryFile
                (destination </> "independent-sources.jsonl")
                AppendMode
                $ \handle ->
                    run
                        ( \event -> withMVar serial $ \_ -> do
                            LBS.hPut handle (encode event <> "\n")
                            hFlush handle
                        )

-- | The submission an exchange of the facade records, if it is one.
postedOf :: Value -> Maybe Posted
postedOf = parseMaybe $ withObject "exchange" $ \o -> do
    kind <- o .: "kind" :: Parser Text
    method <- o .: "method" :: Parser Text
    path <- o .: "path" :: Parser Text
    guard
        ( kind == "http-ledger-exchange"
            && method == "POST"
            && path == "/api/v1/submittx"
        )
    status <- o .: "status"
    encoded <- o .: "requestBytes" :: Parser Text
    raw <- either fail pure (B16.decode (TE.encodeUtf8 encoded))
    transaction <-
        either
            (fail . show)
            pure
            ( decodeFullAnnotator
                (eraProtVerHigh @ConwayEra)
                "a posted transaction"
                decCBOR
                (LBS.fromStrict raw)
                :: Either DecoderError ConwayTx
            )
    pure (Posted (txIdHex (txIdTx transaction)) status)

-- | Retain each actual constructor even when funding refuses before its body.
withRecordedWrites
    :: ProviderSettings
    -> (Capabilities NoWitness IO -> IO a)
    -> IO a
withRecordedWrites settings action = do
    observed <- newIORef Nothing
    finally
        ( withWritesObserved
            mempty
            mempty
            (writeIORef observed . Just)
            settings
            action
        )
        ( readIORef observed
            >>= maybe
                (pure ())
                ( \caps -> do
                    facts <- capFacts caps
                    trace <- capTrace caps
                    keepPrivateValue
                        "e2e-actual-provider-evidence"
                        (object ["facts" .= facts, "rawSources" .= trace])
                )
        )

-- | The existing opt-in private fixture directory. No key material is saved.
keepPrivateValue :: String -> Value -> IO ()
keepPrivateValue label value = do
    evidence <- lookupEnv "SINGULAR_PROVIDER_CONTROL_EVIDENCE"
    case evidence of
        Nothing -> pure ()
        Just root -> do
            identity <- hashUnique <$> newUnique
            createDirectoryIfMissing True root
            LBS.writeFile
                (root </> (label <> "-" <> show identity <> ".json"))
                (encode value <> "\n")
