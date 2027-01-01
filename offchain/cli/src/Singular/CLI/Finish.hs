{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.CLI.Finish
Description : Print a command's receipt and name its exit status
License     : Apache-2.0

Every command ends here, and the exit status is that of its outcome class
("Singular.CLI.Receipt"). A command that stops early is its own receipt, naming
its outcome class and why.

Where the receipt goes depends on standard output. When it is not a terminal the
whole receipt is printed there as JSON, and written to @--receipt FILE@ when one
is given, as it always was. When it is a terminal the whole receipt is written to a
file (the one named, or one under the state directory) and a person is shown a
summary: the command, its outcome, the time it took, the values the command names
as its result, and one line naming the file. A receipt file that cannot be written
never changes the outcome or the exit status: it is said in one line on standard
error. The terminal test is the one 'withTracing' is given by the entry point:
'hIsTerminalDevice'.

Asynchronous cancellation and infrastructure wait failures propagate unchanged
after the action's cleanup and journal preservation. They supply no command
verdict and must not become client or ledger refusals here.
-}
module Singular.CLI.Finish
    ( finish
    , finishFor
    , finishNaming
    , finishNamingFor
    , defaultResultKeys
    , saying
    , writeReceipt
    , waitEnding
    ) where

import Control.Applicative ((<|>))
import Control.Exception
    ( IOException
    , SomeAsyncException
    , SomeException
    , fromException
    , someExceptionContext
    , try
    , tryJust
    )
import Control.Exception.Context (getExceptionAnnotations)
import Control.Monad (forM_, msum, unless, when)
import Control.Tracer (Tracer, traceWith)
import Data.Aeson (Value (..), toJSON)
import Data.Aeson qualified as Aeson
import Data.Aeson.Encode.Pretty (encodePretty)
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString.Lazy qualified as LBS
import Data.ByteString.Lazy.Char8 qualified as BLC
import Data.Either (fromRight)
import Data.Foldable (toList)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Text.IO qualified as TIO
import Data.Time.Clock (getCurrentTime)
import Data.Time.Format (defaultTimeLocale, formatTime)
import Numeric (showFFloat)
import System.Directory
    ( XdgDirectory (XdgState)
    , createDirectoryIfMissing
    , getXdgDirectory
    )
import System.Exit (ExitCode (..))
import System.FilePath (takeDirectory, (</>))
import System.IO (hIsTerminalDevice, hPutStrLn, stderr, stdout)
import System.Posix.Files
    ( ownerExecuteMode
    , ownerReadMode
    , ownerWriteMode
    , setFileMode
    , unionFileModes
    )
import System.Posix.IO (closeFd, createFile)

import Singular.CLI.Failure
    ( CommandFailure (..)
    , OfACreation (..)
    , SayAfterwards (..)
    , SeedOnScreen (..)
    , Warned (..)
    , reportedOf
    )
import Singular.CLI.Live (receipt)
import Singular.CLI.Receipt
    ( OutcomeClass (..)
    , exitCodeOf
    , outcomeName
    )
import Singular.CLI.Stop (factsOfReason)
import Singular.CLI.Trace
    ( Event (..)
    , RefusalKind (..)
    , Trace (..)
    , What (..)
    , onItsLine
    )
import Singular.Registry.Trace (startTimer)
import Singular.Registry.WaitTypes
    ( WaitFailure (..)
    , WaitStage (..)
    , txIdHex
    )

{- | Print the receipt, write it where asked, and exit with the class of
its outcome. A failure is its own receipt. The command's stream opens with
its start and closes with its outcome class and elapsed time, before the
receipt is printed. A refusal outcome whose refusal was not reported where it
happened (a refusal before any transaction is built) is reported here, so
every refusal receipt has exactly one refusal event.
-}
finish
    :: Tracer IO Trace -> T.Text -> Maybe FilePath -> IO Value -> IO ExitCode
finish = finishFor "singular"

-- | 'finish' in a program of this name: the one line it says on standard error starts with it.
finishFor
    :: String
    -> Tracer IO Trace
    -> T.Text
    -> Maybe FilePath
    -> IO Value
    -> IO ExitCode
finishFor program = finishNamingFor program defaultResultKeys

{- | The values a person keeps from a receipt, in the order they are shown: the registry's state token and address, the reference of a booking and its transaction, the instant
its request is due, the hash of a bundle and the two files a deployment writes. A receipt that has none of them shows the command, its outcome and the file.
-}
defaultResultKeys :: [T.Text]
defaultResultKeys =
    [ "stateToken"
    , "registry"
    , "booking-output"
    , "booking-transaction"
    , "deadline-ms"
    , "bundleHash"
    , "releaseIdentity"
    , "referenceRecord"
    ]

