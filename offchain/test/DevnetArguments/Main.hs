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
import Control.Exception
    ( IOException
    , finally
    , onException
    , try
    , uninterruptibleMask_
    )
import Control.Monad (filterM, forM_, unless)
import Data.Either (fromRight)
import Data.List (isInfixOf, isPrefixOf, nub)
import Data.Maybe (fromMaybe, isJust)
import GHC.Clock (getMonotonicTime)
import Network.HTTP.Client
    ( HttpException
    , defaultManagerSettings
    , httpLbs
    , newManager
    , parseRequest
    )
import System.Directory
    ( doesDirectoryExist
    , findExecutable
    , getCurrentDirectory
    , listDirectory
    )
import System.Environment (getEnvironment, lookupEnv)
import System.Exit (ExitCode (..), die, exitFailure)
import System.FilePath ((</>))
import System.IO
    ( IOMode (..)
    , hClose
    , hGetLine
    , hPutStrLn
    , stderr
    , withFile
    )
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files (setFileMode)
import System.Posix.Signals
    ( nullSignal
    , sigKILL
    , sigTERM
    , signalProcess
    , signalProcessGroup
    )
import System.Process
    ( CreateProcess (..)
    , Pid
    , ProcessHandle
    , StdStream (..)
    , createProcess
    , getPid
    , getProcessExitCode
    , proc
    )
import System.Timeout (timeout)
import Text.Read (readMaybe)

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
    , ranStopped :: Stopped
    -- ^ what it took to stop what the run started
    , ranRunaway :: Bool
    -- ^ whether the launcher passed the resident-size ceiling while it was watched
    , ranLauncher :: Maybe Int
    -- ^ the process identity of the launcher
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
    synthetic <- syntheticCases
    heap <- heapCeilingCases devnet genesis
    retention <- retentionCases devnet genesis
    failures <-
        ((synthetic <> heap <> retention <> acceptedArguments) <>) . concat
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
            , "--signing-key"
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
                                <> ": the launcher passed the resident-size ceiling and was stopped as a runaway"
                           | ranRunaway ran
                           ]
                        <> [ name <> ": it needed " <> show (ranStopped ran) <> " to be stopped"
                           | ranStopped ran /= Left'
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

{- | Run the launcher for a case: its arguments, the temporary directory and genesis it is given. It must end within fifteen seconds: for an argument
list it does not read, a longer run means that a chain started.
-}
run
    :: FilePath -> FilePath -> FilePath -> FilePath -> [String] -> IO Ran
run = runWithin 15

-- | 'run' with its own time limit, in seconds.
runWithin
    :: Double
    -> FilePath
    -> FilePath
    -> FilePath
    -> FilePath
    -> [String]
    -> IO Ran
runWithin seconds devnet genesis directory capture arguments = do
    environment <- getEnvironment
    let overridden = ["TMPDIR", "E2E_GENESIS_DIR"]
    runCommand
        seconds
        (proc devnet arguments)
            { env =
                Just
                    ( [("TMPDIR", directory), ("E2E_GENESIS_DIR", genesis)]
                        <> filter ((`notElem` overridden) . fst) environment
                    )
            , cwd = Just directory
            }
        directory
        capture

-- | How stopping what a run started went: it left of its own accord, was ended by TERM, needed KILL, or could not be ended at all.
data Stopped = Left' | ByTerm | ByKill | NotStopped
    deriving stock (Eq, Show)

-- | The most resident memory, in kB, a launcher may reach under watch before it is stopped as a runaway: two gigabytes.
residentCeiling :: Int
residentCeiling = 2_000_000

{- | Run the command, which owns a process group of its own, for at most the given seconds, watching the directory and the processes every 50
milliseconds, and the resident size of the command (a command past the ceiling is stopped as a runaway). Whatever the command started is then stopped
by its identity (the group it leads), never by what its command line says: TERM, a bounded wait, KILL, a bounded wait, and the result checked and
reported. The same stop runs when the run is left by an exception, so a test that is interrupted or times out leaves nothing running.
-}
runCommand
    :: Double -> CreateProcess -> FilePath -> FilePath -> IO Ran
runCommand seconds process directory capture = do
    began <- getMonotonicTime
    let outPath = capture <> "/out"
        errPath = capture <> "/err"
        watch handle pid (seen, created) = do
            status <- getProcessExitCode handle
            processes <- processesNaming directory
            entries <- try @IOException (listDirectory directory)
            resident <- maybe (pure 0) residentOf pid
            let seen' = nub (processes <> seen)
                created' = nub (fromRight [] entries <> created)
            case status of
                Just code -> pure (Just code, seen', created', False)
                Nothing
                    | resident > residentCeiling -> pure (Nothing, seen', created', True)
                    | otherwise -> do
                        now <- getMonotonicTime
                        if now - began >= seconds
                            then pure (Nothing, seen', created', False)
                            else threadDelay 50_000 >> watch handle pid (seen', created')
    (ended, seenDuring, createdDuring, runaway, stopped, launcher) <-
        withFile outPath WriteMode $ \out -> withFile errPath WriteMode $ \err -> do
            (_, _, _, handle) <-
                createProcess
                    process
                        { std_out = UseHandle out
                        , std_err = UseHandle err
                        , create_group = True
                        }
            pid <- getPid handle
            (finished, seen, created, exceeded) <-
                watch handle pid ([], []) `onException` stopOwned handle pid
            how <- stopOwned handle pid
            pure (finished, seen, created, exceeded, how, pid)
    -- what still carries the run's identity once the launcher is stopped: its temporary directory in the command line or in the environment
    -- a node of a launcher that has just gone goes with it within moments: give it a few seconds before calling it a survivor
    survivors <- untilNoneOwned directory 60
    forM_
        survivors
        (try @IOException . signalProcess sigKILL . fromIntegral)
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
            , ranStopped = stopped
            , ranRunaway = runaway
            , ranLauncher = fromIntegral <$> launcher
            }

