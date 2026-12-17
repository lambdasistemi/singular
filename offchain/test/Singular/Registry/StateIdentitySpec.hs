{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.StateIdentitySpec
Description : A failed read of the state token is not an empty registry
License     : Apache-2.0

The state output is found by reading the outputs that hold the state token.
A read that fails says nothing about the registry, so it is reported as the
read's own failure and never as a missing state output.
-}
module Singular.Registry.StateIdentitySpec (spec) where

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value (AssetName (..), PolicyID (..))
import Control.Monad (forM_)
import Data.ByteString qualified as BS
import Data.Maybe (fromJust)
import Test.Hspec

import Singular.Registry.Evidence (Evidenced (..))
import Singular.Registry.LedgerProvider qualified as LP
import Singular.Registry.StateToken
    ( IdentityRefusal (..)
    , findStateOutput
    )
import Singular.Registry.StubSession (stubSession)

spec :: Spec
spec = describe "the state read" $ do
    it "is unreadable, with the read's failure, when the read fails"
        $ forM_
            [ LP.BackendReadFailure "the service answered out of shape"
            , LP.ProviderUnavailable (LP.WithheldText "rebuilding")
            ]
        $ \failure ->
            answering (Left failure)
                `shouldReturn` Just (IdentityUnreadable failure)
    it "is missing when the read answers that nothing holds the token" $
        answering (Right (Evidenced [] Nothing))
            `shouldReturn` Just StateOutputMissing
  where
    answering answer =
        either Just (const Nothing)
            <$> findStateOutput
                token
                stubSession{LP.outputs = const (pure answer)}
    token =
        ( PolicyID (ScriptHash (fromJust (hashFromBytes (BS.replicate 28 1))))
        , AssetName "state"
        )