-- | 'finish' for a command that names the keys of its result: at a terminal the summary shows those of them the receipt has, in the order given.
finishNaming
    :: [T.Text]
    -> Tracer IO Trace
    -> T.Text
    -> Maybe FilePath
    -> IO Value
    -> IO ExitCode
finishNaming = finishNamingFor "singular"

-- | 'finishNaming' in a program of this name.
finishNamingFor
    :: String
    -> [T.Text]
    -> Tracer IO Trace
    -> T.Text
    -> Maybe FilePath
    -> IO Value
    -> IO ExitCode
finishNamingFor program keys tracer command target action = do
    traceWith tracer (Trace [] (What (CommandStarted command)))
    elapsed <- startTimer
    result <- tryJust receiptFailure action
    let sayAfterwards = case result of
            Left thrown ->
                sequence_
                    [ said
                    | SayAfterwards said <-
                        getExceptionAnnotations (someExceptionContext thrown)
                    ]
            Right _ -> pure ()
    seedShown <- case result of
        Left thrown ->
            or
                <$> sequence
                    [ asked
                    | SeedOnScreen asked <-
                        getExceptionAnnotations (someExceptionContext thrown)
                    ]
        Right _ -> pure False
    creation <- case result of
        Left thrown ->
            msum
                <$> sequence
                    [ noted
                    | OfACreation noted <-
                        getExceptionAnnotations (someExceptionContext thrown)
                    ]
        Right _ -> pure Nothing
    let warned = case result of
            Left thrown ->
                [ ("warning", said)
                | Warned said <-
                    getExceptionAnnotations (someExceptionContext thrown)
                ]
            Right _ -> []
    let (ending, outcome, reported) = case result of
            Right v -> (v, outcomeOf v, False)
            Left (e :: SomeException) -> case reportedOf e of
                (marked, failure) -> case fromException failure of
                    Just refused ->
                        ended marked (afterCreating creation refused)
                    Nothing -> case fromException failure of
                        Just (waited :: WaitFailure) ->
                            ended marked (waitEndingOf creation waited)
                        Nothing ->
                            ended marked
                                . afterCreating creation
                                $ CommandFailure
                                    ClientRefusal
                                    (show failure)
                                    []
        value = case ending of
            Object fields ->
                Object (foldr (uncurry KeyMap.insert) fields warned)
            other -> other
        rendered = encodePretty value
        -- what the screen says of a stop whose reason carries the way to run
        -- its creation again: the reason's own facts, and that advice unless
        -- the session's own lines already name the seed
        screen = case result of
            Left (e :: SomeException)
                | Just seed <- creation
                , Just (CommandFailure _ why _) <-
                    fromException (snd (reportedOf e)) ->
                    Just $
                        factsOfReason (T.pack why)
                            <> if seedShown
                                then ""
                                else T.pack (againAdvice seed)
            _ -> Nothing
    ms <- elapsed
    -- a refusal not reported where it happened is reported here, once
    unless reported $
        forM_ (refusalOf outcome) $ \kind ->
            traceWith tracer (Trace [] (What (Refused kind Nothing)))
    traceWith
        tracer
        (Trace [] (What (CommandEnded command (outcomeName outcome) ms)))
    terminal <-
        fromRight False
            <$> try @IOException (hIsTerminalDevice stdout)
    if terminal
        then
            atATerminal
                program
                keys
                command
                outcome
                value
                screen
                ms
                (rendered <> "\n")
                target
        else do
            BLC.putStrLn rendered
            forM_ target $ \p -> saying program (writeReceipt p (rendered <> "\n"))
    -- what cannot be said never changes how the command ends
    _ <- tryJust receiptFailure sayAfterwards
    pure (exitCodeOf outcome)
  where
    receiptFailure failure
        | Just (_ :: SomeAsyncException) <- fromException failure = Nothing
        | otherwise = Just failure
    ended marked (CommandFailure c why fields) =
        ( receipt command c (("reason", toJSON (T.pack why)) : fields)
        , c
        , marked
        )

{- | How a command ends when a wait it was in gives up: the outcome class,
always 'Timeout' (its exit status is 'exitCodeOf' of it); the sentence the
receipt gives as @reason@; and the receipt's other fields, in order:
@transaction@, @stage@, @waited-seconds@ and @bound-seconds@. Only a window
seen to close says the transaction is not on the chain; every other end says
it may still land or be accepted, and to look before running the command
again. The sentence never claims more than the wait saw.

'finish' and 'finishNaming' build the receipt of such a command from this
value, so a caller that catches the 'WaitFailure' itself says what
@singular@ says without reading a receipt, except of a creation: the program
knows that one was handed over, and its reason names the seed.
-}
waitEnding :: WaitFailure -> CommandFailure
waitEnding = waitEndingOf Nothing

