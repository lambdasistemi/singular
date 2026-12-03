{- | The observer of one facade smoke run. The facade calls it from its own
threads, so it is a module of its own that a test can exercise without a
chain.
-}
module Singular.Registry.Private.SmokeObserver (smokeObserver) where

import Control.Concurrent.MVar (newMVar, withMVar)
import Data.Aeson (Value, encode)
import Data.ByteString.Lazy qualified as LBS
import Data.IORef (modifyIORef', newIORef, readIORef)
import System.FilePath ((</>))

{- | The observer of one smoke run, and the events it has seen so far, oldest
first. This short-lived command, unlike the launcher, writes the events it
saw as one document at the end as well as streaming each to the journal.
-}
smokeObserver :: FilePath -> IO (Value -> IO (), IO [Value])
smokeObserver outputDirectory = do
    journalLock <- newMVar ()
    seen <- newIORef []
    let observe event = do
            modifyIORef' seen (event :)
            withMVar
                journalLock
                ( \_ ->
                    LBS.appendFile
                        (outputDirectory </> "independent-facade-sources.jsonl")
                        (encode event <> "\n")
                )
    pure (observe, reverse <$> readIORef seen)
