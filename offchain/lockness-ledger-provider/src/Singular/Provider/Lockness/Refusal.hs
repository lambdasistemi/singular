{- |
Module      : Singular.Provider.Lockness.Refusal
Description : haskell-lockness refusals as Singular's named failures
License     : Apache-2.0

A refusal is never an empty answer. A point the provider no longer holds
inside a session is the released session; every other refusal keeps its
reason in words.
-}
module Singular.Provider.Lockness.Refusal
    ( readFailure
    , acquisitionRefusal
    , probeRefusal
    , profileFailure
    ) where

import Data.ByteString.Base16 qualified as B16
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8Lenient)
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Reader
    ( ProfileRefusal (..)
    , ReadRefusal (..)
    )
import Singular.Registry.Evidence (SessionId)
import Singular.Registry.LedgerProvider
    ( AcquireFailure (..)
    , ChainPoint
    , Network (..)
    , ReadFailure (..)
    , WithheldText (..)
    )

-- | A refused read of the session of this identity.
readFailure :: SessionId -> ReadRefusal -> ReadFailure
readFailure session = \case
    Refused (O.RefuseUnavailablePoint _) -> ReleasedSession session
    Refused refusal -> failureOf refusal
    refusal -> BackendReadFailure (reasonOf refusal)

-- | A provider that refused to be acquired, at the named point if any.
acquisitionRefusal
    :: Maybe ChainPoint -> ProfileRefusal -> AcquireFailure
acquisitionRefusal point = \case
    RefusedProfile refusal -> refusedAcquiring point refusal
    ProfileForOtherNetwork asked named ->
        WrongNetwork (singular named) (singular asked)
    refusal -> profileFailure (Text.pack (show refusal))

-- | A read refused while the session at the named point was acquired.
probeRefusal :: ChainPoint -> ReadRefusal -> AcquireFailure
probeRefusal point = \case
    Refused refusal -> refusedAcquiring (Just point) refusal
    AnswerForOtherNetwork asked named ->
        WrongNetwork (singular named) (singular asked)
    refusal -> profileFailure (reasonOf refusal)

-- | An acquisition that failed for the reason in words.
profileFailure :: Text -> AcquireFailure
profileFailure = AcquisitionReadFailure . BackendReadFailure

-- what a refusal means while a session is acquired, whichever read raised it
refusedAcquiring
    :: Maybe ChainPoint -> O.Refusal -> AcquireFailure
refusedAcquiring point = \case
    O.RefuseUnavailablePoint _
        | Just named <- point -> PointNotSupported named
    O.RefuseWrongNetwork (O.WrongNetworkRefusal asked served) ->
        WrongNetwork (singular served) (singular asked)
    refusal -> AcquisitionReadFailure (failureOf refusal)

-- a refused read as a failure; an unavailable provider's words may hold
-- what the service sent, so they are withheld from whatever is written
failureOf :: O.Refusal -> ReadFailure
failureOf = \case
    O.RefuseUnavailable (O.UnavailableRefusal reason) ->
        ProviderUnavailable (WithheldText reason)
    refusal -> BackendReadFailure (words' refusal)

singular :: O.Network -> Network
singular (O.Network magic) = Network (fromIntegral magic)

reasonOf :: ReadRefusal -> Text
reasonOf = \case
    Refused refusal -> words' refusal
    AnswerForOtherNetwork asked named ->
        "the answer is for network "
            <> network named
            <> ", not "
            <> network asked
    AnswerBoundElsewhere asked named ->
        "the answer is stated at "
            <> readAt named
            <> ", not at "
            <> readAt asked
    refusal -> Text.pack (show refusal)

words' :: O.Refusal -> Text
words' = \case
    O.RefuseUnavailablePoint (O.UnavailablePointRefusal _ point) ->
        "the provider does not hold the point "
            <> readAt (O.AtPoint point)
    O.RefuseWrongNetwork (O.WrongNetworkRefusal asked served) ->
        "the provider serves network "
            <> network served
            <> ", not "
            <> network asked
    O.RefuseNotCovered (O.NotCoveredRefusal operation) ->
        "the provider does not cover " <> Text.pack (show operation)
    O.RefuseUnavailable (O.UnavailableRefusal reason) -> reason

network :: O.Network -> Text
network (O.Network magic) = Text.pack (show magic)

readAt :: O.ReadAt -> Text
readAt = \case
    O.AtTip -> "the tip"
    O.AtPoint (O.ChainPoint slot (O.BlockHash hash)) ->
        "slot "
            <> Text.pack (show slot)
            <> " of block "
            <> decodeUtf8Lenient (B16.encode hash)
