{- | Exact redacted source observations alongside the consumer's fact
receipts. Raw byte fields retain producer input; they assert no snapshot,
verification, ledger admission or inclusion.

An answer's bytes are published only when the read that made the exchange
ended answered. A read the client refused, or that never ended, leaves its
exchanges by status and size: what a refusing service or a refused parser
wrote is not evidence of a read.
-}
module Singular.Provider.Koios.Evidence (publicEvidence) where

import Data.Aeson (Value, object, (.=))
import Data.Aeson.Types (Pair)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8)
import Singular.Provider.Koios.Client qualified as Client
import Singular.Provider.Koios.Provider
    ( ProviderEvent (..)
    , ReadEnd (..)
    , TimeSource (..)
    )
import Singular.Provider.Koios.Wire qualified as Wire
import Singular.Registry.Evidence (SessionId (..))
import Singular.Registry.LedgerProvider (Network (..), ReadFailure)
import Singular.Registry.NetworkTime (NetworkTimeManifest (..))
import Singular.Registry.Trace (ErrorClass (..), failureTag)

hex :: ByteString -> Text
hex = decodeUtf8 . B16.encode

{- | The public evidence of a session's events, oldest first. A read's start and
end bracket the exchanges it made, and a submission's start and end bracket
the exchange it made; an exchange outside a read or a submission that began
and ended is not settled, and its answer is not published.
-}
publicEvidence :: [ProviderEvent] -> [Value]
publicEvidence = snd . foldr step ((Map.empty, Map.empty), [])
  where
    -- newest first, so each exchange meets the end of its read before it is seen
    -- and the start of its read after
    step event ((reads', submission), published) = case event of
        ReadSettled identity end ->
            ((Map.insert identity end reads', submission), published)
        ReadStarted identity ->
            ((Map.delete identity reads', submission), published)
        SubmissionSettled identity end ->
            ((reads', Map.insert identity end submission), published)
        SubmissionStarted identity ->
            ((reads', Map.delete identity submission), published)
        RawExchange identity@(SessionId label) request exchange ->
            ( (reads', submission)
            , exchangeValue
                "raw-exchange"
                ["session" .= label]
                (Map.lookup identity reads' == Just ReadAnswered)
                request
                exchange
                : published
            )
        SubmissionExchange identity request exchange ->
            ( (reads', submission)
            , exchangeValue
                "submission-exchange"
                []
                (Map.lookup identity submission == Just ReadAnswered)
                request
                exchange
                : published
            )
        SessionOpened identity network ->
            ((reads', submission), sessionOpened identity network : published)
        SessionClosed identity ->
            ((reads', submission), sessionClosed identity : published)
        RawTimeFailure identity failure ->
            ((reads', submission), timeSourceRefusal identity failure : published)
        RawTime identity source ->
            ((reads', submission), rawTime identity source : published)

sessionOpened :: SessionId -> Network -> Value
sessionOpened (SessionId identity) (Network magic) =
    object
        [ "kind" .= ("acquire" :: Text)
        , "session" .= identity
        , "networkMagic" .= magic
        , "binding" .= ("Unbound" :: Text)
        ]

sessionClosed :: SessionId -> Value
sessionClosed (SessionId identity) =
    object ["kind" .= ("release" :: Text), "session" .= identity]

{- | A time source that could not be read is named by the class of its failure:
its text is a path or the content of a local file.
-}
timeSourceRefusal :: SessionId -> ReadFailure -> Value
timeSourceRefusal (SessionId identity) failure =
    object
        [ "kind" .= ("time-source-refusal" :: Text)
        , "session" .= identity
        , "refusal" .= (let ErrorClass name = failureTag failure in name)
        ]

rawTime :: SessionId -> TimeSource -> Value
rawTime (SessionId identity) (TimeSource manifest genesis eras) =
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

{- | One exchange as the evidence states it: the request, the attempts and the work,
and the answer only when the read or the submission that made it was answered.
-}
exchangeValue
    :: Text
    -> [Pair]
    -> Bool
    -> Client.RawRequest
    -> Client.Exchange
    -> Value
exchangeValue kind scope answered request exchange =
    object $
        ["kind" .= kind]
            <> scope
            <> exchangePairs
  where
    exchangePairs =
        [ "call" .= Wire.callName (Client.rawCall request)
        , "method" .= show (Client.rawMethod request)
        , "path" .= Client.rawPath request
        , "query" .= Client.rawQuery request
        , "headers" .= Client.rawHeaders request
        , "body" .= bodyJson (Client.rawBody request)
        , "attempts" .= Client.exchangeAttempts exchange
        , "work" .= Client.exchangeWork exchange
        , "result" .= case Client.exchangeResult exchange of
            Left refusal -> object ["noAnswer" .= Client.publicNoAnswer refusal]
            Right answer
                | answered ->
                    object
                        [ "status" .= Client.answerStatus answer
                        , "headers" .= Client.answerHeaders answer
                        , "bodyHex" .= hex (Client.answerBody answer)
                        ]
                | otherwise ->
                    -- a refused answer's bytes are the service's text, not evidence of a read
                    object
                        [ "status" .= Client.answerStatus answer
                        , "bodyOmitted" .= True
                        , "bodyBytes" .= BS.length (Client.answerBody answer)
                        ]
        ]
    bodyJson Wire.NoBody = object ["kind" .= ("none" :: Text)]
    bodyJson (Wire.JsonBody document) =
        object
            ["kind" .= ("json" :: Text), "value" .= document]
    bodyJson (Wire.CborBody bytes) =
        object
            ["kind" .= ("cbor" :: Text), "bytesHex" .= hex bytes]
