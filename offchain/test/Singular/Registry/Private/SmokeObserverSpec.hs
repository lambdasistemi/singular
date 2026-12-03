module Singular.Registry.Private.SmokeObserverSpec (spec) where

import Control.Concurrent (getNumCapabilities, setNumCapabilities)
import Control.Concurrent.Async (forConcurrently_)
import Control.Exception (finally)
import Control.Monad (forM_)
import Data.Aeson (Value, decodeStrict, object, (.=))
import Data.ByteString.Char8 qualified as BS8
import Data.Maybe (fromMaybe)
import Singular.Registry.Private.SmokeObserver (smokeObserver)
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

-- The smoke command's observer is called from the facade's own threads at once.
spec :: Spec
spec = describe "Smoke observer" $ do
    it
        "keeps every event, in the order the journal has them, under concurrent callbacks"
        $ do
            capabilities <- getNumCapabilities
            setNumCapabilities 4
            let run = forM_ [1 .. rounds] $ \_ ->
                    withSystemTempDirectory "smoke-observer" $ \directory -> do
                        (observe, seen) <- smokeObserver directory
                        forConcurrently_ [1 .. threads] $ \thread ->
                            forM_ [1 .. perThread] $ \count ->
                                observe (object ["thread" .= thread, "count" .= count])
                        kept <- seen
                        journal <-
                            BS8.lines
                                <$> BS8.readFile (directory </> "independent-facade-sources.jsonl")
                        let journaled =
                                map
                                    (fromMaybe (error "a journal line is not JSON") . decodeStrict)
                                    journal
                                    :: [Value]
                        length journaled `shouldBe` threads * perThread
                        length kept `shouldBe` length journaled
                        kept `shouldBe` journaled
            run `finally` setNumCapabilities capabilities
  where
    rounds, threads, perThread :: Int
    rounds = 4
    threads = 8
    perThread = 5_000