{- | Stop what a command started in a group of its own, on every exit path of the run, the normal one included. When the leader is reaped and the group
is empty nothing is signalled and the answer is that it left by itself. Otherwise: TERM to the group, up to ten seconds for the leader to be reaped and
the group to be empty, then KILL to the group and up to ten more; the answer says which signal it took, or that nothing worked.
The escalation is uninterruptible, so a cancellation (a timeout, an interrupt) arriving during a wait is delivered only after the group has been verified, and then propagates.
-}
stopOwned :: ProcessHandle -> Maybe Pid -> IO Stopped
stopOwned handle pid = uninterruptibleMask_ $ do
    let signalGroup signal = forM_ pid (try @IOException . signalProcessGroup signal)
        groupAlive = case pid of
            Nothing -> pure False
            Just p ->
                either (const False) (const True)
                    <$> try @IOException (signalProcessGroup nullSignal p)
        gone = do
            status <- getProcessExitCode handle
            alive <- groupAlive
            pure (isJust status && not alive)
        settled :: Int -> IO Bool
        settled remaining = do
            done <- gone
            if done
                then pure True
                else
                    if remaining <= 0
                        then pure False
                        else threadDelay 50_000 >> settled (remaining - 1)
    already <- gone
    if already
        then pure Left'
        else do
            signalGroup sigTERM
            byTerm <- settled 200
            if byTerm
                then pure ByTerm
                else do
                    signalGroup sigKILL
                    byKill <- settled 200
                    pure (if byKill then ByKill else NotStopped)

-- | The resident set of a process in kB, or none when it is gone.
residentOf :: Pid -> IO Int
residentOf pid = do
    status <-
        try @IOException (readFile ("/proc/" <> show pid <> "/status"))
    pure $ case status of
        Right text
            | (line : _) <- [l | l <- lines text, "VmRSS:" `isPrefixOf` l]
            , [number] <- take 1 (words (drop 6 line)) ->
                fromMaybe 0 (readMaybe number)
        _ -> 0