{- | 'waitEnding', for a transaction that creates a registry when it is one:
the seed it is made from, where its body names exactly one. Running a creation
again is advised only with that seed: the chain can still change to a branch
that holds the first, and only with the same seed is there at most one.
-}
waitEndingOf :: Maybe (Maybe T.Text) -> WaitFailure -> CommandFailure
waitEndingOf creation waited =
    CommandFailure
        Timeout
        reason
        [ ("transaction", toJSON (T.pack identity))
        , ("stage", toJSON (T.pack stage))
        , ("waited-seconds", toJSON (waitElapsed waited))
        , ("bound-seconds", toJSON (waitBound waited))
        ]
  where
    identity = txIdHex (waitTxId waited)
    seconds = show (waitBound waited) <> " s"
    lookFirst = case creation of
        Nothing -> "look for it on the chain before running the command again"
        Just seed ->
            "look for it on the chain, and " <> maybe notAgain onlyWith seed
    afterClosed = case creation of
        Nothing ->
            "; it is not on the chain and nothing was spent by it: run the \
            \command again"
        Just seed ->
            ", and the chain did not show it: " <> maybe notAgain onlyWith seed
    (stage, reason) = case (waitStage waited, waitClosedAt waited) of
        (SessionConfirmationWait, Just _) ->
            ( "session-confirmation"
            , "transaction "
                <> identity
                <> " was accepted by the node, and no block took it before its validity window closed"
                <> afterClosed
                <> "; a transaction of the same command that landed earlier stays landed"
            )
        (SessionConfirmationWait, Nothing) ->
            ( "session-confirmation"
            , "transaction "
                <> identity
                <> " was accepted by the node; after "
                <> seconds
                <> " the chain showed neither it nor the end of its validity window, so it may still land: "
                <> lookFirst
            )
        (UndecidedConfirmationWait, _) ->
            ( "session-confirmation"
            , "transaction "
                <> identity
                <> " was accepted by the node and its validity window has closed, but the chain did not show whether a block took it, so it may be on the chain: "
                <> lookFirst
            )
        (SubmissionWait, _) ->
            ( "submission"
            , "the node gave no answer for transaction "
                <> identity
                <> " within "
                <> seconds
                <> "; it may or may not have been accepted: "
                <> lookFirst
            )
        (IndexedConfirmationWait, _) ->
            ( "indexed-confirmation"
            , "the node accepted transaction "
                <> identity
                <> ", but its first output did not reach the indexer within "
                <> seconds
                <> ": "
                <> lookFirst
            )

-- | The one way to run a creation again that was handed over.
onlyWith :: T.Text -> String
onlyWith seed =
    "run the command again only with --seed "
        <> T.unpack seed
        <> ", which can only create this same registry"

-- | What is said where the body names no one seed.
notAgain :: String
notAgain = "do not run the command again: it can create a second registry"

{- | A stop after a creation was handed over that is not its wait's: the
program's reason names the seed too. A caller's failure is not changed.
-}
afterCreating
    :: Maybe (Maybe T.Text) -> CommandFailure -> CommandFailure
afterCreating creation stop@(CommandFailure c why fields) = case creation of
    Nothing -> stop
    Just seed -> CommandFailure c (why <> againAdvice seed) fields

-- | What a stop's reason adds of running its creation again.
againAdvice :: Maybe T.Text -> String
againAdvice = ("; " <>) . maybe notAgain onlyWith

-- | The outcome class a receipt names.
outcomeOf :: Value -> OutcomeClass
outcomeOf = \case
    Object o
        | Just (String name) <- KeyMap.lookup "outcome" o
        , (c : _) <- [c | c <- [minBound .. maxBound], outcomeName c == name] ->
            c
    _ -> ClientRefusal

-- | The refusal an outcome class stands for, when it is one.
refusalOf :: OutcomeClass -> Maybe RefusalKind
refusalOf = \case
    ClientRefusal -> Just ClientRefused
    LedgerRefusal -> Just LedgerRejected
    _ -> Nothing

{- | What a person at a terminal is shown, and the file the whole receipt is written to: the command, its outcome and the time it took on one line, the reason when the command
was refused or failed, the values the command names that its receipt has when it succeeded (a command that did not succeed made none of them, whatever its receipt carries), and the file. When the file cannot be written no file is named and the failure is said on standard error.
-}
atATerminal
    :: String
    -> [T.Text]
    -> T.Text
    -> OutcomeClass
    -> Value
    -> Maybe T.Text
    -> Double
    -> BLC.ByteString
    -> Maybe FilePath
    -> IO ()
