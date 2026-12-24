{- |
Module      : Singular.Provider.Lockness.SubmitSpec
Description : Submission through haskell-lockness's submitter
License     : Apache-2.0

The provider's submission is haskell-lockness's: the signed bytes go to it
once, and its three answers become accepted, refused and uncertain. The
refusal of the preprod node is a recorded answer served to haskell-lockness's
own Koios submitter.
-}
module Singular.Provider.Lockness.SubmitSpec (spec) where

import Cardano.Crypto.DSIGN (Ed25519DSIGN, SignKeyDSIGN, genKeyDSIGN)
import Cardano.Crypto.Seed (mkSeedFromBytes)
import Cardano.Ledger.Api.Tx (txIdTx)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.TxIn (TxIn (..))
import Control.Monad (forM_)
import Data.Aeson (object, (.=))
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8, encodeUtf8)
import Lockness.Koios (Config (..), defaultConfig)
import Lockness.Koios.Submitter (koiosSubmitter)
import Lockness.Seam.Objects qualified as O
import Lockness.Submit qualified as L
import Singular.Provider.Lockness (submitVerbatim)
import Singular.Provider.Lockness.Fixtures
import Singular.Provider.Lockness.Recorded
import Singular.Provider.Lockness.Verdict (boundedAnswers)
import Singular.Registry.LedgerProvider
    ( LedgerProvider (..)
    , SubmitResult (..)
    )
import Singular.Registry.Signing
    ( SignedTx
    , signTxWithKey
    , signedTx
    )
import Test.Hspec
    ( Spec
    , describe
    , it
    , runIO
    , shouldBe
    , shouldReturn
    , shouldSatisfy
    )

