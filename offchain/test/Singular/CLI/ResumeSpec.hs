{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.ResumeSpec
Description : @wallet submit@ again after the first bodies of a deployment landed
License     : Apache-2.0

A registry deployment stopped after its first two bodies were confirmed, and
the operator runs @singular wallet submit@ again. The funding outputs those
two bodies spent are spent on the chain; the third body's is not. The run
finds the two, sends the third and ends well. The control is the same bundle
with the same outputs spent and the two bodies not on the chain: the run is
refused before anything is sent, naming the output that is gone.
-}
module Singular.CLI.ResumeSpec (spec) where

import Control.Exception (finally)
import Data.Aeson (Value (..), decodeStrict')
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Char8 qualified as BC
import Data.Foldable (toList)
import Data.Text (Text)
import Data.Text qualified as T
import GHC.IO.Handle (hDuplicate, hDuplicateTo)
import Singular.CLI.ResumeService
import Singular.CLI.WalletMount (runWalletTree)
import Singular.Testing.FakeService (countAt)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO
    ( IOMode (WriteMode)
    , hClose
    , hFlush
    , stderr
    , stdout
    , withFile
    )
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

spec :: Spec
spec = describe "submitting again after the first bodies landed" $ do
    it
        "finds the two bodies the chain holds, sends the third and ends well"
        $ do
            deployment <- loadDeployment
            run <- submit deployment (Chain [1, 2] [1, 2] (Accepts 3))
            runExit run `shouldBe` ExitSuccess
            map (textAt "how") (transactions run)
                `shouldBe` [Just "found", Just "found", Just "sent"]
            map (textAt "identity") (transactions run)
                `shouldBe` map Just (bodyIds deployment)
            runSubmissions run `shouldBe` 1
    it
        "control: refuses the same bundle, naming the spent input, when the \
        \first two bodies are not on the chain"
        $ do
            deployment <- loadDeployment
            run <- submit deployment (Chain [] [1, 2] (Accepts 3))
            runExit run `shouldBe` ExitFailure 10
            runSubmissions run `shouldBe` 0
            T.unpack (runSaid run)
                `shouldContain` T.unpack (fundingId deployment <> "#TxIx {unTxIx = 1}")

-- ---------------------------------------------------------
-- Running the mounted command
-- ---------------------------------------------------------

data Run = Run
    { runExit :: ExitCode
    , runSaid :: Text
    -- ^ standard output, then standard error
    , runSubmissions :: Int
    -- ^ transactions sent to the service
    }

submit :: Deployment -> Chain -> IO Run
submit deployment chain =
    withDeploymentService deployment chain $ \url requests ->
        withSystemTempDirectory "resume" $ \home -> do
            let outPath = home </> "out"
                errPath = home </> "err"
            status <-
                redirecting stdout outPath
                    . redirecting stderr errPath
                    $ runWalletTree
                        "singular"
                        [("HOME", home), ("XDG_CONFIG_HOME", home)]
                        [ "wallet"
                        , "submit"
                        , bundlePath
                        , "--witnesses"
                        , witnessPath
                        , "--koios-url"
                        , T.unpack url
                        , "--network-magic"
                        , "1"
                        , "--json"
                        , "--confirm-timeout"
                        , "60"
                        ]
            out <- BC.readFile outPath
            err <- BC.readFile errPath
            seen <- requests
            pure
                Run
                    { runExit = status
                    , runSaid = T.pack (BC.unpack out <> BC.unpack err)
                    , runSubmissions = countAt "/submittx" seen
                    }
  where
    redirecting handle path action = do
        hFlush handle
        saved <- hDuplicate handle
        withFile path WriteMode (\file -> hDuplicateTo file handle >> action)
            `finally` ( hFlush handle
                            >> hDuplicateTo saved handle
                            >> hClose saved
                      )

-- | The transactions of the receipt printed on standard output.
transactions :: Run -> [Value]
transactions run = case decodeStrict' (BC.pack (firstLine (runSaid run))) of
    Just (Object receipt)
        | Just (Array rows) <- KeyMap.lookup "transactions" receipt ->
            toList rows
    _ -> []
  where
    firstLine = takeWhile (/= '\n') . T.unpack

textAt :: Text -> Value -> Maybe Text
textAt name = \case
    Object o
        | Just (String value) <- KeyMap.lookup (Key.fromText name) o ->
            Just value
    _ -> Nothing
