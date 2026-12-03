{- |
Module      : Main
Description : The built devnet launcher starts nothing for a help flag or an argument it does not read

The launcher is run as a process, as a person runs it, with a temporary directory of its own named by TMPDIR. For @--help@, @-h@ and for each
argument no reader reads, the test shows what the launcher did and, beyond that, what it did not do: no directory of a chain in the temporary
directory and no process whose command line names it (the node of a chain it started would). A launcher that does start a chain is stopped the way
its owner stops it, and anything left is killed, so a failing run leaves no node behind.
-}
module Main (main) where

import Control.Exception (SomeException, try)
import Control.Monad (filterM, forM_, unless)
import Data.List (isInfixOf)
import System.Directory (findExecutable, listDirectory)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..), die, exitFailure)
import System.IO (IOMode (..), hPutStrLn, stderr, withFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Signals (sigKILL, signalProcess)
import System.Process
    ( CreateProcess (..)
    , StdStream (..)
    , createProcess
    , proc
    , terminateProcess
    , waitForProcess
    )
import System.Timeout (timeout)

-- | What running the launcher with some arguments did.
data Ran = Ran
    { ranEnded :: Maybe ExitCode
    -- ^ how it ended on its own within the time given, if it did
    , ranOut :: String
    , ranErr :: String
    , ranLeft :: [FilePath]
    -- ^ what is left in its temporary directory
    , ranProcesses :: [Int]
    -- ^ the processes whose command line names that directory, once the launcher was stopped
    }

data Expect = Prints | Refuses String

main :: IO ()
main = do
    devnet <- findExecutable "devnet" >>= maybe (die "the built devnet is not on the path of the test") pure
    failures <- concat <$> mapM (check devnet) cases
    forM_ failures (hPutStrLn stderr . ("FAIL " <>))
    unless (null failures) exitFailure
    putStrLn ("ok: " <> show (length cases) <> " cases, the launcher started nothing for any of them")

-- | The arguments, and what each must do.
cases :: [(String, [String], Expect)]
cases =
    [ ("--help", ["--help"], Prints)
    , ("-h", ["-h"], Prints)
    , ("--help beside a flag", ["--help", "--genesis-only"], Prints)
    , ("an unknown flag", ["--no-such-flag"], Refuses "--no-such-flag")
    , ("an unknown flag with a value", ["--no-such-flag=1"], Refuses "--no-such-flag=1")
    , ("an unknown word", ["bogus"], Refuses "bogus")
    , ("a known flag then an unknown one", ["--genesis-only", "--no-such-flag"], Refuses "--no-such-flag")
    , ("a flag that needs a value, given none", ["--fund-skey"], Refuses "--fund-skey needs a value")
    , ("a switch given a value", ["--genesis-only=yes"], Refuses "--genesis-only takes no value")
    ]

check :: FilePath -> (String, [String], Expect) -> IO [String]
check devnet (name, arguments, expect) =
    withSystemTempDirectory "devnet-arguments" $ \directory ->
        withSystemTempDirectory "devnet-arguments-capture" $ \capture -> do
            ran <- run devnet directory capture arguments
            let said message = [name <> ": " <> message]
                nothing =
                    [name <> ": the launcher left " <> show (ranLeft ran) <> " in its temporary directory" | not (null (ranLeft ran))]
                        <> [name <> ": a process named the temporary directory " <> show (ranProcesses ran) <> ": a chain was started" | not (null (ranProcesses ran))]
            pure . (nothing <>) $ case (expect, ranEnded ran) of
                (_, Nothing) -> said "it did not end by itself: it started a chain"
                (Prints, Just ExitSuccess)
                    | "Usage: devnet" `isInfixOf` ranOut ran -> []
                    | otherwise -> said ("it printed no usage: " <> show (ranOut ran))
                (Prints, Just code) -> said ("it ended " <> show code <> ", not 0")
                (Refuses _, Just ExitSuccess) -> said "it ended 0 for an argument it does not read"
                (Refuses needle, Just (ExitFailure _))
                    | needle `isInfixOf` ranErr ran -> []
                    | otherwise -> said ("it did not name " <> show needle <> ": " <> show (ranErr ran))

-- | Run the launcher with its own temporary directory for some seconds at most; stop it as its owner does, then kill what remains.
run :: FilePath -> FilePath -> FilePath -> [String] -> IO Ran
run devnet directory capture arguments = do
    environment <- getEnvironment
    let outPath = capture <> "/out"
        errPath = capture <> "/err"
    ended <- withFile outPath WriteMode $ \out -> withFile errPath WriteMode $ \err -> do
        (_, _, _, handle) <-
            createProcess
                (proc devnet arguments)
                    { env = Just (("TMPDIR", directory) : filter ((/= "TMPDIR") . fst) environment)
                    , cwd = Just directory
                    , std_out = UseHandle out
                    , std_err = UseHandle err
                    }
        finished <- timeout 15_000_000 (waitForProcess handle)
        case finished of
            Just _ -> pure ()
            Nothing -> do
                terminateProcess handle
                () <$ timeout 30_000_000 (waitForProcess handle)
        pure finished
    survivors <- processesNaming directory
    forM_ survivors (\pid -> try @SomeException (signalProcess sigKILL (fromIntegral pid)))
    outText <- readFile outPath
    errText <- readFile errPath
    left <- listDirectory directory
    pure Ran{ranEnded = ended, ranOut = outText, ranErr = errText, ranLeft = left, ranProcesses = survivors}

-- | The processes whose command line names the directory.
processesNaming :: FilePath -> IO [Int]
processesNaming directory = do
    entries <- listDirectory "/proc"
    let pids = [read entry | entry <- entries, not (null entry), all (`elem` ['0' .. '9']) entry]
    filterM (\pid -> either (const False) (directory `isInfixOf`) <$> readCommandLine pid) pids

readCommandLine :: Int -> IO (Either SomeException String)
readCommandLine pid = try (readFile ("/proc/" <> show pid <> "/cmdline") >>= \text -> length text `seq` pure text)
