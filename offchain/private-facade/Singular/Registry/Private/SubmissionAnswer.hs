{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Registry.Private.SubmissionAnswer
Description : How the private facade answers a node's verdict on a submission
License     : Apache-2.0

The private facade stands in for Koios at @submittx@, so it answers as
Koios does. A rejection is the submit API's own failure relayed with
HTTP 400: a @TxSubmitFail@ carrying a @TxCmdTxSubmitValidationError@,
whose contents are the node's reason text, unchanged. A client names an
answer by that tag alone, and every consumer that searches the reason
for a ledger failure still finds it.
-}
module Singular.Registry.Private.SubmissionAnswer
    ( submissionAnswer
    ) where

import Cardano.Node.Client.Submitter qualified as Node
import Data.Aeson (Value, object, toJSON, (.=))
import Data.Text (Text)
import Data.Text.Encoding (decodeUtf8Lenient)
import Network.HTTP.Types (Status, status200, status400)

import Singular.Provider.Koios.Wire qualified as Wire

{- | The status and JSON body for the node's verdict: an accepted
transaction's id, or a rejection as the submit API's validation failure.
-}
submissionAnswer :: Node.SubmitResult -> (Status, Value)
submissionAnswer = \case
    Node.Submitted identity -> (status200, toJSON (Wire.txIdHex identity))
    Node.Rejected reason ->
        ( status400
        , failure "TxCmdTxSubmitValidationError" (decodeUtf8Lenient reason)
        )
  where
    failure :: Text -> Text -> Value
    failure tag contents =
        object
            [ "tag" .= ("TxSubmitFail" :: Text)
            , "contents" .= object ["tag" .= tag, "contents" .= contents]
            ]
