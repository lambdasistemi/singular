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
    -- one lock covers the journal line and the kept event: a callback keeps what it journaled, and the two orders are the same
    let observe event =
            withMVar
                journalLock
                ( \_ -> do
                    LBS.appendFile
                        (outputDirectory </> "independent-facade-sources.jsonl")
                        (encode event <> "\n")
                    modifyIORef' seen (event :)
                )
    pure (observe, reverse <$> readIORef seen)
