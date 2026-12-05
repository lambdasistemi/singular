{- |
Module      : Singular.Registry.Private.SubmissionAnswerSpec
Description : The private Koios facade answers a submission as Koios does
License     : Apache-2.0

The private facade is the Koios every development-network job talks to.
Its answer to a node's verdict goes through the real client, and the
expected body is the submit API's own shape, built by the test fixtures
and never by the facade.
-}
module Singular.Registry.Private.SubmissionAnswerSpec (spec) where

import Cardano.Node.Client.Submitter qualified as Node
import Control.Monad (forM_)
import Data.Aeson (Value (String), decodeStrict', encode)
import Data.ByteString.Lazy qualified as BSL
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Network.HTTP.Types (statusCode)
import Test.Hspec
import Test.QuickCheck

import Singular.Provider.Koios.Client
    ( Answer (..)
    , SubmitOutcome (..)
    , singleExchange
    , submitTx
    )
import Singular.Provider.Koios.Scripted
    ( koiosWith
    , scriptedTransport
    , signedTransaction
    , txIdOfByte
    , validationFailureBody
    )
import Singular.Registry.Private.SubmissionAnswer (submissionAnswer)

spec :: Spec
spec = describe "the private Koios facade's answer to a submission" $ do
    it
        "answers a node's rejection as the submit API's validation failure, \
        \the node's reason unchanged inside it, which the client takes for the \
        \ledger's refusal"
        $ forAll genReason
        $ \reason -> ioProperty $ do
            let (status, value) = submissionAnswer (Node.Rejected (TE.encodeUtf8 reason))
                body = BSL.toStrict (encode value)
            (transport, _) <-
                scriptedTransport $ \_ _ ->
                    pure (singleExchange (Right (Answer (statusCode status) [] body)))
            result <- submitTx (koiosWith 10 10 transport) signedTransaction
            pure $
                conjoin
                    [ statusCode status === 400
                    , (decodeStrict' body :: Maybe Value)
                        === decodeStrict' (validationFailureBody (String reason))
                    , result === Right (SubmitRefused (TE.decodeUtf8 body))
                    ]
    it "keeps the ledger failure names a consumer searches the reason for" $
        forM_ ["BadInputsUTxO", "FeeTooSmallUTxO", "ValueNotConservedUTxO"] $ \name -> do
            let (_, value) = submissionAnswer (Node.Rejected (TE.encodeUtf8 name))
            TE.decodeUtf8 (BSL.toStrict (encode value))
                `shouldSatisfy` T.isInfixOf name
    it "answers an accepted transaction with its identity, as Koios does" $ do
        let identity = txIdOfByte 0xaa
            (status, value) = submissionAnswer (Node.Submitted identity)
        (transport, _) <-
            scriptedTransport $ \_ _ ->
                pure
                    ( singleExchange
                        ( Right
                            ( Answer
                                (statusCode status)
                                []
                                (BSL.toStrict (encode value))
                            )
                        )
                    )
        submitTx (koiosWith 10 10 transport) signedTransaction
            `shouldReturn` Right (SubmitAccepted identity)

-- | Node reasons: free text with quotes, escapes and line breaks, and the names consumers search for.
genReason :: Gen Text
genReason =
    oneof
        [ T.pack
            <$> listOf
                (elements (['a' .. 'z'] <> ['A' .. 'Z'] <> " \"\\\n:()[]{},.-"))
        , elements
            [ ""
            , "BadInputsUTxO"
            , "FeeTooSmallUTxO"
            , "ConwayUtxowFailure (UtxoFailure (BadInputsUTxO (fromList [])))"
            , "TxCmdTxSubmitConnectionError"
            ]
        ]
