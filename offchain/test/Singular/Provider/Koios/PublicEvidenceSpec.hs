{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Provider.Koios.PublicEvidenceSpec
Description : As a reader of a receipt, I see what a refusal was and none of the text the service sent
License     : Apache-2.0

A refusal of a Koios call is published, in a trace, a receipt or a command's
reason, as the failure, the call, the attempts and a status or a short decoding
position, and nothing the service, the parser, the connection or the file
system wrote. The raw exchange a receipt keeps holds the bytes of an answer a
read took, and for an answer the client refused, or that no read end settles,
only its status and the size of its body. A time source that could not be read
is named by the class of its failure.
-}
module Singular.Provider.Koios.PublicEvidenceSpec (spec) where

import Data.Aeson (Value (..), encode)
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Lazy qualified as LBS
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Singular.Provider.Koios.Client qualified as Client
import Singular.Provider.Koios.Evidence (publicEvidence)
import Singular.Provider.Koios.Provider
    ( ProviderEvent (..)
    , ReadEnd (..)
    , SubmissionId (..)
    )
import Singular.Provider.Koios.Wire qualified as Wire
import Singular.Registry.Evidence (SessionId (..))
import Singular.Registry.LedgerProvider (ReadFailure (..))
import Singular.Registry.NetworkTime (NetworkTimeFailure (..))
import Test.Hspec

