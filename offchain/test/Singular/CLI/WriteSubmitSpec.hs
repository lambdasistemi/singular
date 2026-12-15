{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.WriteSubmitSpec
Description : A registry write reports what the wallet library's submitter says
License     : Apache-2.0

A registry write sends its bundle with the wallet library, and the receipt of
the write states what the library's receipt states, one submission per
transaction: its identity, how this run came by it, the chain point and the
confirmations, the ledger's answer to a refusal, and the builder's claims. The
expectations are written from the library's receipt of each case, not from what
the seam prints; the exit status of the library maps onto the class the write
ends as.
-}
module Singular.CLI.WriteSubmitSpec (spec) where

import Cardano.Crypto.Hash.Class (hashToBytes)
import Cardano.Ledger.Api.Tx (mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body (mkBasicTxBody)
import Cardano.Ledger.Hashes (extractHash)
import Cardano.Ledger.TxIn (TxId (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Wallet.Backend qualified as Lib
import Cardano.Wallet.Tools.Wallet.Receipt
    ( Entry (..)
    , How (..)
    , Outcome (..)
    , Point (..)
    )
import Data.Aeson (Value, object, (.=))
import Data.ByteString qualified as BS
import Lockness.Seam.Objects qualified as O
import Lockness.Submit qualified as L
import System.Exit (ExitCode (..))
import Test.Hspec

import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.CLI.WriteSubmit
    ( endingClass
    , submissionOf
    )
import Singular.Registry.LedgerProvider (SubmitResult (..))
import Singular.Registry.LibrarySubmit
    ( libraryProvider
    , submitResultOf
    )
import Singular.Registry.ProviderSettings (ProviderSettings (..))

identity :: BS.ByteString
identity = BS.replicate 32 0xab

point :: Point
point = Point 1234 (BS.replicate 32 0xcd) 3

-- | Both halves of the seam: the receipt entries, and the submitter's answers.
spec :: Spec
spec = receiptSpec >> submitResultSpec

receiptSpec :: Spec
receiptSpec = describe "a registry write's submissions are the library's receipt" $ do
    it
        "a transaction this run sent states its chain point and confirmations"
        $ submissionOf (Entry identity (Confirmed Sent (Just point)) ["mint"])
            `shouldBe` confirmed "sent"
    it "a transaction the chain held already is found, and says so" $
        submissionOf (Entry identity (Confirmed Found (Just point)) ["mint"])
            `shouldBe` confirmed "found"
    it "a transaction the ledger refused carries the ledger's answer" $
        submissionOf (Entry identity (Refused "bad inputs") ["mint"])
            `shouldBe` object
                [ "identity" .= hexIdentity
                , "how" .= ("submission-refused" :: String)
                , "ledgerAnswer" .= ("bad inputs" :: String)
                , "claims" .= ["mint" :: String]
                ]
    it
        "a transaction whose fate is unknown, or never sent, is told as it is"
        $ do
            submissionOf (Entry identity SentUnknown [])
                `shouldBe` bare "sent-unknown"
            submissionOf (Entry identity NotSent [])
                `shouldBe` bare "not-sent"
    it "the exit status of the library ends the write as its class" $
        map
            endingClass
            [ ExitFailure 10
            , ExitFailure 11
            , ExitFailure 12
            , ExitFailure 13
            , ExitFailure 15
            , ExitFailure 26
            ]
            `shouldBe` [ ClientRefusal
                       , LedgerRefusal
                       , NodeUnavailable
                       , Timeout
                       , Partial
                       , Partial
                       ]
    it "the write's provider settings are the library's" $
        libraryProvider
            ProviderSettings
                { providerUrl = "http://koios.test/api/v1"
                , providerMagic = 42
                , providerTokenFile = Just "/run/token"
                , providerTimeDirectory = Just "/var/time"
                }
            `shouldBe` Lib.ProviderSettings
                { Lib.koiosUrl = "http://koios.test/api/v1"
                , Lib.koiosTokenFile = Just "/run/token"
                , Lib.koiosNetworkTime = Just "/var/time"
                , Lib.koiosMagic = 42
                }
  where
    hexIdentity =
        "abababababababababababababababababababababababababababababababab"
            :: String
    confirmed :: String -> Value
    confirmed how =
        object
            [ "identity" .= hexIdentity
            , "how" .= how
            , "chainPoint"
                .= object
                    [ "slot" .= (1234 :: Int)
                    , "blockHash"
                        .= ( "cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd"
                                :: String
                           )
                    ]
            , "confirmations" .= (3 :: Int)
            , "claims" .= ["mint" :: String]
            ]
    bare :: String -> Value
    bare how =
        object
            [ "identity" .= hexIdentity
            , "how" .= how
            , "claims" .= ([] :: [String])
            ]

{- | What the wallet library's submitter says of one transaction is what a
registry write's journal reads: a verdict of the ledger is a refusal, an
accepted transaction is accepted only under its own identity, and any other
answer is an outcome nobody knows.
-}
submitResultSpec :: Spec
submitResultSpec = describe "the answer of the library's submitter" $ do
    it "names the transaction that was sent: accepted" $
        submitResultOf own (L.Submitted (O.TxId ownBytes))
            `shouldBe` SubmitAccepted own
    it "names another transaction: unknown, never accepted" $
        submitResultOf own (L.Submitted (O.TxId (BS.replicate 32 0x01)))
            `shouldSatisfy` \case
                SubmitUncertain _ -> True
                _ -> False
    it
        "is the ledger's verdict: refused, with the verdict's words, never accepted"
        $ submitResultOf own (L.Rejected "BadInputsUTxO")
            `shouldBe` SubmitRefused "BadInputsUTxO"
    it
        "is no answer: unknown, with the reason, neither refused nor accepted"
        $ submitResultOf own (L.NotKnown "connection reset")
            `shouldBe` SubmitUncertain "connection reset"
  where
    own = txIdTx (mkBasicTx mkBasicTxBody :: ConwayTx)
    TxId ownHash = own
    ownBytes = hashToBytes (extractHash ownHash)
