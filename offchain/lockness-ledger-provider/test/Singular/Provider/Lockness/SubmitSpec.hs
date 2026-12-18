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
import Data.ByteString qualified as BS
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.Text qualified as Text
import Lockness.Koios (Config (..), defaultConfig)
import Lockness.Koios.Submitter (koiosSubmitter)
import Lockness.Seam.Objects qualified as O
import Lockness.Submit qualified as L
import Singular.Provider.Lockness.Fixtures
import Singular.Provider.Lockness.Recorded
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
                fail "the connection dropped"
        result <-
            withRecordedProvider recordings $ \p ->
                submit (adapter p submitter)
        result `shouldSatisfy` isUncertain
        readIORef seen `shouldReturn` [sent]
    it "refuses with the node's verdict" $
        submitting (L.Rejected "BadInputsUTxO") submit
            `shouldReturn` (SubmitRefused "BadInputsUTxO", [sent])
    it "is uncertain when the outcome is not known, with the reason" $
        submitting (L.NotKnown "no answer in time") submit
            `shouldReturn` ( SubmitUncertain "no answer in time"
                           , [sent]
                           )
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
                        verdict
                            `shouldSatisfy` Text.isInfixOf
                                "TxCmdTxSubmitValidationError"
                    other -> fail (show other)
        readIORef sends `shouldReturn` 1
  where
    bytesOf :: SignedTx -> BS.ByteString
    bytesOf =
        serialize' (eraProtVerHigh @ConwayEra) . signedTx
    isUncertain = \case
        SubmitUncertain _ -> True
        _ -> False

testKey :: SignKeyDSIGN Ed25519DSIGN
testKey = genKeyDSIGN (mkSeedFromBytes (BS.replicate 32 1))
