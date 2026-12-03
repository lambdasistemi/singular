{- |
Module      : Main
Description : The built devnet launcher starts nothing for a help flag or an argument it does not read

The launcher is run as a process, as a person runs it, with a temporary directory of its own named by TMPDIR and with an absolute genesis
directory, so that a launcher that does start a chain can really start one. For @--help@, @-h@ and for each argument no reader reads, the test shows
what the launcher did and what it did not do, during the run as well as after it: it samples the temporary directory and the processes (every 50
milliseconds) and requires that no directory of a chain appeared in the temporary directory and no process named it at any moment, and that nothing
is left once the launcher has ended. A launcher that does start a chain is stopped the way its owner stops it and anything left is killed, so a
failing run leaves no node behind. @DEVNET_UNDER_TEST@ names another launcher to run the same cases against (the one of an earlier revision).
-}
module Main (main) where

import Control.Concurrent (threadDelay)
import Control.Exception (SomeException, try)
import Control.Monad (filterM, forM_, unless, void)
import Data.Either (fromRight)
import Data.List (isInfixOf, nub)
import System.Directory
    ( doesDirectoryExist
    , findExecutable
    , getCurrentDirectory
    , listDirectory
    )
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode (..), die, exitFailure)
import System.FilePath ((</>))
import System.IO (IOMode (..), hPutStrLn, stderr, withFile)
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Signals (sigKILL, signalProcess)
import System.Process
    ( CreateProcess (..)
    , StdStream (..)
    , createProcess
    , getProcessExitCode
    , proc
    , terminateProcess
    , waitForProcess
    )
import System.Timeout (timeout)

import Devnet.Arguments
    ( refuseFacadeSmokeArguments
    , refuseSpawnArguments
    )

-- | What running the launcher with some arguments did.
data Ran = Ran
    { ranEnded :: Maybe ExitCode
    -- ^ how it ended on its own within the time given, if it did
    , ranOut :: String
    , ranErr :: String
    , ranLeft :: [FilePath]
    -- ^ what is left in its temporary directory once it has ended
    , ranProcesses :: [Int]
    -- ^ the processes whose command line names that directory once the launcher was stopped
    , ranSeen :: [Int]
    -- ^ the processes whose command line named that directory at any moment of the run
    , ranCreated :: [FilePath]
    -- ^ the entries that appeared in that directory at any moment of the run
    }

data Expect = Prints | Refuses String | Passes String

main :: IO ()
main = do
    named <- lookupEnv "DEVNET_UNDER_TEST"
    devnet <-
        maybe
            ( findExecutable "devnet"
                >>= maybe (die "the built devnet is not on the path of the test") pure
            )
            pure
            named
    genesis <- (</> "e2e-test" </> "genesis") <$> getCurrentDirectory
    present <- doesDirectoryExist genesis
    unless
        present
        ( die
            ( "the genesis directory "
                <> genesis
                <> " is not there: run the test from the offchain directory"
            )
        )
    echo <-
        findExecutable "echo"
            >>= maybe (die "no echo on the path of the test") pure
    failures <-
        (acceptedArguments <>) . concat
            <$> mapM (check devnet genesis) (cases echo)
    forM_ failures (hPutStrLn stderr . ("FAIL " <>))
    unless (null failures) exitFailure
    putStrLn
        ( "ok: "
            <> show (length (cases echo))
            <> " cases, the launcher started nothing for any of them"
        )

