{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE ScopedTypeVariables #-}

{- |
Module      : Singular.Provider.Lockness.Operations
Description : What a haskell-lockness provider was asked, and how it answered
License     : Apache-2.0

The adapter sees a provider's operations, not its transport. This is the
record of that: one entry per operation, with its name, the request, how it
ended, how many entries it answered and how long it took. Bytes on the wire,
attempts and raw answer bodies are not observable here.
-}
module Singular.Provider.Lockness.Operations
    ( Operation (..)
    , OperationOutcome (..)
    , observedProvider
    ) where

import Control.Exception (SomeException, throwIO, try)
import Data.Text (Text)
import Data.Text qualified as Text
import Lockness.Seam.Objects
    ( OperationAnswer (..)
    , Refusal (..)
    )
import Lockness.Seam.Provider (Provider (..))
import Singular.Registry.Trace
    ( ErrorClass (..)
    , errorClassOf
    , startTimer
    )

-- | One operation a provider was asked for.
data Operation = Operation
    { operationName :: Text
    -- ^ The operation's name in the Lockness data format
    , operationRequest :: Text
    -- ^ The request as asked
    , operationOutcome :: OperationOutcome
    , operationEntries :: Maybe Int
    -- ^ How many entries the answer holds, where it holds a list
    , operationMillis :: Double
    }
    deriving stock (Eq, Show)

-- | How an operation ended.
data OperationOutcome
    = OperationAnswered
    | -- | The provider refused it, by the refusal's name
      OperationRefused Text
    | -- | It threw; the class of what was thrown, never its message
      OperationFailed Text
    deriving stock (Eq, Show)

-- | The provider with every operation recorded as it ends.
observedProvider :: (Operation -> IO ()) -> Provider -> Provider
observedProvider record provider =
    Provider
        { providerOutputs =
            recording "outputs" counted (providerOutputs provider)
        , providerProtocolParameters =
            recording
                "protocol-parameters"
                uncounted
                (providerProtocolParameters provider)
        , providerNetworkTime =
            recording
                "network-time"
                uncounted
                (providerNetworkTime provider)
        , providerScriptRegistered =
            recording
                "script-registered"
                uncounted
                (providerScriptRegistered provider)
        , providerMintRecord =
            recording
                "mint-record"
                uncounted
                (providerMintRecord provider)
        , providerHistory =
            recording "history" counted (providerHistory provider)
        , providerInclusion =
            recording "inclusion" counted (providerInclusion provider)
        , providerTransactions =
            recording
                "transactions"
                counted
                (providerTransactions provider)
        , providerLineage =
            recording "lineage" uncounted (providerLineage provider)
        , providerTip = recording "tip" uncounted (providerTip provider)
        , providerServedNetwork =
            recording
                "served-network"
                uncounted
                (providerServedNetwork provider)
        , providerProfile =
            recording "profile" uncounted (providerProfile provider)
        , providerPoints =
            recording "points" counted (providerPoints provider)
        }
  where
    counted
        :: (Foldable f) => OperationAnswer (f a) witness -> Maybe Int
    counted = Just . length . answerValue
    uncounted :: answer -> Maybe Int
    uncounted = const Nothing
    recording
        :: (Show request)
        => Text
        -> (answer -> Maybe Int)
        -> (request -> IO (Either Refusal answer))
        -> request
        -> IO (Either Refusal answer)
    recording name entries ask request = do
        elapsed <- startTimer
        let ended outcome count = do
                millis <- elapsed
                record $
                    Operation
                        name
                        (Text.pack (show request))
                        outcome
                        count
                        millis
        try (ask request) >>= \case
            Left (thrown :: SomeException) -> do
                let ErrorClass thrownClass = errorClassOf thrown
                ended (OperationFailed thrownClass) Nothing
                throwIO thrown
            Right answer -> do
                case answer of
                    Left refusal ->
                        ended (OperationRefused (refusalName refusal)) Nothing
                    Right found -> ended OperationAnswered (entries found)
                pure answer

-- a refusal by its name in the Lockness data format
refusalName :: Refusal -> Text
refusalName = \case
    RefuseUnavailablePoint{} -> "unavailable-point"
    RefuseWrongNetwork{} -> "wrong-network"
    RefuseNotCovered{} -> "not-covered"
    RefuseUnavailable{} -> "unavailable"