spec :: Spec
spec = describe "submission" $ do
    recordings <- runIO loadRecordings
    let signed =
            signTxWithKey
                testKey
                ( recordedTransaction
                    recordings
                    "c8c5be03023b828cffd1dc623b345c3ef061f73b0d7ddb1b8b4d924d2a1c57a3"
                )
        sent = bytesOf signed
        ownId = case lockInput (TxIn (txIdTx (signedTx signed)) (TxIx 0)) of
            O.TxInput identity _ -> identity
        -- a submitter that answers the given result, keeping what it got
        submitting answer use = do
            seen <- newIORef []
            let submitter = L.Submitter $ \bytes -> do
                    modifyIORef' seen (L.signedTransactionBytes bytes :)
                    pure answer
            result <-
                withRecordedProvider recordings $ \p ->
                    use (adapter p submitter)
            (,) result . reverse <$> readIORef seen
        submit provider = submitTx provider network signed

    it "accepts what was accepted under the transaction's own id" $
        submitting (L.Submitted ownId) submit
            `shouldReturn` ( SubmitAccepted (txIdTx (signedTx signed))
                           , [sent]
                           )
    it "is uncertain when another transaction is named, sent once" $ do
        (result, sends) <-
            submitting
                (L.Submitted (O.TxId (BS.replicate 32 7)))
                submit
        result `shouldSatisfy` isUncertain
        sends `shouldBe` [sent]
    it "is uncertain when the send fails, sent once" $ do
        seen <- newIORef []
        let submitter = L.Submitter $ \bytes -> do
                modifyIORef' seen (L.signedTransactionBytes bytes :)
                fail "MARKED-TEXT the connection dropped"
        result <-
            withRecordedProvider recordings $ \p ->
                submit (adapter p submitter)
        result
            `shouldBe` SubmitUncertain
                "the submission failed before any answer was read"
        readIORef seen `shouldReturn` [sent]
        L.submitTx (boundedAnswers submitter) (L.SignedTransaction sent)
            `shouldReturn` L.NotKnown
                "the submission failed before any answer was read"
    it "says a refusal in the failures' names alone" $
        submitting (L.Rejected (verdictSaying markedWords)) submit
            `shouldReturn` ( SubmitRefused
                                "the ledger refused the transaction \
                                \(TxCmdTxSubmitValidationError, status 400): \
                                \ConwayUtxowFailure UtxoFailure BadInputsUTxO"
                           , [sent]
                           )
    it "says the status alone of an answer that is not the node's verdict" $
        submitting (L.Rejected "MARKED-TEXT BadInputsUTxO") submit
            `shouldReturn` ( SubmitRefused
                                "the ledger refused the transaction \
                                \(status 400); its answer names no failure \
                                \Singular knows"
                           , [sent]
                           )
    it "says a verdict that names nothing it knows without its words" $
        submitting (L.Rejected (verdictSaying "MARKED-TEXT")) submit
            `shouldReturn` ( SubmitRefused
                                "the ledger refused the transaction \
                                \(TxCmdTxSubmitValidationError, status 400); \
                                \its answer names no failure Singular knows"
                           , [sent]
                           )
    it "keeps the node's words only where they are asked for verbatim" $ do
        let body = verdictSaying markedWords
            submitter = L.Submitter (const (pure (L.Rejected body)))
        submitVerbatim submitter signed
            `shouldReturn` SubmitRefused (decodeUtf8 body)
        L.submitTx (boundedAnswers submitter) (L.SignedTransaction sent)
            `shouldReturn` L.Rejected
                ( encodeUtf8
                    "the ledger refused the transaction \
                    \(TxCmdTxSubmitValidationError, status 400): \
                    \ConwayUtxowFailure UtxoFailure BadInputsUTxO"
                )
    it "reads names only where the ledger puts its failures"
        $ forM_
            [
                ( ["ConwayMempoolFailure \"BadInputsUTxO MARKED-TEXT\""]
                , "ConwayMempoolFailure"
                )
            ,
                (
                    [ "ConwayUtxowFailure (UtxoFailure (UtxosFailure \
                      \(FailedUnexpectedly (PlutusFailure \
                      \\"said \\\"(BadInputsUTxO, FeeTooSmallUTxO\\\"\" \
                      \\"MARKED-TEXT\"))))"
                    ]
                , "ConwayUtxowFailure UtxoFailure UtxosFailure \
                  \FailedUnexpectedly PlutusFailure"
                )
            ,
                (
                    [ "BadInputsUTxO x"
                    , "FeeTooSmallUTxO y"
                    , "BadInputsUTxO z"
                    ]
                , "BadInputsUTxO FeeTooSmallUTxO"
                )
            ,
                (
                    [ "ConwayUtxowFailure (UtxoFailure (UtxosFailure \
                      \(ValidationTagMismatch (CollectErrors (NoRedeemer \
                      \(NoWitness (NoCostModel (BadTranslation \
                      \MARKED-TEXT))))))))"
                    ]
                , "ConwayUtxowFailure UtxoFailure UtxosFailure \
                  \ValidationTagMismatch CollectErrors NoRedeemer NoWitness \
                  \NoCostModel"
                )
            ]
        $ \(errors, names) -> do
            (result, _) <-
                submitting (L.Rejected (ledgerVerdict errors)) submit
            result
                `shouldBe` SubmitRefused
                    ( "the ledger refused the transaction \
                      \(TxCmdTxSubmitValidationError, status 400): "
                        <> names
                    )
    it "says of an outcome not known no more than that and the status"
        $ forM_
            [ ("no answer: MARKED-TEXT", noAnswer)
            , ("the transport failed: status 418 MARKED-TEXT", noAnswer)
            , ("status 502", answered "502")
            ,
                ( "status 400 whose body is not the validation verdict of \
                  \the node"
                , answered "400"
                )
            , ("a redirect (status 302) is not followed", redirected "302")
            , ("the answer names no readable transaction id", noOutcome)
            , ("MARKED-TEXT status 500", noOutcome)
            ]
        $ \(reason, said) ->
            submitting (L.NotKnown reason) submit
                `shouldReturn` (SubmitUncertain said, [sent])
    it
        "keeps an answer of status 400 that is not the node's verdict as not \
        \known, through haskell-lockness's own submitter"
        $ do
            let altered =
                    [ r
                        { recCbor = Just sent
                        , recAnswer = "MARKED-TEXT BadInputsUTxO"
                        }
                    | r <- recordings
                    , recPath r == "/submittx"
                    ]
            length altered `shouldBe` 1
            withRecordedService (altered <> recordings) $ \url -> do
                submitter <-
                    koiosSubmitter
                        (defaultConfig preprod url){configPageSize = 20}
                        >>= either (fail . Text.unpack) pure
                withRecordedProvider recordings $ \p ->
                    submit (adapter p submitter)
                        `shouldReturn` SubmitUncertain (answered "400")
    it "sends nothing for another network" $
        submitting
            (L.Submitted ownId)
            (\provider -> submitTx provider otherNetwork signed)
            `shouldReturn` ( SubmitWrongNetwork network otherNetwork
                           , []
                           )
    it "refuses what the preprod node refused, over Koios" $ do
        let recordedRefusal =
                [ r{recCbor = Just sent}
                | r <- recordings
                , recPath r == "/submittx"
                ]
        length recordedRefusal `shouldBe` 1
        sends <- newIORef (0 :: Int)
        withRecordedService (recordedRefusal <> recordings) $ \url -> do
            submitter <-
                koiosSubmitter
                    (defaultConfig preprod url){configPageSize = 20}
                    >>= either (fail . Text.unpack) pure
            let counting = L.Submitter $ \bytes -> do
                    modifyIORef' sends (+ 1)
                    L.submitTx submitter bytes
            withRecordedProvider recordings $ \p ->
                submit (adapter p counting) >>= \case
                    SubmitRefused verdict ->
                        -- the recorded answer says that all inputs are
                        -- spent, in words that are not repeated
                        verdict
                            `shouldBe` "the ledger refused the transaction \
                                       \(TxCmdTxSubmitValidationError, status \
                                       \400): ConwayMempoolFailure"
                    other -> fail (show other)
        readIORef sends `shouldReturn` 1
  where
    bytesOf :: SignedTx -> BS.ByteString
    bytesOf =
        serialize' (eraProtVerHigh @ConwayEra) . signedTx
    isUncertain = \case
        SubmitUncertain _ -> True
        _ -> False
    noAnswer = "the service gave no answer"
    answered status =
        "the service answered with status "
            <> status
            <> ", which says nothing about the transaction"
    redirected status =
        "the service answered with a redirect (status "
            <> status
            <> "), which is not followed and says nothing about the \
               \transaction"
    noOutcome =
        "the service's answer names no outcome for this transaction"

