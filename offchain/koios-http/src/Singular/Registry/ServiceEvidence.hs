{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Registry.ServiceEvidence
Description : What a command records of the chain service it read
License     : Apache-2.0

A session of the service leaves its opening and closing, the pinned network
time it read and one record per operation asked of haskell-lockness's
provider. The bytes on the wire, the attempts and the answer bodies are not
observable through that interface and are not recorded.
-}
module Singular.Registry.ServiceEvidence
    ( ServiceEvent (..)
    , serviceSource
    , serviceEvidence
    , serviceBackendEvent
    ) where

import Data.Aeson (Value, object, (.=))
import Data.ByteString (ByteString)
import Data.ByteString.Base16 qualified as B16
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8)
import Singular.Provider.Lockness.Operations
    ( Operation (..)
    , OperationOutcome (..)
    )
import Singular.Registry.Evidence (SessionId (..))
import Singular.Registry.LedgerProvider (Network (..), ReadFailure)
import Singular.Registry.NetworkTime (NetworkTimeManifest (..))
import Singular.Registry.TimeSource (TimeSource (..))
import Singular.Registry.Trace
    ( BackendEvent (..)
    , ErrorClass (..)
    , Query (..)
    , QueryEnd (..)
    , QueryWork (..)
    , ViewOpening (..)
    , ViewRelease (..)
    , failureTag
    )

-- | What happened in one session of the service.
data ServiceEvent
    = ServiceOpened SessionId Network
    | ServiceClosed SessionId
    | -- | the pinned source of this session, and the milliseconds reading it took
      ServiceTimeRead SessionId Double TimeSource
    | -- | the pinned source of this session could not be read or is refused
      ServiceTimeRefused SessionId Double ReadFailure
    | ServiceAsked SessionId Operation

-- | The name a read of the service reports as its source.
serviceSource :: Text
serviceSource = "haskell-lockness"

-- | The record of an event, as a receipt carries it.
serviceEvidence :: ServiceEvent -> Value
serviceEvidence = \case
    ServiceOpened (SessionId identity) (Network magic) ->
        object
            [ "kind" .= ("acquire" :: Text)
            , "session" .= identity
            , "networkMagic" .= magic
            , "binding" .= ("Unbound" :: Text)
            ]
    ServiceClosed (SessionId identity) ->
        object
            ["kind" .= ("release" :: Text), "session" .= identity]
    ServiceTimeRead
        (SessionId identity)
        _
        (TimeSource manifest genesis eras) ->
            object
                [ "kind" .= ("raw-time" :: Text)
                , "session" .= identity
                , "networkMagic" .= timeNetworkMagic manifest
                , "systemStartMs" .= timeSystemStartMs manifest
                , "genesisSha256" .= hex (timeGenesisSha256 manifest)
                , "eraHistorySha256" .= hex (timeEraHistorySha256 manifest)
                , "horizonSlot" .= timeHorizonSlot manifest
                , "protocolMajor" .= timeProtocolMajor manifest
                , "sourceIdentity" .= timeSourceIdentity manifest
                , "genesisHex" .= hex genesis
                , "eraHistoryCbor" .= hex eras
                ]
    -- named by its class: the text is a path or the content of a local file
    ServiceTimeRefused (SessionId identity) _ failure ->
        object
            [ "kind" .= ("time-source-refusal" :: Text)
            , "session" .= identity
            , "refusal" .= (let ErrorClass name = failureTag failure in name)
            ]
    ServiceAsked (SessionId identity) operation ->
        object $
            [ "kind" .= ("operation" :: Text)
            , "session" .= identity
            , "call" .= operationName operation
            , "request" .= operationRequest operation
            , "entries" .= operationEntries operation
            , "milliseconds" .= operationMillis operation
            , "work" .= work operation
            ]
                <> case operationOutcome operation of
                    OperationAnswered ->
                        ["outcome" .= ("answered" :: Text)]
                    OperationRefused reason ->
                        [ "outcome" .= ("refused" :: Text)
                        , "reason" .= reason
                        ]
                    OperationFailed thrown ->
                        [ "outcome" .= ("failed" :: Text)
                        , "reason" .= thrown
                        ]

-- | What the event says to the trace of the service's mechanics.
serviceBackendEvent :: ServiceEvent -> Maybe BackendEvent
serviceBackendEvent = \case
    ServiceOpened (SessionId identity) _ ->
        Just (BackendViewOpened (SessionViewOpened identity "Unbound"))
    ServiceClosed (SessionId identity) ->
        Just (BackendViewReleased (SessionViewClosed identity))
    ServiceTimeRead (SessionId identity) milliseconds _ ->
        Just (timeRead identity milliseconds (Answered Nothing))
    ServiceTimeRefused (SessionId identity) milliseconds failure ->
        Just . timeRead identity milliseconds . QueryFailed $
            failureTag failure
    ServiceAsked (SessionId identity) operation ->
        Just . Exchanged $
            Query
                { queryName = operationName operation
                , querySource = serviceSource
                , querySession = Just identity
                , queryElapsed = operationMillis operation
                , queryEnd = case operationOutcome operation of
                    OperationAnswered ->
                        Answered (operationEntries operation)
                    OperationRefused reason ->
                        QueryFailed (ErrorClass reason)
                    OperationFailed thrown ->
                        QueryFailed (ErrorClass thrown)
                , queryWork = Just (work operation)
                , queryRefusal = case operationOutcome operation of
                    OperationRefused reason -> Just reason
                    _ -> Nothing
                }

-- the pinned time source is a file, not an operation of the service: its
-- reading is traced as one call that answers no entries
timeRead :: Text -> Double -> QueryEnd -> BackendEvent
timeRead identity milliseconds ended =
    Exchanged
        Query
            { queryName = "network-time"
            , querySource = serviceSource
            , querySession = Just identity
            , queryElapsed = milliseconds
            , queryEnd = ended
            , queryWork = Just (QueryWork 1 0)
            , queryRefusal = Nothing
            }

-- one call, and the entries its answer holds
work :: Operation -> QueryWork
work operation =
    QueryWork
        1
        (toInteger (fromMaybe 0 (operationEntries operation)))

hex :: ByteString -> Text
hex = decodeUtf8 . B16.encode
