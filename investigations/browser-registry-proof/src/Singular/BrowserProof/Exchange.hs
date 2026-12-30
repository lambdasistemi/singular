{- |
Module      : Singular.BrowserProof.Exchange
Description : A transport that answers from recorded HTTP exchanges
License     : Apache-2.0

The chain provider asks its questions through a transport. This one answers
from the exchanges the caller recorded; a request that is not among them goes
to the caller, who may send it. The program itself never touches the network,
and a run over a complete recording asks nothing.
-}
module Singular.BrowserProof.Exchange
    ( Exchange (..)
    , Answers (..)
    , recordedAnswers
    , answeringTransport
    , fromHex
    , toHex
    ) where

import Data.Aeson
    ( FromJSON (..)
    , Value (..)
    , object
    , withObject
    , (.:)
    , (.=)
    )
import Data.Aeson.Types (Parser, parseEither)
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import Data.ByteString.Base16 qualified as B16
import Data.IORef (IORef, readIORef, writeIORef)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding (decodeUtf8, encodeUtf8)
import Lockness.Koios.Transport
    ( HttpMethod (..)
    , HttpRequest (..)
    , HttpResponse (..)
    , RequestBody (..)
    , Transport (..)
    )

-- | One request, in the form this module writes it, and its raw answer.
data Exchange = Exchange
    { exchangeRequest :: Value
    , exchangeResponse :: HttpResponse
    }

instance FromJSON Exchange where
    parseJSON = withObject "exchange" $ \o ->
        Exchange <$> o .: "request" <*> (o .: "response" >>= response)

-- | A raw HTTP answer.
response :: Value -> Parser HttpResponse
response = withObject "response" $ \o ->
    HttpResponse
        <$> o .: "status"
        <*> o .: "headers"
        <*> (o .: "bodyHex" >>= fromHex)

-- | Bytes from their hexadecimal text.
fromHex :: Text -> Parser ByteString
fromHex = either fail pure . B16.decode . encodeUtf8

-- | The hexadecimal text of bytes.
toHex :: ByteString -> Text
toHex = decodeUtf8 . B16.encode

-- | The recorded answers a run has not used, and what it found missing.
data Answers = Answers
    { answersUnused :: [Exchange]
    , answersMissing :: Maybe Value
    -- ^ the first request that neither the recording nor the caller answered
    }

-- | The start of a run.
recordedAnswers :: [Exchange] -> Answers
recordedAnswers exchanges = Answers exchanges Nothing

{- | The transport over the recorded answers and then the caller. The cell
belongs to one run. Every recorded answer is used once, in the order recorded:
a reader that asks for the tip again, waiting for the chain to move, needs a
newer answer.
-}
answeringTransport
    :: (Value -> IO (Maybe Value))
    -- ^ ask the caller; nothing when the caller answers no requests
    -> IORef Answers
    -> Transport
answeringTransport askCaller cell = Transport $ \request -> do
    let asked = requestValue request
    Answers unused missing <- readIORef cell
    case break ((== asked) . exchangeRequest) unused of
        (before, recorded : after) -> do
            writeIORef cell (Answers (before <> after) missing)
            pure (Right (exchangeResponse recorded))
        (_, []) ->
            askCaller asked >>= \case
                Just reply ->
                    pure (first T.pack (parseEither response reply))
                Nothing -> do
                    writeIORef
                        cell
                        (Answers unused (Just (fromMaybe asked missing)))
                    pure (Left "this request has no answer")

requestValue :: HttpRequest -> Value
requestValue HttpRequest{..} =
    object
        [ "method" .= case httpMethod of
            Get -> "GET" :: Text
            Post -> "POST"
        , "path" .= httpPath
        , "query" .= httpQuery
        , "body" .= case httpBody of
            NoBody -> Null
            JsonBody value -> object ["json" .= value]
            CborBody bytes -> object ["cborHex" .= toHex bytes]
        ]