atATerminal program keys command outcome value screen ms whole target = do
    path <- maybe (defaultReceiptPath command) pure target
    written <-
        saying
            program
            ( case target of
                Nothing -> writePrivateReceipt path whole
                Just _ -> writeReceipt path whole
            )
    TIO.putStrLn
        (command <> " " <> outcomeName outcome <> " (" <> elapsedText ms <> ")")
    -- the receipt keeps the whole reason; a person is not advised twice
    forM_ (screen <|> (factsOfReason <$> reasonOf value)) $ \why ->
        TIO.putStrLn ("reason: " <> onItsLine why)
    when (outcome == Success) $
        mapM_ TIO.putStrLn (resultsOf keys value)
    when written $ putStrLn ("receipt: " <> path)

-- | A receipt file written, and whether it was: a failure is one line on standard error and never an exception.
saying :: String -> IO () -> IO Bool
saying program act =
    try @IOException act >>= \case
        Right () -> pure True
        Left failure -> do
            -- the diagnostic is contained as a trace sink is: when it cannot be written it is dropped, and the outcome stays the command's
            _ <-
                try @IOException
                    ( hPutStrLn
                        stderr
                        ( program
                            <> ": the receipt could not be written: "
                            <> takeWhile (/= '\n') (show failure)
                        )
                    )
            pure False

{- | The receipt file that was not asked for, in the receipts directory of the state directory: private to its owner, as the vault file is (the mode of the file is 0600 whatever the
process mask, and that of its directory 0700), since a receipt names the values a person keeps.
-}
writePrivateReceipt :: FilePath -> BLC.ByteString -> IO ()
writePrivateReceipt path bytes = do
    let directory = takeDirectory path
    createDirectoryIfMissing True directory
    setFileMode directory ownerModes
    createFile path (ownerReadMode `unionFileModes` ownerWriteMode)
        >>= closeFd
    BLC.writeFile path bytes
  where
    ownerModes =
        ownerReadMode
            `unionFileModes` ownerWriteMode
            `unionFileModes` ownerExecuteMode

-- | Write a receipt file where it was asked for: its directory is the person's to have made.
writeReceipt :: FilePath -> BLC.ByteString -> IO ()
writeReceipt = BLC.writeFile

-- | Where a receipt goes when none is asked for: the per-user state directory of Singular, its own directory of receipts, a name of the command and the instant.
defaultReceiptPath :: T.Text -> IO FilePath
defaultReceiptPath command = do
    root <- getXdgDirectory XdgState "singular"
    now <- getCurrentTime
    pure
        ( root
            </> "receipts"
            </> ( T.unpack (T.intercalate "-" (T.words command))
                    <> "-"
                    <> formatTime defaultTimeLocale "%Y%m%dT%H%M%S%QZ" now
                    <> ".json"
                )
        )

-- | The time a command took, as a person reads it.
elapsedText :: Double -> T.Text
elapsedText ms
    | ms >= 1000 = T.pack (showFFloat (Just 1) (ms / 1000) " s")
    | otherwise = T.pack (showFFloat (Just 0) ms " ms")

-- | Why a command was refused or failed, when its receipt says.
reasonOf :: Value -> Maybe T.Text
reasonOf = \case
    Object o | Just (String why) <- KeyMap.lookup "reason" o -> Just why
    _ -> Nothing

{- | The lines showing the named values a receipt has: a text as it is; a
list one item per line under its name, an item's fields on its line;
anything else as compact JSON. Every value and field name is 'onItsLine' so
that it stays on its line.
-}
resultsOf :: [T.Text] -> Value -> [T.Text]
resultsOf keys = \case
    Object o ->
        concatMap
            (\key -> maybe [] (entry key) (KeyMap.lookup (Key.fromText key) o))
            keys
    _ -> []
  where
    entry key = \case
        Array items
            | null items -> [key <> ": none"]
            | otherwise ->
                (key <> ":") : map (("  " <>) . item) (toList items)
        other -> [key <> ": " <> shown other]
    item = \case
        Object fields ->
            T.intercalate
                "  "
                [ onItsLine (Key.toText name) <> " " <> shown v
                | (name, v) <- KeyMap.toAscList fields
                ]
        other -> shown other
    shown = \case
        String s -> onItsLine s
        other ->
            onItsLine
                (TE.decodeUtf8Lenient (LBS.toStrict (Aeson.encode other)))
