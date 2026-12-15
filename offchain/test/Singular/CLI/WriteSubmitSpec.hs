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

import Cardano.Wallet.Tools.Wallet.Backend qualified as Lib
import Cardano.Wallet.Tools.Wallet.Receipt
    ( Entry (..)
    , How (..)
    , Outcome (..)
    , Point (..)
    )
import Data.Aeson (Value, object, (.=))
import Data.ByteString qualified as BS
import System.Exit (ExitCode (..))
import Test.Hspec

import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.CLI.WriteSubmit
    ( endingClass
    , libraryProvider
    , submissionOf
    )
import Singular.Registry.ProviderSettings (ProviderSettings (..))

identity :: BS.ByteString
identity = BS.replicate 32 0xab

point :: Point
point = Point 1234 (BS.replicate 32 0xcd) 3

spec :: Spec
spec = describe "a registry write's submissions are the library's receipt" $ do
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
