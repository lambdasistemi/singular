{-# LANGUAGE AllowAmbiguousTypes #-}
{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}
{-# LANGUAGE TypeOperators #-}

{- |
Module      : Singular.Registry.ConfirmationRefusalSpec
Description : What a confirmation does with a failed read of the output it waits for
License     : Apache-2.0

A confirmation waits for the output to appear. Only an output that is not
there yet is waited for; every other way the read can fail ends the wait at
once with that failure. The ways a read can fail are taken from the type, so
a new one has to be given here.
-}
module Singular.Registry.ConfirmationRefusalSpec (spec) where

import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Api.Tx (mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body (mkBasicTxBody, outputsTxBodyL)
import Cardano.Ledger.Api.Tx.Out (mkBasicTxOut)
import Cardano.Ledger.BaseTypes (Network (Testnet), TxIx (..))
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value (MaryValue (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (forM_)
import Data.ByteString qualified as BS
import Data.IORef
    ( atomicModifyIORef'
    , modifyIORef'
    , newIORef
    , readIORef
    )
import Data.Maybe (fromJust)
import Data.Proxy (Proxy (..))
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import GHC.Generics
import Lens.Micro ((&), (.~))
import Singular.Registry.Confirmation
import Singular.Registry.Evidence
    ( Evidenced (..)
    , SessionId (..)
    )
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider qualified as LP
import Singular.Registry.NetworkTime (NetworkTimeFailure (..))
import Singular.Registry.StubSession (stubSession)
import Test.Hspec

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Core (TxOut)

spec :: Spec
spec = describe "a confirmation whose read of the output fails" $ do
    it
        "ends at once with that failure, unless the output is only not there yet"
        $ forM_ failures
        $ \failure -> do
            (result, pauses) <- confirming failure
            if failure == LP.MissingOutput awaited
                then (result, pauses) `shouldBe` (Nothing, [1])
                else (result, pauses) `shouldBe` (Just failure, [])
    it "is asked about every way a read can fail" $
        Set.fromList (map (takeWhile (/= ' ') . show) failures)
            `shouldBe` Set.fromList (constructors @(Rep LP.ReadFailure))

failures :: [LP.ReadFailure]
failures =
    [ LP.ReleasedSession (SessionId "released")
    , LP.MissingOutput awaited
    , LP.MissingOutput (TxIn (txIdTx transaction) (TxIx 1))
    , LP.ConflictingOutput awaited
    , LP.BackendReadFailure "the service answered out of shape"
    , LP.ProviderUnavailable (LP.WithheldText "rebuilding")
    , LP.NetworkTimeRefusal (UnknownTimeNetwork 1)
    ]

paid :: TxOut ConwayEra
paid =
    mkBasicTxOut
        (Addr Testnet (ScriptHashObj script) StakeRefNull)
        (MaryValue (Coin 2000000) mempty)
  where
    script = ScriptHash (fromJust (hashFromBytes (BS.replicate 28 1)))

transaction :: ConwayTx
transaction =
    mkBasicTx (mkBasicTxBody & outputsTxBodyL .~ StrictSeq.singleton paid)

awaited :: TxIn
awaited = TxIn (txIdTx transaction) (TxIx 0)

{- | Confirm the transaction over a session whose first read of the output
fails this way and whose later ones find it: the failure the wait ended with,
if it did, and the pauses it made.
-}
confirming :: LP.ReadFailure -> IO (Maybe LP.ReadFailure, [Int])
confirming failure = do
    asked <- newIORef (0 :: Int)
    pauses <- newIORef []
    let session =
            stubSession
                { LP.outputs = \_ -> do
                    earlier <- atomicModifyIORef' asked (\n -> (n + 1, n))
                    pure $
                        if earlier == 0
                            then Left failure
                            else Right (Evidenced [(awaited, paid)] Nothing)
                }
        provider =
            LP.LedgerProvider
                { LP.acquire = \_ action -> Right <$> action session
                , LP.submitTx = \_ _ -> fail "a confirmation submits nothing"
                }
        runtime =
            ConfirmationRuntime
                { currentPosixMs = pure 0
                , pausePolling = \seconds -> modifyIORef' pauses (<> [seconds])
                , attemptWindowRead = fmap Right
                , boundedConfirmation = \_ _ action ->
                    action >>= \case
                        Right answer -> pure (Right answer)
                        Left _ -> fail "the window closed"
                }
    result <-
        confirmTransaction runtime provider (LP.Network 42) transaction
    ended <- case result of
        Right () -> pure Nothing
        Left (ConfirmationReadFailure actual) -> pure (Just actual)
        Left other -> fail ("another kind of failure: " <> show other)
    (ended,) <$> readIORef pauses

-- | The names of the constructors of a type, from its generic shape.
class Constructors f where
    constructors :: [String]

instance (Constructors f) => Constructors (D1 d f) where
    constructors = constructors @f

instance (Constructors a, Constructors b) => Constructors (a :+: b) where
    constructors = constructors @a <> constructors @b

instance (Constructor c) => Constructors (C1 c f) where
    constructors = [conName (M1 Proxy :: M1 C c Proxy ())]