-- | The arguments, and what each must do.
cases :: FilePath -> [(String, [String], Expect)]
cases echo =
    [ ("--help", ["--help"], Prints)
    , ("-h", ["-h"], Prints)
    , ("--help beside a flag", ["--help", "--genesis-only"], Prints)
    , ("an unknown flag", ["--no-such-flag"], Refuses "--no-such-flag")
    ,
        ( "an unknown flag with a value"
        , ["--no-such-flag=1"]
        , Refuses "--no-such-flag=1"
        )
    , ("an unknown word", ["bogus"], Refuses "bogus")
    ,
        ( "a known flag then an unknown one"
        , ["--genesis-only", "--no-such-flag"]
        , Refuses "--no-such-flag"
        )
    ,
        ( "a flag that needs a value, given none"
        , ["--fund-skey"]
        , Refuses "--fund-skey needs a value"
        )
    ,
        ( "a switch given a value"
        , ["--genesis-only=yes"]
        , Refuses "--genesis-only takes no value"
        )
    ,
        ( "a value flag followed by an unknown flag where its value belongs"
        , ["--evidence-dir", "--no-such-flag"]
        , Refuses "--no-such-flag"
        )
    ,
        ( "facade-smoke with an unknown flag"
        , ["facade-smoke", "--no-such-flag"]
        , Refuses "--no-such-flag"
        )
    ,
        ( "facade-smoke with an unknown flag where the evidence directory belongs"
        , ["facade-smoke", "--evidence-dir", "--no-such-flag"]
        , Refuses "--no-such-flag"
        )
    , ("facade-smoke --help", ["facade-smoke", "--help"], Prints)
    ,
        ( "run passes every argument on to its command"
        ,
            [ "run"
            , echo
            , "--koios-url"
            , "http://127.0.0.1:1/api/v1"
            , "--network-magic"
            , "42"
            , "--wallet-skey"
            , "unused"
            , "--no-such-flag"
            ]
        , Passes "--no-such-flag"
        )
    ]

{- | The argument lists the launcher's readers take stay accepted: the check is pure, so a list that would start a chain is checked without running
the launcher.
-}
acceptedArguments :: [String]
acceptedArguments =
    [ "accepted " <> show arguments <> ": " <> why
    | (arguments, result) <-
        [ (arguments, refuseSpawnArguments arguments) | arguments <- spawnLists
        ]
            <> [ (arguments, refuseFacadeSmokeArguments arguments)
               | arguments <- facadeLists
               ]
    , Left why <- [result]
    ]
  where
    spawnLists =
        [ []
        , ["--genesis-only"]
        , ["--protocol-version", "11"]
        , ["--protocol-version=11", "--fund-skey", "key"]
        , ["--evidence-dir", "evidence"]
        , ["--evidence-dir=evidence"]
        , ["--fund-skey", "key", "--fund-outputs", "2", "--fund-lovelace", "5"]
        ,
            [ "--fund"
            , "key:1:2"
            , "--fund"
            , "other:3:4"
            , "--fund-address"
            , "addr:1:2"
            ]
        ,
            [ "--restart-control-dir"
            , "control"
            , "--restart-resume-timeout-ms"
            , "100"
            ]
        ]
    facadeLists = [["--evidence-dir", "evidence"], ["--evidence-dir=evidence"]]

check
    :: FilePath -> FilePath -> (String, [String], Expect) -> IO [String]
check devnet genesis (name, arguments, expect) =
    withSystemTempDirectory "devnet-arguments" $ \directory ->
        withSystemTempDirectory "devnet-arguments-capture" $ \capture -> do
            ran <- run devnet genesis directory capture arguments
            let said message = [name <> ": " <> message]
                nothing =
                    [ name
                        <> ": the launcher left "
                        <> show (ranLeft ran)
                        <> " in its temporary directory"
                    | not (null (ranLeft ran))
                    ]
                        <> [ name
                                <> ": "
                                <> show (ranCreated ran)
                                <> " appeared in its temporary directory during the run"
                           | not (null (ranCreated ran))
                           ]
                        <> [ name
                                <> ": a process named its temporary directory during the run "
                                <> show (ranSeen ran)
                                <> ": a chain was started"
                           | not (null (ranSeen ran))
                           ]
                        <> [ name
                                <> ": a process still named it after the launcher was stopped "
                                <> show (ranProcesses ran)
                           | not (null (ranProcesses ran))
                           ]
            pure . (nothing <>) $ case (expect, ranEnded ran) of
                (_, Nothing) -> said "it did not end by itself: it started a chain"
                (Prints, Just ExitSuccess)
                    | "Usage: devnet" `isInfixOf` ranOut ran -> []
                    | otherwise -> said ("it printed no usage: " <> show (ranOut ran))
                (Prints, Just code) -> said ("it ended " <> show code <> ", not 0")
                (Passes needle, Just ExitSuccess)
                    | needle `isInfixOf` ranOut ran -> []
                    | otherwise ->
                        said
                            ("it did not pass " <> show needle <> " on: " <> show (ranOut ran))
                (Passes _, Just code) -> said ("it ended " <> show code <> ", not 0")
                (Refuses _, Just ExitSuccess) -> said "it ended 0 for an argument it does not read"
                (Refuses needle, Just (ExitFailure _))
                    | needle `isInfixOf` ranErr ran -> []
                    | otherwise ->
                        said ("it did not name " <> show needle <> ": " <> show (ranErr ran))

