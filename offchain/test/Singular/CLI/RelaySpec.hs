{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.RelaySpec
Description : A relay that cannot reach its node has refused nothing
License     : Apache-2.0

The service's answer when its relay cannot reach the node is a status 400 like
a ledger's refusal, and it says nothing of the transaction. A bundle signed
from a vault and sent with 'submitSigned' ends as partial, with the
transaction named as not known. The control is a validation failure from the
same service, which is the ledger's refusal.
-}
module Singular.CLI.RelaySpec
    ( spec
    , relayAnswer
    , validationAnswer
    ) where

import Cardano.Wallet.Tools.Wallet.SubmitWitnesses
    ( Place (..)
    , WitnessFile (..)
    , readWitnessFiles
    )
import Control.Exception (try)
import Data.Aeson (Value (..))
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.Foldable (toList)
import Data.Maybe (fromJust)
import Data.Text (Text)
import Data.Text qualified as T
import Singular.CLI.Failure (CommandFailure (..))
import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.CLI.WriteSubmit (submitSigned)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Testing.FakeService (countAt)
import Singular.Testing.ResumeService
import Test.Hspec

spec :: Spec
spec = describe "a bundle signed from a vault and sent" $ do
    it
        "is partial, with the transaction not known, when the relay cannot \
        \reach its node"
        $ do
            (failure, sent, deployment) <- send 400 relayAnswer
            case failure of
                CommandFailure ended why fields -> do
                    ended `shouldBe` Partial
                    map howOf (submissions fields)
                        `shouldBe` [ Just "sent-unknown"
                                   , Just "not-sent"
                                   , Just "not-sent"
                                   ]
                    map identityOf (submissions fields)
                        `shouldBe` map Just (bodyIds deployment)
                    why `shouldNotContain` "refused"
            sent `shouldBe` 1
    it "control: is a ledger refusal when the service's node judged it" $ do
        (failure, sent, _) <- send 400 validationAnswer
        case failure of
            CommandFailure ended _ fields -> do
                ended `shouldBe` LedgerRefusal
                map howOf (take 1 (submissions fields))
                    `shouldBe` [Just "submission-refused"]
        sent `shouldBe` 1

-- ---------------------------------------------------------
-- The answers
-- ---------------------------------------------------------

-- | The answer of issue 836, byte for byte.
relayAnswer :: ByteString
relayAnswer =
    "{\"contents\":{\"contents\":\"Network.Socket.connect: <socket: 14>: does not exist (No such file or directory)\",\"tag\":\"TxCmdTxSubmitConnectionError\"},\"tag\":\"TxSubmitFail\"}"

-- | A validation failure written in the form of the service's own.
validationAnswer :: ByteString
validationAnswer =
    "{\"contents\":{\"contents\":{\"contents\":{\"era\":\"ShelleyBasedEraConway\",\"error\":[\"ConwayMempoolFailure \\\"fee too small\\\"\"],\"kind\":\"ShelleyTxValidationError\"},\"tag\":\"TxValidationErrorInCardanoMode\"},\"tag\":\"TxCmdTxSubmitValidationError\"},\"tag\":\"TxSubmitFail\"}"

-- | Send the recorded bundle, none of it on the chain, its inputs unspent.
send :: Int -> ByteString -> IO (CommandFailure, Int, Deployment)
send status body = do
    deployment <- loadDeployment
    witnesses <-
        readWitnessFiles (Given [witnessPath]) (deploymentBundle deployment)
            >>= either fail (pure . map foundWitness)
    withDeploymentService
        deployment
        (Chain [] [] (Says status body))
        $ \url requests -> do
            ended <-
                try $
                    submitSigned
                        ( ProviderSettings
                            (fromJust (providerAddress (T.unpack url)))
                            1
                            Nothing
                            Nothing
                        )
                        (deploymentBundle deployment)
                        (deploymentBytes deployment)
                        witnesses
            case ended of
                Right fields -> fail ("sent everything: " <> show fields)
                Left failure -> do
                    seen <- requests
                    pure (failure, countAt "/submittx" seen, deployment)

submissions :: [(Text, Value)] -> [Value]
submissions fields = case lookup "submissions" fields of
    Just (Array rows) -> toList rows
    _ -> []

howOf, identityOf :: Value -> Maybe Text
howOf = textAt "how"
identityOf = textAt "identity"

textAt :: Text -> Value -> Maybe Text
textAt name = \case
    Object o
        | Just (String value) <- KeyMap.lookup (Key.fromText name) o ->
            Just value
    _ -> Nothing