-- | The processes whose command line names the directory (a chain's node does).
processesNaming :: FilePath -> IO [Int]
processesNaming directory = processesWhere (directory `isInfixOf`) "cmdline"

{- | The processes that carry the run's identity: its temporary directory in the command line or as the TMPDIR of the environment the launcher was
started with (a launcher's own command line does not name it).
-}
processesOwning :: FilePath -> IO [Int]
processesOwning directory = do
    byCommandLine <- processesNaming directory
    byEnvironment <-
        processesWhere
            (("TMPDIR=" <> directory <> "\0") `isInfixOf`)
            "environ"
    pure (nub (byCommandLine <> byEnvironment))

processesWhere :: (String -> Bool) -> FilePath -> IO [Int]
processesWhere wanted file = do
    entries <- listDirectory "/proc"
    let pids =
            [ read entry
            | entry <- entries
            , not (null entry)
            , all (`elem` ['0' .. '9']) entry
            ]
    filterM
        ( \pid ->
            either (const False) wanted
                <$> try @IOException
                    ( readFile ("/proc/" <> show (pid :: Int) <> "/" <> file) >>= \text -> length text `seq` pure text
                    )
        )
        pids

-- | The processes that carry the run's identity, scanned until there are none or the number of 50 ms turns is spent.
untilNoneOwned :: FilePath -> Int -> IO [Int]
untilNoneOwned directory turns = do
    owned <- processesOwning directory
    if null owned || turns <= 0
        then pure owned
        else threadDelay 50_000 >> untilNoneOwned directory (turns - 1)

{- | How long to wait for the settings line, in microseconds: 1200 s, longer than cardano-node-clients' own limits add up to on Linux before
it gives up and says why. Socket and first block 180 s each, and one second start, only for a chain that is too old and still empty:
first start 5 + 180 + 180, stopping that node 20, second start (1.5 * 185 + 5) + 180 + 180: 1028 s. That sum is no upper bound: macOS adds
2 s for the node's guardian, and @devnet@'s own steps come after.
-}
settingsWait :: Int
settingsWait = 1_200_000_000

{- | A launcher answering requests does not keep them. Every exchange it serves is written out as it happens; the launcher must not also hold it in
memory, or its heap grows with the work done (a batch measurement of ten minutes made it exceed three gigabytes). It is started under a heap ceiling of
320 MB (its start needs more than 256), asked a thousand times for the protocol parameters (tens of kilobytes recorded for each answer) and must stay up and answer every one.
-}
retentionCases :: FilePath -> FilePath -> IO [String]
retentionCases devnet genesis =
    withSystemTempDirectory "devnet-retention" $ \directory ->
        withSystemTempDirectory "devnet-retention-capture" $ \capture -> do
            environment <- getEnvironment
            let overridden = ["TMPDIR", "E2E_GENESIS_DIR"]
                errPath = capture <> "/err"
            (answered, survivors) <- withFile errPath WriteMode $ \err -> do
                (_, Just out, _, handle) <-
                    createProcess
                        (proc devnet ["+RTS", "-M320m", "-RTS"])
                            { env =
                                Just
                                    ( [("TMPDIR", directory), ("E2E_GENESIS_DIR", genesis)]
                                        <> filter ((`notElem` overridden) . fst) environment
                                    )
                            , cwd = Just directory
                            , std_out = CreatePipe
                            , std_err = UseHandle err
                            , create_group = True
                            }
                pid <- getPid handle
                let stop = stopOwned handle pid
                    -- without a settings line the reason is only on the launcher's standard error, which goes away with its directory
                    said = do
                        hClose err
                        text <- readFile errPath
                        mapM_
                            (hPutStrLn stderr)
                            ( "devnet gave no settings line; the end of its standard error:"
                                : reverse (take 80 (reverse (lines text)))
                            )
                    serve = do
                        settings <-
                            timeout settingsWait (hGetLine out) `onException` said
                        case settings >>= providerUrl of
                            Nothing -> do
                                said
                                pure 0
                            Just url -> do
                                manager <- newManager defaultManagerSettings
                                request <- parseRequest (url <> "/cli_protocol_params")
                                let ask :: Int -> IO Int
                                    ask count
                                        | count >= 1000 = pure count
                                        | otherwise = do
                                            reply <- try @HttpException (httpLbs request manager)
                                            case reply of
                                                Right _ -> ask (count + 1)
                                                Left _ -> pure count
                                ask 0
                answered <- serve `finally` stop
                survivors <- untilNoneOwned directory 60
                pure (answered, survivors)
            pure
                ( [ "a launcher under a 320 MB heap ceiling answered only "
                        <> show answered
                        <> " of 1000 requests before it stopped answering"
                  | answered < 1000
                  ]
                    <> [ "the launcher left " <> show survivors <> " running"
                       | not (null survivors)
                       ]
                )
  where
    providerUrl line = case breakOn "\"providerUrl\":\"" line of
        Just rest -> Just (takeWhile (/= '"') rest)
        Nothing -> Nothing
    breakOn needle = go
      where
        go [] = Nothing
        go s@(_ : more)
            | needle `isPrefixOf` s = Just (drop (length needle) s)
            | otherwise = go more

{- | A launcher given a heap ceiling far below what it needs
 dies of it, and leaves nothing running. The ceiling is a runtime option the launcher accepts
(it is built to take them) and is given as the first thing on its command line; the chain it starts, if it got that far, goes with it.
-}
heapCeilingCases :: FilePath -> FilePath -> IO [String]
heapCeilingCases devnet genesis =
    withSystemTempDirectory "devnet-heap" $ \directory ->
        withSystemTempDirectory "devnet-heap-capture" $ \capture -> do
            -- the launcher reaches its ceiling only once its chain starts, and it ends as soon as it does: this case waits 1200 s,
            -- as long as for the settings line (see 'settingsWait')
            ran <-
                runWithin
                    1200
                    devnet
                    genesis
                    directory
                    capture
                    ["+RTS", "-M24m", "-RTS"]
            -- the ceiling it carries by default is the one it was built with, not one the caller must remember to give
            built <-
                withSystemTempDirectory "devnet-heap-info" $ \infoDirectory ->
                    withSystemTempDirectory "devnet-heap-info-capture" $ \infoCapture ->
                        run devnet genesis infoDirectory infoCapture ["+RTS", "--info"]
            let said message = ["a launcher given a 24 MB heap ceiling: " <> message]
            pure
                ( case ranEnded ran of
                    Nothing -> said "it did not end by itself"
                    Just ExitSuccess -> said "it ended 0"
                    Just (ExitFailure _)
                        | "Heap exhausted" `isInfixOf` ranErr ran -> []
                        | otherwise ->
                            said ("it ended without a heap error: " <> show (ranErr ran))
                    <> [ "a launcher asked for its runtime flags carries no 3 GB heap ceiling by default: "
                            <> show (ranOut built)
                       | not ("-M3g" `isInfixOf` ranOut built)
                       ]
                    <> [ "a launcher that ran out of heap left "
                            <> show (ranProcesses ran)
                            <> " running"
                       | not (null (ranProcesses ran))
                       ]
                )

{- | Cleanup is exercised without a devnet:
 a command that stands for a launcher that ignores TERM and leaves a child behind, one that ends of its
own accord, and one the run is torn out from under by an exception. Each reports what it did and the test requires that nothing is left alive,
reaped by identity (the launcher's command line does not name its temporary directory).
-}
syntheticCases :: IO [String]
syntheticCases = do
    stubborn <- synthetic
        "a launcher that ignores TERM and leaves a child"
        stubbornScript
        $ \ran left -> do
            pure
                ( [ "it was not stopped by KILL: "
                        <> show (ranStopped ran)
                        <> " after "
                        <> show (ranEnded ran)
                        <> ", stderr "
                        <> show (ranErr ran)
                  | ranStopped ran /= ByKill
                  ]
                    <> [ "something still named the run after it was stopped: "
                            <> show (ranProcesses ran)
                       | not (null (ranProcesses ran))
                       ]
                    <> [ "a process of the run is still alive: " <> show left | not (null left)
                       ]
                )
    polite <- synthetic "a launcher that ends of its own accord" politeScript $ \ran left ->
        pure
            ( [ "it needed stopping: "
                    <> show (ranStopped ran)
                    <> " after "
                    <> show (ranEnded ran)
                    <> ", stderr "
                    <> show (ranErr ran)
              | ranStopped ran /= Left'
              ]
                <> [ "a process of the run is still alive: " <> show left | not (null left)
                   ]
            )
    leavesStubborn <-
        synthetic
            "a launcher that ends of its own accord leaving a child that ignores TERM"
            leavesStubbornScript
            $ \ran left ->
                pure
                    ( [ "the child was not stopped by KILL: " <> show (ranStopped ran)
                      | ranStopped ran /= ByKill
                      ]
                        <> [ "a process of the run is still alive: " <> show left | not (null left)
                           ]
                    )
    leavesPolite <-
        synthetic
            "a launcher that ends of its own accord leaving a child"
            leavesPoliteScript
            $ \ran left ->
                pure
                    ( [ "the child was not stopped by TERM: " <> show (ranStopped ran)
                      | ranStopped ran /= ByTerm
                      ]
                        <> [ "a process of the run is still alive: " <> show left | not (null left)
                           ]
                    )
    torn <-
        tornOut
            "a launcher that ignores TERM, the run torn out by an exception"
            stubbornScript
            2_000_000
    tornDuringTeardown <-
        tornOut
            "a launcher that ended by itself leaving a child that ignores TERM, cancellation during the TERM wait"
            leavesStubbornScript
            1_500_000
    pure
        ( stubborn
            <> polite
            <> leavesStubborn
            <> leavesPolite
            <> torn
            <> tornDuringTeardown
        )
  where
    stubbornScript =
        "#!/bin/sh\ntrap '' TERM\necho $$ > \"$1\"\nsleep 300 &\necho $! >> \"$1\"\nwait\n"
    leavesStubbornScript =
        "#!/bin/sh\ntrap '' TERM\necho $$ > \"$1\"\nsleep 300 &\necho $! >> \"$1\"\n"
    leavesPoliteScript = "#!/bin/sh\necho $$ > \"$1\"\nsleep 300 &\necho $! >> \"$1\"\n"
    politeScript = "#!/bin/sh\necho $$ > \"$1\"\necho done\n"
    synthetic name script judge =
        withSystemTempDirectory "devnet-synthetic" $ \directory ->
            withSystemTempDirectory "devnet-synthetic-capture" $ \capture -> do
                let scriptPath = capture <> "/launcher.sh"
                    pidFile = capture <> "/pids"
                writeFile scriptPath script
                setFileMode scriptPath 0o700
                ran <-
                    runCommand
                        3
                        (stubbedProcess scriptPath pidFile directory)
                        directory
                        capture
                pids <- pidsOf pidFile
                alive <- filterM stillAlive pids
                problems <- judge ran alive
                pure [name <> ": " <> problem | problem <- problems]
    tornOut name script microseconds =
        withSystemTempDirectory "devnet-synthetic" $ \directory ->
            withSystemTempDirectory "devnet-synthetic-capture" $ \capture -> do
                let scriptPath = capture <> "/launcher.sh"
                    pidFile = capture <> "/pids"
                writeFile scriptPath script
                setFileMode scriptPath 0o700
                -- the run is cut short by an exception part way, as an interrupted or timed-out test is
                interrupted <-
                    timeout
                        microseconds
                        ( runCommand
                            30
                            (stubbedProcess scriptPath pidFile directory)
                            directory
                            capture
                        )
                pids <- pidsOf pidFile
                alive <- filterM stillAlive pids
                pure
                    ( [ name <> ": the cancellation was swallowed, the run went on to its end"
                      | isJust interrupted
                      ]
                        <> [ name
                                <> ": a process of the run is still alive: "
                                <> show alive
                           | not (null alive)
                           ]
                    )
    stubbedProcess scriptPath pidFile directory =
        (proc scriptPath [pidFile])
            { env =
                Just [("TMPDIR", directory), ("PATH", "/run/current-system/sw/bin")]
            , cwd = Just directory
            }
    pidsOf pidFile = do
        text <- try @IOException (readFile pidFile)
        pure
            ( either
                (const [])
                ( \content -> [pid | word <- lines content, Just pid <- [readMaybe word]]
                )
                text
            )
    stillAlive :: Int -> IO Bool
    stillAlive pid = do
        status <-
            try @IOException (readFile ("/proc/" <> show pid <> "/stat"))
        pure $ case status of
            Right text -> case words (drop 1 (dropWhile (/= ')') text)) of
                (state : _) -> state /= "Z"
                [] -> False
            Left _ -> False