-- | Run the launcher with its own temporary directory for some seconds at most, watching it; stop it as its owner does, then kill what remains.
run
    :: FilePath -> FilePath -> FilePath -> FilePath -> [String] -> IO Ran
run devnet genesis directory capture arguments = do
    environment <- getEnvironment
    let outPath = capture <> "/out"
        errPath = capture <> "/err"
        overridden = ["TMPDIR", "E2E_GENESIS_DIR"]
        -- one look at the directory and the processes, every 50 milliseconds, for as long as the launcher runs (at most 15 seconds)
        watch handle ticks (seen, created) = do
            status <- getProcessExitCode handle
            processes <- processesNaming directory
            entries <- try @SomeException (listDirectory directory)
            let seen' = nub (processes <> seen)
                created' = nub (fromRight [] entries <> created)
            case status of
                Just code -> pure (Just code, seen', created')
                Nothing
                    | ticks <= (0 :: Int) -> pure (Nothing, seen', created')
                    | otherwise ->
                        threadDelay 50_000 >> watch handle (ticks - 1) (seen', created')
    (ended, seenDuring, createdDuring) <- withFile outPath WriteMode $ \out -> withFile errPath WriteMode $ \err -> do
        (_, _, _, handle) <-
            createProcess
                (proc devnet arguments)
                    { env =
                        Just
                            ( [("TMPDIR", directory), ("E2E_GENESIS_DIR", genesis)]
                                <> filter ((`notElem` overridden) . fst) environment
                            )
                    , cwd = Just directory
                    , std_out = UseHandle out
                    , std_err = UseHandle err
                    }
        (finished, seen, created) <- watch handle 300 ([], [])
        case finished of
            Just _ -> pure ()
            Nothing -> do
                terminateProcess handle
                void (timeout 30_000_000 (waitForProcess handle))
        pure (finished, seen, created)
    survivors <- processesNaming directory
    forM_
        survivors
        (try @SomeException . signalProcess sigKILL . fromIntegral)
    outText <- readFile outPath
    errText <- readFile errPath
    left <- listDirectory directory
    pure
        Ran
            { ranEnded = ended
            , ranOut = outText
            , ranErr = errText
            , ranLeft = left
            , ranProcesses = survivors
            , ranSeen = seenDuring
            , ranCreated = createdDuring
            }

-- | The processes whose command line names the directory.
processesNaming :: FilePath -> IO [Int]
processesNaming directory = do
    entries <- listDirectory "/proc"
    let pids =
            [ read entry
            | entry <- entries
            , not (null entry)
            , all (`elem` ['0' .. '9']) entry
            ]
    filterM
        (fmap (either (const False) (directory `isInfixOf`)) . readCommandLine)
        pids

readCommandLine :: Int -> IO (Either SomeException String)
readCommandLine pid =
    try
        ( readFile ("/proc/" <> show pid <> "/cmdline") >>= \text -> length text `seq` pure text
        )