spec :: Spec
spec = describe "the refusal and the raw exchange a receipt publishes" $ do
    it
        "names a client failure by its safe fields, whatever text its reason carries"
        $ forM' reasons
        $ \(reason, safe) -> do
            let failure = Client.ClientFailure Wire.CallCliProtocolParams 3 reason
                shown = Client.publicFailure failure
            shown
                `shouldSatisfy` T.isInfixOf
                    "ClientFailure call=CallCliProtocolParams attempts=3 reason="
            shown `shouldSatisfy` T.isInfixOf safe
            shown `shouldNotSatisfy` T.isInfixOf text
            -- a failure with no call to make is stated by its reason alone
            Client.publicReason reason `shouldSatisfy` T.isInfixOf safe
            Client.publicReason reason `shouldNotSatisfy` T.isInfixOf text
    it
        "keeps a decoding position that is a short JSON path, and omits any other, never shortening it"
        $ do
            let position p =
                    Client.publicFailure
                        ( Client.ClientFailure
                            Wire.CallTip
                            1
                            (Client.Undecodable (Wire.DecodeFailure p text))
                        )
            position "$[0].tx_hash"
                `shouldSatisfy` T.isInfixOf "Undecodable at $[0].tx_hash"
            position "$[\"SYNTHETIC-KEY\"]"
                `shouldSatisfy` T.isSuffixOf "reason=Undecodable"
            position (T.replicate 81 "a")
                `shouldSatisfy` T.isSuffixOf "reason=Undecodable"
    it "keeps the bytes of an answer a read took" $ do
        let body = "{\"tip\":1}"
            published =
                rawExchange
                    ReadAnswered
                    (Right (Client.Answer 200 [("x-served", "yes")] body))
        result published
            `shouldSatisfy` (KeyMap.lookup "bodyHex" >>> (== Just (String (hex body))))
    it
        "names an answer the read refused by its status and the size of its body, and keeps neither its bytes nor its headers, whatever its status"
        $ forM' [200, 206, 403, 429, 500, 503]
        $ \status -> do
            let body = marker <> " and more"
                published =
                    rawExchange
                        ReadRefused
                        ( Right
                            ( Client.Answer
                                status
                                [("set-cookie", TE.decodeUtf8 marker)]
                                body
                            )
                        )
            KeyMap.lookup "status" (result published)
                `shouldBe` Just (Number (fromIntegral status))
            KeyMap.lookup "bodyOmitted" (result published)
                `shouldBe` Just (Bool True)
            KeyMap.lookup "bodyBytes" (result published)
                `shouldBe` Just (Number (fromIntegral (BS.length body)))
            forM' [marker, B16.encode marker] $ \needle ->
                LBS.toStrict (encode published) `shouldNotSatisfy` BS.isInfixOf needle
    it
        "names a transport that had no answer by its constructor, and keeps the text it carries out"
        $ forM'
            [ (Client.NoConnection text, "NoConnection")
            , (Client.NoAnswerInTime, "NoAnswerInTime")
            , (Client.BodyCutOff text, "BodyCutOff")
            , (Client.NoRecording text, "NoRecording")
            ]
        $ \(noAnswer, name) -> do
            let published = rawExchange ReadAnswered (Left noAnswer)
            KeyMap.lookup "noAnswer" (result published)
                `shouldBe` Just (String name)
            LBS.toStrict (encode published) `shouldNotSatisfy` BS.isInfixOf marker
    it
        "keeps the answers of a read that began and ended answered and no other: not a refused read, not one that never ended, not one of another session"
        $ do
            let exchange identity body =
                    RawExchange
                        (SessionId identity)
                        (Client.rawRequest Wire.tipRequest)
                        (Client.singleExchange (Right (Client.Answer 200 [] body)))
                a = SessionId "a"
                published =
                    publicEvidence
                        [ ReadStarted a
                        , exchange "a" "first"
                        , exchange "b" "other session"
                        , ReadSettled a ReadAnswered
                        , ReadStarted a
                        , exchange "a" "refused"
                        , ReadSettled a ReadRefused
                        , ReadStarted a
                        , exchange "a" "aborted"
                        , ReadStarted a
                        , exchange "a" "later"
                        , ReadSettled a ReadAnswered
                        , exchange "a" "outside any read"
                        ]
                kept = [bytes | Object o <- published, Just (String bytes) <- [bodyOf o]]
                bodyOf o =
                    KeyMap.lookup "result" o >>= \case
                        Object r -> KeyMap.lookup "bodyHex" r
                        _ -> Nothing
            length published `shouldBe` 6
            kept `shouldBe` [hex "first", hex "later"]
    it
        "publishes a submission's answer only when its submission began and ended answered, and no read's end settles it"
        $ do
            let first = SubmissionId 1
                second = SubmissionId 2
                exchangeOf identity body =
                    SubmissionExchange
                        identity
                        (Client.rawRequest Wire.tipRequest)
                        (Client.singleExchange (Right (Client.Answer 202 [] body)))
                exchange = exchangeOf first
                kept events =
                    [ bytes
                    | Object o <- publicEvidence events
                    , Just (String bytes) <- [submittedBytes o]
                    ]
                submittedBytes o =
                    KeyMap.lookup "result" o >>= \case
                        Object r -> KeyMap.lookup "bodyHex" r
                        _ -> Nothing
                overlap = [SubmissionStarted first, SubmissionStarted second]
            kept
                [ SubmissionStarted first
                , exchange "accepted"
                , SubmissionSettled first ReadAnswered
                ]
                `shouldBe` [hex "accepted"]
            kept
                [ SubmissionStarted first
                , exchange "refused"
                , SubmissionSettled first ReadRefused
                ]
                `shouldBe` []
            kept [exchange "outside any submission"] `shouldBe` []
            kept
                [ SubmissionStarted first
                , exchange "aborted"
                , SubmissionStarted second
                , exchangeOf second "later"
                , SubmissionSettled second ReadAnswered
                ]
                `shouldBe` [hex "later"]
            kept
                [ SubmissionStarted first
                , exchange "a read's end"
                , ReadSettled (SessionId "a") ReadAnswered
                ]
                `shouldBe` []
            -- submissions that overlap: each end settles its own exchange, whichever ends last
            kept
                ( overlap
                    <> [ exchange "refused first"
                       , exchangeOf second "accepted second"
                       , SubmissionSettled second ReadAnswered
                       , SubmissionSettled first ReadRefused
                       ]
                )
                `shouldBe` [hex "accepted second"]
            kept
                ( overlap
                    <> [ exchangeOf second "refused second"
                       , exchange "accepted first"
                       , SubmissionSettled first ReadAnswered
                       , SubmissionSettled second ReadRefused
                       ]
                )
                `shouldBe` [hex "accepted first"]
    it
        "names a time source that could not be read by the class of its failure, whatever text its failure carries"
        $ forM'
            [ (BackendReadFailure text, "BackendReadFailure")
            , (NetworkTimeRefusal (TimeSourceMismatch text), "NetworkTimeRefusal")
            , (NetworkTimeRefusal (InvalidTimeGenesis text), "NetworkTimeRefusal")
            , (NetworkTimeRefusal (InvalidEraHistory text), "NetworkTimeRefusal")
            ]
        $ \(failure, class') -> do
            let published =
                    single (publicEvidence [RawTimeFailure (SessionId "session") failure])
            case published of
                Object o -> do
                    KeyMap.lookup "kind" o `shouldBe` Just (String "time-source-refusal")
                    KeyMap.lookup "refusal" o `shouldBe` Just (String class')
                _ -> expectationFailure "no object"
            LBS.toStrict (encode published) `shouldNotSatisfy` BS.isInfixOf marker
  where
    text = TE.decodeUtf8 marker
    forM' xs f = mapM_ f xs
    (>>>) f g = g . f
    result published = case published of
        Object o | Just (Object r) <- KeyMap.lookup "result" o -> r
        _ -> KeyMap.empty
    single = \case
        [one] -> one
        _ -> Null
    rawExchange end outcome =
        single
            ( publicEvidence
                [ RawExchange
                    (SessionId "session")
                    (Client.rawRequest Wire.tipRequest)
                    (Client.singleExchange outcome)
                , ReadSettled (SessionId "session") end
                ]
            )

-- | Harmless synthetic text a service, a parser or a connection might write.
marker :: ByteString
marker = "SYNTHETIC-TEXT-MARKER-5d0e71"

hex :: ByteString -> Text
hex = TE.decodeUtf8 . B16.encode

{- | Every reason of a client failure, with text in each field that has one, and
the safe field its public rendering must keep.
-}
reasons :: [(Client.FailureReason, Text)]
reasons =
    [ (Client.Unreachable text, "Unreachable")
    , (Client.TimedOut, "TimedOut")
    , (Client.RateLimited (Just 7), "RateLimited 7")
    , (Client.RateLimited Nothing, "RateLimited")
    , (Client.ServerFailing 502 text, "ServerFailing 502")
    , (Client.RefusedByServer 418 text, "RefusedByServer 418")
    ,
        ( Client.IncompletePage (Client.PageCutOff 4 text)
        , "IncompletePage PageCutOff"
        )
    ,
        ( Client.IncompletePage (Client.TotalMissing 2 (Just text))
        , "IncompletePage TotalMissing"
        )
    ,
        ( Client.IncompletePage (Client.RangeMismatch 2 text)
        , "IncompletePage RangeMismatch"
        )
    ,
        ( Client.UnknownFact (Client.UnknownRegistration text (Just text))
        , "UnknownFact UnknownRegistration"
        )
    , (Client.Undecodable (Wire.DecodeFailure "$" text), "Undecodable at $")
    ,
        ( Client.TokenFileUnreadable "/home/someone/token" text
        , "TokenFileUnreadable"
        )
    ,
        ( Client.TokenFileInvalid "/home/someone/token" text
        , "TokenFileInvalid"
        )
    , (Client.NotRecorded text, "NotRecorded")
    ]
  where
    text = TE.decodeUtf8 marker