{- | A verdict of the node as a submission service gives it, listing these
errors, with a failure name and marked words in a field that is not read.
-}
ledgerVerdict :: [Text.Text] -> BS.ByteString
ledgerVerdict errors =
    LBS.toStrict . Aeson.encode $
        tagged
            "TxSubmitFail"
            ( tagged
                "TxCmdTxSubmitValidationError"
                ( tagged
                    "TxValidationErrorInCardanoMode"
                    ( object
                        [ "era" .= ("(BadInputsUTxO MARKED-TEXT" :: Text.Text)
                        , "kind"
                            .= ("ShelleyTxValidationError" :: Text.Text)
                        , "error" .= errors
                        ]
                    )
                )
            )
  where
    tagged :: Text.Text -> Aeson.Value -> Aeson.Value
    tagged tag contents =
        object ["tag" .= tag, "contents" .= contents]

-- | A verdict of the node whose failure says the given words.
verdictSaying :: Text.Text -> BS.ByteString
verdictSaying said =
    encodeUtf8 $
        "{\"tag\":\"TxSubmitFail\",\"contents\":{\"tag\":\
        \\"TxCmdTxSubmitValidationError\",\"contents\":\""
            <> said
            <> "\"}}"

-- | Known failure names among words that are not the command's to repeat.
markedWords :: Text.Text
markedWords =
    "ConwayUtxowFailure (UtxoFailure (BadInputsUTxO (MARKED-TEXT addr_test1)))"

testKey :: SignKeyDSIGN Ed25519DSIGN
testKey = genKeyDSIGN (mkSeedFromBytes (BS.replicate 32 1))
