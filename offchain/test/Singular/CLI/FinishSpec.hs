{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

{- |
Module      : Singular.CLI.FinishSpec
Description : The receipt at a terminal, and everywhere else
License     : Apache-2.0

Where a command's receipt goes when standard output is a terminal and when it is not.

* At a terminal a person sees the command, its outcome, the time it took, the values the command names as its result and one line naming the file the whole
  receipt was written to, and not the whole receipt.
* Anywhere else the whole receipt is on standard output byte for byte as it was at the base commit, and the file asked for with @--receipt@ is what it was.
* A receipt file that cannot be written never changes the outcome or the exit status of the command: it is said in one line.

A terminal here is a pseudo-terminal that standard output is made to be for the length of the run: the test of "Singular.CLI.Root" is the same call.
-}
module Singular.CLI.FinishSpec
    ( spec
    ) where

import Cardano.Ledger.Api.Tx (txIdTx)
import Control.Exception
    ( IOException
    , annotateIO
    , finally
    , throwIO
    , try
    )
import Control.Monad (forM_)
import Control.Tracer (nullTracer, traceWith)
import Data.Aeson (Value (..), decodeStrict, object, toJSON, (.=))
import Data.Aeson.Encode.Pretty (encodePretty)
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Bits ((.&.))
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BL
import Data.Char (isDigit)
import Data.Either (isLeft)
import Data.List (isInfixOf, isPrefixOf, isSuffixOf)
import Data.Text (Text)
import Data.Text qualified as T
import GHC.IO.Handle (hDuplicate, hDuplicateTo)
import System.Directory (doesFileExist, listDirectory)
import System.Environment (lookupEnv, setEnv, unsetEnv)
import System.Exit (ExitCode (..))
import System.FilePath (takeDirectory, takeFileName, (</>))
import System.IO
    ( Handle
    , IOMode (WriteMode)
    , hClose
    , hFlush
    , hPutStrLn
    , openFile
    , stderr
    , stdout
    , withFile
    )
import System.IO.Temp (withSystemTempDirectory)
import System.Posix.Files
    ( fileMode
    , getFileStatus
    , setFileCreationMask
    )
import System.Posix.IO
    ( closeFd
    , dup
    , dupTo
    , fdToHandle
    , stdOutput
    )
import System.Posix.Terminal (openPseudoTerminal)
import System.Posix.Types (FileMode)
import Test.Hspec

import Singular.CLI.Failure (CommandFailure (..), OfACreation (..))
import Singular.CLI.Finish (finish, finishNaming, waitEnding)
import Singular.CLI.Live (receipt)
import Singular.CLI.Receipt (OutcomeClass (..), exitCodeOf)
import Singular.CLI.Session (refuseTakenBundle)
import Singular.CLI.Trace
    ( ConfirmVerdict (..)
    , SubmitVerdict (..)
    , TipAt (..)
    , TraceLevel (..)
    , TraceRequest (..)
    , TraceSink (..)
    , TxEvent (..)
    , noTraceRequest
    , sentLines
    , tellPerson
    , txUnder
    , withTracing
    )
import Singular.Registry.Signing (signedTx)
import Singular.Registry.Wait (WaitFailure (..), WaitStage (..))
import Singular.Testing.Transactions (signedTransaction)

spec :: Spec
spec = describe "the receipt of a finished command" $ do
    it
        "at a terminal: the command, the outcome, the time, the named results and the file the receipt went to, and not the whole receipt"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let file = dir </> "receipt.json"
            (code, shown, _) <-
                atATerminal
                    (finish nullTracer "registry create" (Just file) (pure sample))
            code `shouldBe` ExitSuccess
            let ls = lines shown
            ls `shouldSatisfy` any ("registry create" `isInfixOf`)
            ls `shouldSatisfy` any ("success" `isInfixOf`)
            ls `shouldSatisfy` elem ("stateToken: " <> sampleToken)
            ls `shouldSatisfy` any (file `isInfixOf`)
            summaryVerdict
                "registry create"
                "success"
                [("stateToken", sampleToken)]
                (Just file)
                shown
                `shouldBe` Right ()
            -- the whole receipt is not on the screen
            shown `shouldSatisfy` (not . isInfixOf "\"transactions\"")
            length ls `shouldSatisfy` (< 12)
            -- and it is in the file, whole
            BS.readFile file
                `shouldReturn` BL.toStrict (encodePretty sample <> "\n")
    it "at a terminal keeps a line break in a reason on the reason's line" $
        withSystemTempDirectory "finish" $ \dir -> do
            let file = dir </> "refused.json"
                refusal = CommandFailure ClientRefusal "first\nsecond" []
            (_, shown, _) <-
                atATerminal
                    ( finish
                        nullTracer
                        "registry create"
                        (Just file)
                        (throwIO refusal)
                    )
            let ls = lines shown
            filter ("reason: " `isPrefixOf`) ls
                `shouldSatisfy` \case
                    [only] -> "second" `isInfixOf` only
                    _ -> False
            ls `shouldNotSatisfy` any ("second" `isPrefixOf`)
    it
        "at a terminal a timeout's reason gives no advice to run submit, and the receipt keeps the whole reason"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let file = dir </> "receipt.json"
                seen =
                    "the transaction aa was accepted and not seen on the chain \
                    \within 600 seconds; it is not sent again in this run"
                advice =
                    "to check it, run submit on the bundle again: it finds the \
                    \transaction if it has landed, and otherwise submits the \
                    \same transaction again, which cannot pay twice"
            (code, shown, _) <-
                atATerminal
                    ( finish
                        nullTracer
                        "registry create"
                        (Just file)
                        ( throwIO
                            (CommandFailure Timeout (seen <> "; " <> advice) [])
                        )
                    )
            code `shouldBe` exitCodeOf Timeout
            lines shown `shouldSatisfy` elem ("reason: " <> seen)
            shown `shouldSatisfy` (not . isInfixOf advice)
            held <- BS.readFile file
            held `shouldSatisfy` BS.isInfixOf (BC.pack advice)
    it
        "at a terminal a creation's timeout cuts the advice to run submit and \
        \says the seed, and the receipt keeps both"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let file = dir </> "receipt.json"
                seen =
                    "the transaction aa was accepted and not seen on the chain \
                    \within 600 seconds; it is not sent again in this run"
                advice =
                    "; to check it, run submit on the bundle again: it finds \
                    \the transaction if it has landed, and otherwise submits \
                    \the same transaction again, which cannot pay twice"
                again =
                    "; run the command again only with --seed aa#0, which can \
                    \only create this same registry"
            (_, shown, _) <-
                atATerminal
                    ( finish
                        nullTracer
                        "registry create"
                        (Just file)
                        ( annotateIO (OfACreation (pure (Just (Just "aa#0")))) $
                            throwIO
                                (CommandFailure Timeout (seen <> advice) [])
                        )
                    )
            lines shown `shouldSatisfy` elem ("reason: " <> seen <> again)
            held <- BS.readFile file
            held `shouldSatisfy` BS.isInfixOf (BC.pack (advice <> again))
    it
        "at a terminal keeps whole a refusal of a path that holds the words of \
        \that advice"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let file = dir </> "receipt.json"
                taken =
                    dir
                        </> "a; it is not sent again in this run; to check it, \
                            \run submit on the bundle again.bundle"
            BS.writeFile taken ""
            (_, shown, _) <-
                atATerminal
                    ( finish
                        nullTracer
                        "registry create"
                        (Just file)
                        (refuseTakenBundle taken >> pure sample)
                    )
            held <- BS.readFile file
            reason <- case decodeStrict held of
                Just (Object written)
                    | Just (String why) <- KeyMap.lookup "reason" written ->
                        pure (T.unpack why)
                _ -> fail "the receipt gives no reason"
            reason `shouldSatisfy` isInfixOf taken
            lines shown `shouldSatisfy` elem ("reason: " <> reason)
    it
        "at a terminal with no file asked for: the whole receipt is in a file under the state directory, and the line names it"
        $ withSystemTempDirectory "finish"
        $ \dir ->
            withStateIn dir $ do
                (code, shown, _) <-
                    atATerminal
                        (finish nullTracer "registry create" Nothing (pure sample))
                code `shouldBe` ExitSuccess
                files <- receiptFilesIn dir
                length files `shouldBe` 1
                let named = [l | l <- lines shown, dir `isInfixOf` l]
                length named `shouldBe` 1
                case files of
                    [only] -> do
                        receiptLineVerdict dir "registry create" shown only
                            `shouldBe` Right ()
                        BS.readFile only
                            `shouldReturn` BL.toStrict (encodePretty sample <> "\n")
                    _ -> expectationFailure "not one receipt file"
    it
        "at a terminal a booking's own result keys are shown, exactly those and in order, and no state token it does not have"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let file = dir </> "booking.json"
            (code, shown, _) <-
                atATerminal
                    (finish nullTracer "registry register" (Just file) (pure booking))
            code `shouldBe` ExitSuccess
            summaryVerdict
                "registry register"
                "success"
                bookingKeys
                (Just file)
                shown
                `shouldBe` Right ()
    it
        "control against mutants of the summary: one that hard-codes the state token, one that leaves out the time, one that names another file, and one that puts the automatic file elsewhere are seen"
        $ do
            let header = "registry register success (1.2 s)"
                keyLines = [k <> ": " <> v | (k, v) <- bookingKeys]
                screen h ks r = unlines ([h] <> ks <> ["receipt: " <> r])
                verdict =
                    summaryVerdict
                        "registry register"
                        "success"
                        bookingKeys
                        (Just "/x/booking.json")
            verdict (screen header keyLines "/x/booking.json") `shouldBe` Right ()
            verdict
                (screen header ["stateToken: " <> sampleToken] "/x/booking.json")
                `shouldSatisfy` isLeft
            verdict
                (screen "registry register success" keyLines "/x/booking.json")
                `shouldSatisfy` isLeft
            verdict (screen header keyLines "/x/other.json")
                `shouldSatisfy` isLeft
            receiptLineVerdict
                "/s"
                "registry register"
                "receipt: /s/singular/receipts/registry-register-20261208T001900Z.json"
                "/s/singular/receipts/registry-register-20261208T001900Z.json"
                `shouldBe` Right ()
            receiptLineVerdict
                "/s"
                "registry register"
                "receipt: /s/receipt-1.json"
                "/s/receipt-1.json"
                `shouldSatisfy` isLeft
            receiptLineVerdict
                "/s"
                "registry register"
                "receipt: /s/singular/receipts/other.json"
                "/s/singular/receipts/other.json"
                `shouldSatisfy` isLeft
    it
        "at a terminal an application that names its own keys gets exactly those, in the order it names them: keys no Singular command uses, in a receipt that also holds Singular's keys"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let file = dir </> "demo.json"
            (code, shown, _) <-
                atATerminal
                    ( finishNaming
                        ["demo-key-b", "demo-key-a"]
                        nullTracer
                        "demo command"
                        (Just file)
                        (pure demoReceipt)
                    )
            code `shouldBe` ExitSuccess
            summaryVerdict
                "demo command"
                "success"
                [("demo-key-b", "two"), ("demo-key-a", "one")]
                (Just file)
                shown
                `shouldBe` Right ()
    it
        "control against a mutant of the application's keys: a formatter that ignores the keys passed and shows a built-in table is seen"
        $ do
            let header = "demo command success (3 ms)"
                wanted = [("demo-key-b", "two"), ("demo-key-a", "one")]
                screen ks = unlines ([header] <> ks <> ["receipt: /x/demo.json"])
                verdict =
                    summaryVerdict "demo command" "success" wanted (Just "/x/demo.json")
            verdict (screen ["demo-key-b: two", "demo-key-a: one"])
                `shouldBe` Right ()
            verdict
                ( screen
                    [ "stateToken: " <> sampleToken
                    , "booking-output: " <> bookingTransaction <> "#0"
                    ]
                )
                `shouldSatisfy` isLeft
            verdict (screen ["demo-key-a: one", "demo-key-b: two"])
                `shouldSatisfy` isLeft
            verdict (screen ["demo-key-b: two"]) `shouldSatisfy` isLeft
    it
        "the automatic receipt file is private to its owner under a permissive umask: mode 0600, in a directory of mode 0700"
        $ withSystemTempDirectory "finish"
        $ \dir ->
            withStateIn dir $
                withUmask 0o022 $ do
                    (code, _, _) <-
                        atATerminal
                            (finish nullTracer "registry create" Nothing (pure sample))
                    code `shouldBe` ExitSuccess
                    files <- receiptFilesIn dir
                    length files `shouldBe` 1
                    forM_ files $ \f -> do
                        status <- getFileStatus f
                        (fileMode status .&. 0o777) `shouldBe` 0o600
                    directory <- getFileStatus (dir </> "singular" </> "receipts")
                    (fileMode directory .&. 0o777) `shouldBe` 0o700
    it
        "a receipt that cannot be written, and a diagnostic that cannot be written either, leave the exit status the command's own"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let unwritable = dir </> "no-such-directory" </> "receipt.json"
            (code, out) <-
                captured
                    stdout
                    (dir </> "out")
                    ( withFailingStandardError
                        (finish nullTracer "registry create" (Just unwritable) (pure sample))
                    )
            code `shouldBe` ExitSuccess
            out `shouldBe` BL.toStrict (encodePretty sample <> "\n")
    it
        "at a terminal: a list is shown one item a line, each item's fields \
        \on its line, and the file keeps the receipt as it was"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let file = dir </> "fold.json"
                folded =
                    object
                        [ "key" .= ("454b" :: Text)
                        , "kind" .= ("registration" :: Text)
                        , "output" .= ("ab12#0" :: Text)
                        ]
                listed =
                    object
                        [ "command" .= ("fold" :: Text)
                        , "outcome" .= ("success" :: Text)
                        , "folded" .= [folded, folded]
                        , "skipped" .= ([] :: [Value])
                        , "reconciled" .= (["cd34", "ef56"] :: [Text])
                        ]
            (_, shown, _) <-
                atATerminal
                    ( finishNaming
                        ["folded", "skipped", "reconciled"]
                        nullTracer
                        "fold"
                        (Just file)
                        (pure listed)
                    )
            let item = "  key 454b  kind registration  output ab12#0"
            takeWhile (not . isInfixOf "receipt: ") (drop 1 (lines shown))
                `shouldBe` [ "folded:"
                           , item
                           , item
                           , "skipped: none"
                           , "reconciled:"
                           , "  cd34"
                           , "  ef56"
                           ]
            BS.readFile file
                `shouldReturn` BL.toStrict (encodePretty listed <> "\n")
    it
        "at a terminal: a line break or a terminal escape in a value or a \
        \field name is written out, the item stays one line and the file \
        \keeps the value"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let file = dir </> "fold.json"
                listed =
                    object
                        [ "command" .= ("fold" :: Text)
                        , "outcome" .= ("success" :: Text)
                        , "folded"
                            .= [ object
                                    [ "key" .= ("a\nb\r\ESC[2Jc\x9b\x2028" :: Text)
                                    , "na\tme" .= object ["é" .= ("\x7f" :: Text)]
                                    ]
                               ]
                        , "reconciled" .= ("one\ntwo" :: Text)
                        ]
            (_, shown, _) <-
                atATerminal
                    ( finishNaming
                        ["folded", "reconciled"]
                        nullTracer
                        "fold"
                        (Just file)
                        (pure listed)
                    )
            takeWhile (not . isInfixOf "receipt: ") (drop 1 (lines shown))
                `shouldBe` [ "folded:"
                           , "  key a\\nb\\r\\u001b[2Jc\\u009b\\u2028  "
                                <> "na\\tme {\"\195\169\":\"\\u007f\"}"
                           , "reconciled: one\\ntwo"
                           ]
            BS.readFile file
                `shouldReturn` BL.toStrict (encodePretty listed <> "\n")
    it
        "at a terminal with no trace option, a transaction the node accepted \
        \is one line as it is sent; a trace option or a pipe adds none"
        $ withSystemTempDirectory "sent"
        $ \dir -> do
            let submitted identity verdict =
                    TxSubmitted
                        "book"
                        identity
                        Nothing
                        Nothing
                        (TipSlot 7)
                        20
                        verdict
                        (Just 400000)
                events =
                    [ submitted "aa11" Accepted
                    , TxConfirmed "book" "aa11" 12300 Confirmed
                    , submitted "bb22" LedgerRefusedIt
                    ]
                narrated name terminal request = do
                    let path = dir </> name
                    withFile path WriteMode $ \handle ->
                        withTracing
                            (Just handle)
                            terminal
                            Nothing
                            request
                            (\tracer -> mapM_ (traceWith (txUnder tracer)) events)
                    BC.unpack <$> BS.readFile path
                line =
                    "transaction aa11 sent, fee 0.400000 ADA; waiting until it \
                    \is on the chain\n"
            narrated "plain" True noTraceRequest `shouldReturn` line
            narrated
                "level"
                True
                noTraceRequest{requestLevel = Just TraceWhat}
                `shouldReturn` ""
            narrated
                "sink"
                True
                noTraceRequest{requestSinks = [ToStderr]}
                >>= (`shouldSatisfy` (not . isInfixOf "waiting until"))
            narrated "piped" False noTraceRequest `shouldReturn` ""
    it "keeps a line break in what a person is told on its line" $
        withSystemTempDirectory "said" $ \dir -> do
            let file = dir </> "said"
            withFile file WriteMode $ \handle ->
                tellPerson
                    (Just handle)
                    True
                    noTraceRequest
                    (pure ["saved unsigned: /a\nb/bundle"])
            BS.readFile file
                `shouldReturn` "saved unsigned: /a\\nb/bundle\n"
    it "makes no line when there is no person to tell" $
        withSystemTempDirectory "finish" $ \dir -> do
            let file = dir </> "said"
            withFile file WriteMode $ \handle ->
                tellPerson
                    (Just handle)
                    False
                    noTraceRequest
                    (fail "the lines were made on a pipe")
            BS.readFile file `shouldReturn` ""
    it "a terminal that cannot be written to does not stop the command" $
        withSystemTempDirectory "sent" $ \dir -> do
            handle <- openFile (dir </> "closed") WriteMode
            hClose handle
            traceWith
                (txUnder (sentLines handle))
                ( TxSubmitted
                    "book"
                    "aa11"
                    Nothing
                    Nothing
                    (TipSlot 7)
                    20
                    Accepted
                    Nothing
                )
            tellPerson
                (Just handle)
                True
                noTraceRequest
                (pure ["fees 1.000000 ADA"])
    it "at a terminal: a refusal shows its reason" $
        withSystemTempDirectory "finish" $ \dir -> do
            (code, shown, _) <-
                atATerminal
                    ( finish
                        nullTracer
                        "registry create"
                        (Just (dir </> "r.json"))
                        (pure refused)
                    )
            code `shouldBe` ExitFailure 10
            lines shown
                `shouldSatisfy` any ("the blueprint cannot be read" `isInfixOf`)
            -- a summary, not the receipt: no line of it opens a JSON document
            lines shown `shouldSatisfy` notElem "{"
    it
        "control: not at a terminal the whole receipt is on standard output and in the file as it was at the base, byte for byte, and standard error stays empty"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            observed <- awayFromATerminal dir (pure ())
            baselineVerdict observed `shouldBe` Right ()
    it
        "control against a mutant: a line written to standard error is seen"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            observed <- awayFromATerminal dir (hPutStrLn stderr "a diagnostic")
            baselineVerdict observed `shouldSatisfy` isLeft
    it "control against a mutant: a change of standard output is seen" $
        withSystemTempDirectory "finish" $ \dir -> do
            observed <- awayFromATerminal dir (putStrLn "an extra line")
            baselineVerdict observed `shouldSatisfy` isLeft
    it
        "a receipt file that cannot be written does not change the outcome or the exit status, at a terminal and not, and is said in one line"
        $ withSystemTempDirectory "finish"
        $ \dir -> do
            let unwritable = dir </> "no-such-directory" </> "receipt.json"
            (tcode, shown, said) <-
                atATerminal
                    (finish nullTracer "registry create" (Just unwritable) (pure sample))
            tcode `shouldBe` ExitSuccess
            shown `shouldSatisfy` isInfixOf ("stateToken: " <> sampleToken)
            length (lines said) `shouldBe` 1
            said `shouldSatisfy` isInfixOf "receipt"
            ((ncode, out), said') <-
                captured
                    stderr
                    (dir </> "err")
                    ( captured
                        stdout
                        (dir </> "out")
                        (finish nullTracer "registry create" (Just unwritable) (pure sample))
                    )
            ncode `shouldBe` ExitSuccess
            out `shouldBe` BL.toStrict (encodePretty sample <> "\n")
            length (BC.lines said') `shouldBe` 1
            doesFileExist unwritable `shouldReturn` False
    describe
        "a command that did not succeed shows no result key as if it had created it"
        $ do
            let keys = ["booking-output", "deadline-ms"]
                planned =
                    [ ("booking-output", toJSON (T.pack (bookingTransaction <> "#0")))
                    , ("deadline-ms", toJSON ("1796672420900" :: T.Text))
                    ]
                shownBy value =
                    withSystemTempDirectory "finish" $ \dir ->
                        atATerminal
                            ( finishNaming
                                keys
                                nullTracer
                                "registry register"
                                (Just (dir </> "r.json"))
                                (pure value)
                            )
                namedIn shown =
                    [k | k <- keys, any ((T.unpack k <> ": ") `isPrefixOf`) (lines shown)]
            forM_ [LedgerRefusal, ClientRefusal, Partial, Timeout] $ \outcome ->
                it
                    ( "at a terminal, "
                        <> show outcome
                        <> " with the keys at the top of its receipt shows none of them"
                    )
                    $ do
                        (_, shown, _) <-
                            shownBy
                                ( receipt
                                    "registry register"
                                    outcome
                                    (("reason", toJSON ("refused" :: T.Text)) : planned)
                                )
                        namedIn shown `shouldBe` []
                        lines shown `shouldSatisfy` any ("reason: refused" `isInfixOf`)
            it
                "at a terminal, a refusal whose planned values sit under expected shows none of them"
                $ do
                    (_, shown, _) <-
                        shownBy
                            ( receipt
                                "registry register"
                                LedgerRefusal
                                [ ("reason", toJSON ("refused" :: T.Text))
                                ,
                                    ( "expected"
                                    , toJSON (KeyMap.fromList [(Key.fromText k, v) | (k, v) <- planned])
                                    )
                                ]
                            )
                    namedIn shown `shouldBe` []
            it "control: a success shows the same keys" $ do
                (_, shown, _) <- shownBy (receipt "registry register" Success planned)
                namedIn shown `shouldBe` keys

    describe "a wait that gave up ends as a receipt" $ do
        forM_ [("finish", False), ("finishNaming", True)] $ \(entry, naming) ->
            forM_ waits $ \(label, failure, said) ->
                it
                    ( entry
                        <> ", "
                        <> label
                        <> ": a timeout receipt with its reason in plain words, exit 13, no exception"
                    )
                    $ withSystemTempDirectory "finish"
                    $ \dir -> do
                        observed <- awayFromATerminalFor naming dir (throwIO failure)
                        waitVerdict said observed `shouldBe` Right ()
        forM_ (zip waits waitSentences) $
            \((label, failure, _), (stage, sentence)) ->
                it ("is what waitEnding says of " <> label) $
                    withSystemTempDirectory "wait" $
                        \dir -> do
                            (code, out, _, _) <-
                                awayFromATerminalFor True dir (throwIO failure)
                            let CommandFailure outcome why fields = waitEnding failure
                            why `shouldBe` sentence
                            outcome `shouldBe` Timeout
                            code `shouldBe` ExitFailure 13
                            code `shouldBe` exitCodeOf outcome
                            map fst fields
                                `shouldBe` [ "transaction"
                                           , "stage"
                                           , "waited-seconds"
                                           , "bound-seconds"
                                           ]
                            lookup "stage" fields `shouldBe` Just (toJSON stage)
                            out
                                `shouldBe` BL.toStrict
                                    ( encodePretty
                                        ( receipt
                                            "registry register"
                                            outcome
                                            (("reason", toJSON (T.pack why)) : fields)
                                        )
                                        <> "\n"
                                    )
        it
            "at a terminal: the summary names the outcome and the reason, and no backtrace"
            $ withSystemTempDirectory "finish"
            $ \dir -> do
                (code, shown, said) <-
                    atATerminal
                        ( finish
                            nullTracer
                            "registry register"
                            (Just (dir </> "r.json"))
                            (throwIO (gaveUp (Just 1796698977000)))
                        )
                code `shouldBe` ExitFailure 13
                lines shown
                    `shouldSatisfy` any ("registry register timeout (" `isPrefixOf`)
                lines shown
                    `shouldSatisfy` any (\l -> "reason: " `isPrefixOf` l && thatTransaction `isInfixOf` l)
                (shown <> said) `shouldSatisfy` (not . isInfixOf "HasCallStack")
        it
            "control against mutants: a receipt of another outcome, a reason that claims too much or too little, a backtrace, or another exit is seen"
            $ withSystemTempDirectory "finish"
            $ \dir -> do
                observed@(_, out, _, _) <-
                    awayFromATerminalFor False dir (throwIO (gaveUp (Just 1796698977000)))
                let said = case [s | (_, _, s) <- waits] of
                        s : _ -> s
                        [] -> error "no wait"
                waitVerdict said observed `shouldBe` Right ()
                let swap from to = BC.pack . replaceAll from to . BC.unpack
                    (code, _, err, written) = observed
                waitVerdict
                    said
                    (code, swap "\"timeout\"" "\"client-refusal\"" out, err, written)
                    `shouldSatisfy` isLeft
                waitVerdict
                    said
                    ( code
                    , swap "nothing was spent" "something was spent" out
                    , err
                    , written
                    )
                    `shouldSatisfy` isLeft
                waitVerdict
                    said
                    (code, swap "run the command again" "" out, err, written)
                    `shouldSatisfy` isLeft
                waitVerdict
                    said
                    (code, out, err <> "HasCallStack backtrace:", written)
                    `shouldSatisfy` isLeft
                waitVerdict said (ExitFailure 10, out, err, written)
                    `shouldSatisfy` isLeft
        it
            "a wait that did not see the end of its window does not claim that nothing was spent"
            $ withSystemTempDirectory "finish"
            $ \dir -> do
                (_, out, _, _) <-
                    awayFromATerminalFor False dir (throwIO (gaveUp Nothing))
                BC.unpack out `shouldSatisfy` not . isInfixOf "nothing was spent"
                BC.unpack out `shouldSatisfy` isInfixOf "it may still land"

-- ---------------------------------------------------------
-- The waits that gave up
-- ---------------------------------------------------------

-- | The transaction every wait below was on.
thatTransaction :: String
thatTransaction =
    takeWhile
        (/= ' ')
        ( drop
            (length ("the session confirmation wait for transaction " :: String))
            (show (gaveUp Nothing))
        )

-- | A confirmation wait that gave up after 122 s against its 122 s bound, its window closed at the given time or not seen to close.
gaveUp :: Maybe Integer -> WaitFailure
gaveUp =
    WaitFailure
        SessionConfirmationWait
        (txIdTx (signedTx signedTransaction))
        122.0
        122

-- | The waits that end a command, with a phrase of the plain-words reason each must carry.
waits :: [(String, WaitFailure, String)]
waits =
    [
        ( "a window seen to close"
        , gaveUp (Just 1796698977000)
        , "no block took it before its validity window closed"
        )
    ,
        ( "a window not seen to close"
        , gaveUp Nothing
        , "it may still land"
        )
    ,
        ( "a closed window that left the outcome unknown"
        , (gaveUp Nothing){waitStage = UndecidedConfirmationWait}
        , "it may be on the chain"
        )
    ,
        ( "a submission without an answer"
        , WaitFailure
            SubmissionWait
            (txIdTx (signedTx signedTransaction))
            300.0
            300
            Nothing
        , "may or may not have been accepted"
        )
    ,
        ( "an output that never reached the indexer"
        , WaitFailure
            IndexedConfirmationWait
            (txIdTx (signedTx signedTransaction))
            30.0
            30
            Nothing
        , "did not reach the indexer"
        )
    ]

{- | The stage and the whole sentence of each wait of 'waits', in its order,
written here: a change made alike to the receipt and to what is exported is
seen.
-}
waitSentences :: [(String, String)]
waitSentences =
    [
        ( "session-confirmation"
        , "transaction "
            <> thatTransaction
            <> " was accepted by the node, and no block took it before its validity window closed; it is not on the chain and nothing was spent by it: run the command again; a transaction of the same command that landed earlier stays landed"
        )
    ,
        ( "session-confirmation"
        , "transaction "
            <> thatTransaction
            <> " was accepted by the node; after 122 s the chain showed neither it nor the end of its validity window, so it may still land: look for it on the chain before running the command again"
        )
    ,
        ( "session-confirmation"
        , "transaction "
            <> thatTransaction
            <> " was accepted by the node and its validity window has closed, but the chain did not show whether a block took it, so it may be on the chain: look for it on the chain before running the command again"
        )
    ,
        ( "submission"
        , "the node gave no answer for transaction "
            <> thatTransaction
            <> " within 300 s; it may or may not have been accepted: look for it on the chain before running the command again"
        )
    ,
        ( "indexed-confirmation"
        , "the node accepted transaction "
            <> thatTransaction
            <> ", but its first output did not reach the indexer within 30 s: look for it on the chain before running the command again"
        )
    ]

replaceAll :: String -> String -> String -> String
replaceAll from to = go
  where
    go [] = []
    go s@(c : rest)
        | from `isPrefixOf` s = to <> go (drop (length from) s)
        | otherwise = c : go rest

{- | What a wait that gave up must leave: a receipt of outcome timeout on standard output and in the file, the transaction named, the plain phrase of its reason, exit 13, and
standard error holding no exception or backtrace. A window seen to close says that nothing was spent and to run the command again; one not seen to close says the
transaction may still land and to look before running again, and never that nothing was spent.
-}
waitVerdict
    :: String
    -> (ExitCode, ByteString, ByteString, ByteString)
    -> Either String ()
waitVerdict phrase (code, out, err, written)
    | code /= ExitFailure 13 = Left ("the exit is " <> show code)
    | "\"outcome\": \"timeout\"" `notInfixOf` shown =
        Left "the receipt does not say timeout"
    | thatTransaction `notInfixOf` shown =
        Left "the receipt does not name the transaction"
    | phrase `notInfixOf` shown = Left ("the reason lacks: " <> phrase)
    | closed && "nothing was spent" `notInfixOf` shown =
        Left "a closed window does not say nothing was spent"
    | closed && "run the command again" `notInfixOf` shown =
        Left "a closed window does not say to run the command again"
    | not closed && "nothing was spent" `isInfixOf` shown =
        Left "an open window claims that nothing was spent"
    | not closed && "before running the command again" `notInfixOf` shown =
        Left "no advice to look before running again"
    | written /= out =
        Left "the receipt file is not the receipt on standard output"
    | any
        (`isInfixOf` BC.unpack err)
        ["HasCallStack", "Uncaught", "backtrace"] =
        Left "an exception reached standard error"
    | otherwise = Right ()
  where
    shown = BC.unpack out
    closed =
        "no block took it before its validity window closed" `isInfixOf` shown
    notInfixOf a b = not (a `isInfixOf` b)

-- | One finish, through the entry asked for, of an action, with standard output not a terminal: exit, standard output, standard error and the file asked for.
awayFromATerminalFor
    :: Bool
    -> FilePath
    -> IO Value
    -> IO (ExitCode, ByteString, ByteString, ByteString)
awayFromATerminalFor naming dir action = do
    let file = dir </> "receipt.json"
        end
            | naming =
                finishNaming [] nullTracer "registry register" (Just file) action
            | otherwise = finish nullTracer "registry register" (Just file) action
    ((code, err), out) <-
        captured stdout (dir </> "stdout") $
            captured stderr (dir </> "stderr") end
    written <- BS.readFile file
    pure (code, out, err, written)

-- ---------------------------------------------------------
-- The receipts
-- ---------------------------------------------------------

sampleToken :: String
sampleToken =
    "7d80a4f24efd11171d8cbba9ad46cff79b444bd1316430bc00f0d57f.cd8de8a0152459f77c785699e8e8213c99315f17532afadf44669185d8814deb"

-- | A creation's receipt: the value the person must keep among lists they need not read.
sample :: Value
sample =
    receipt
        "registry create"
        Success
        [ ("reconciled", toJSON ([] :: [Int]))
        ,
            ( "transactions"
            , toJSON [T.pack (replicate 64 c) | c <- "0123456789abcdef"]
            )
        ,
            ( "steps"
            , toJSON [T.pack ("publish-" <> show n) | n <- [1 .. 9 :: Int]]
            )
        , ("stateToken", toJSON (T.pack sampleToken))
        ]

refused :: Value
refused =
    receipt
        "registry create"
        ClientRefusal
        [("reason", toJSON ("the blueprint cannot be read" :: T.Text))]

-- ---------------------------------------------------------
-- Standard output, a terminal or not
-- ---------------------------------------------------------

{- | An action with standard output a pseudo-terminal: its result, what the terminal showed (carriage returns removed) and what it wrote to standard error. The terminal test
of the command is on the process's own standard output, so it is the process's descriptor that is made a terminal for the length of the action.
-}
atATerminal :: IO ExitCode -> IO (ExitCode, String, String)
atATerminal action = withSystemTempDirectory "terminal" $ \dir -> do
    (master, slave) <- openPseudoTerminal
    masterHandle <- fdToHandle master
    hFlush stdout
    saved <- dup stdOutput
    (code, said) <-
        (dupTo slave stdOutput >> captured stderr (dir </> "stderr") action)
            `finally` ( hFlush stdout
                            >> dupTo saved stdOutput
                            >> closeFd saved
                            >> closeFd slave
                      )
    shown <- drain masterHandle
    pure (code, filter (/= '\r') (BC.unpack shown), BC.unpack said)

-- | What is left to read of a terminal's master side once the slave is closed.
drain :: Handle -> IO ByteString
drain handle = go []
  where
    go acc =
        try (BS.hGetSome handle 4096) >>= \case
            Right bytes | not (BS.null bytes) -> go (bytes : acc)
            Left (_ :: IOException) -> pure (BS.concat (reverse acc))
            Right _ -> pure (BS.concat (reverse acc))

-- | What an action wrote to a handle of the process, held in a file while it runs.
captured :: Handle -> FilePath -> IO a -> IO (a, ByteString)
captured handle path action = do
    hFlush handle
    saved <- hDuplicate handle
    a <-
        withFile path WriteMode (\file -> hDuplicateTo file handle >> action)
            `finally` (hFlush handle >> hDuplicateTo saved handle >> hClose saved)
    (,) a <$> BS.readFile path

-- | The default state root of the run, in a directory of the test's own.
withStateIn :: FilePath -> IO a -> IO a
withStateIn dir action = do
    previous <- lookupEnv "XDG_STATE_HOME"
    setEnv "XDG_STATE_HOME" dir
    action
        `finally` maybe (unsetEnv "XDG_STATE_HOME") (setEnv "XDG_STATE_HOME") previous

-- | The receipt files a run left under a state directory.
receiptFilesIn :: FilePath -> IO [FilePath]
receiptFilesIn dir = do
    names <- listDirectory (dir </> "singular" </> "receipts")
    pure
        [ dir </> "singular" </> "receipts" </> n
        | n <- names
        , not ("." `isPrefixOf` n)
        ]

-- | One finish of the sample receipt with standard output not a terminal: its exit, standard output, standard error and the file asked for; the action given runs inside the capture.
awayFromATerminal
    :: FilePath -> IO () -> IO (ExitCode, ByteString, ByteString, ByteString)
awayFromATerminal dir prelude = do
    let file = dir </> "receipt.json"
    (((code, written), err), out) <-
        captured stdout (dir </> "stdout") $
            captured stderr (dir </> "stderr") $ do
                prelude
                c <- finish nullTracer "registry create" (Just file) (pure sample)
                bytes <- BS.readFile file
                pure (c, bytes)
    pure (code, out, err, written)

{- | What a finish of the sample receipt printed, wrote and exited with at the base commit, recorded once from that tree by this harness: the whole receipt on standard output
and in the file, nothing on standard error.
-}
baselineVerdict
    :: (ExitCode, ByteString, ByteString, ByteString) -> Either String ()
baselineVerdict (code, out, err, written)
    | code /= ExitSuccess = Left ("the exit is " <> show code)
    | out /= baselineStdout =
        Left "standard output is not what the base printed"
    | written /= baselineStdout =
        Left "the receipt file is not what the base wrote"
    | err /= BS.empty =
        Left "standard error is not empty, as it was at the base"
    | otherwise = Right ()

baselineStdout :: ByteString
baselineStdout =
    BC.unlines
        [ "{"
        , "    \"command\": \"registry create\","
        , "    \"outcome\": \"success\","
        , "    \"reconciled\": [],"
        , "    \"stateToken\": \"7d80a4f24efd11171d8cbba9ad46cff79b444bd1316430bc00f0d57f.cd8de8a0152459f77c785699e8e8213c99315f17532afadf44669185d8814deb\","
        , "    \"steps\": ["
        , "        \"publish-1\","
        , "        \"publish-2\","
        , "        \"publish-3\","
        , "        \"publish-4\","
        , "        \"publish-5\","
        , "        \"publish-6\","
        , "        \"publish-7\","
        , "        \"publish-8\","
        , "        \"publish-9\""
        , "    ],"
        , "    \"transactions\": ["
        , "        \"0000000000000000000000000000000000000000000000000000000000000000\","
        , "        \"1111111111111111111111111111111111111111111111111111111111111111\","
        , "        \"2222222222222222222222222222222222222222222222222222222222222222\","
        , "        \"3333333333333333333333333333333333333333333333333333333333333333\","
        , "        \"4444444444444444444444444444444444444444444444444444444444444444\","
        , "        \"5555555555555555555555555555555555555555555555555555555555555555\","
        , "        \"6666666666666666666666666666666666666666666666666666666666666666\","
        , "        \"7777777777777777777777777777777777777777777777777777777777777777\","
        , "        \"8888888888888888888888888888888888888888888888888888888888888888\","
        , "        \"9999999999999999999999999999999999999999999999999999999999999999\","
        , "        \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\","
        , "        \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\","
        , "        \"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc\","
        , "        \"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd\","
        , "        \"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee\","
        , "        \"ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff\""
        , "    ]"
        , "}"
        ]

-- ---------------------------------------------------------
-- What the summary must be, as a verdict a mutant can fail
-- ---------------------------------------------------------

-- | A booking's receipt: the keys a person keeps, among lists they need not read, and no state token.
booking :: Value
booking =
    receipt
        "registry register"
        Success
        [ ("booking-fee", toJSON ("2485074" :: T.Text))
        , ("bundle", toJSON [T.pack (replicate 64 c) | c <- "0123456789abcdef"])
        , ("deadline-ms", toJSON ("1796672420900" :: T.Text))
        , ("booking-transaction", toJSON (T.pack bookingTransaction))
        , ("booking-output", toJSON (T.pack (bookingTransaction <> "#0")))
        ]

bookingTransaction :: String
bookingTransaction = "6f7f75b6fa5fe51d93499788d7baaff52a1c21a7339acd38ad6b3ce0bebfb97f"

-- | The keys of a booking's summary, in the order the command names them.
bookingKeys :: [(String, String)]
bookingKeys =
    [ ("booking-output", bookingTransaction <> "#0")
    , ("booking-transaction", bookingTransaction)
    , ("deadline-ms", "1796672420900")
    ]

{- | What a summary must be: first the command, its outcome and the time it took (in milliseconds or in seconds), then exactly the named results the receipt has, in the order the
command names them, and the line naming the receipt file when one is expected.
-}
summaryVerdict
    :: String
    -> String
    -> [(String, String)]
    -> Maybe FilePath
    -> String
    -> Either String ()
summaryVerdict command outcome keys file shown = case lines shown of
    [] -> Left "nothing was shown"
    header : rest
        | not (timedHeader header) ->
            Left
                ( "the first line is not the command, its outcome and its time: "
                    <> header
                )
        | resultLines /= [k <> ": " <> v | (k, v) <- keys] ->
            Left ("the results shown are " <> show resultLines)
        | otherwise -> case (file, receiptLines) of
            (Just f, [l]) | l == "receipt: " <> f -> Right ()
            (Just f, _) ->
                Left
                    ( "the line naming "
                        <> f
                        <> " is missing or names another file: "
                        <> show receiptLines
                    )
            (Nothing, [_]) -> Right ()
            (Nothing, _) -> Left "the line naming the receipt file is missing"
      where
        receiptLines = [l | l <- rest, "receipt: " `isPrefixOf` l]
        resultLines =
            [ l
            | l <- rest
            , not ("receipt: " `isPrefixOf` l)
            , not ("reason: " `isPrefixOf` l)
            ]
  where
    prefix = command <> " " <> outcome <> " ("
    timedHeader header =
        prefix `isPrefixOf` header
            && any (`isSuffixOf` header) [" ms)", " s)"]
            && let amount = takeWhile (/= ' ') (drop (length prefix) header)
               in  not (null amount) && all (`elem` ("0123456789." :: String)) amount

-- | The automatic receipt file: under the state directory, in its directory of receipts, named for the command and the instant, and named on the summary's line.
receiptLineVerdict
    :: FilePath -> String -> String -> FilePath -> Either String ()
receiptLineVerdict dir command shown file
    | takeDirectory file /= dir </> "singular" </> "receipts" =
        Left
            ("the receipt is not in the state directory's receipts: " <> file)
    | not (nameOk (takeFileName file)) =
        Left
            ( "the receipt's name is not the command and an instant: "
                <> takeFileName file
            )
    | ("receipt: " <> file) `notElem` lines shown =
        Left "the summary does not name the file"
    | otherwise = Right ()
  where
    stem = map (\c -> if c == ' ' then '-' else c) command <> "-"
    nameOk name = stem `isPrefixOf` name && instantOk (drop (length stem) name)
    instantOk s = case span isDigit s of
        (day, 'T' : r) | length day == 8 -> case span isDigit r of
            (time, rest) | length time == 6 -> case rest of
                "Z.json" -> True
                '.' : f ->
                    let (fraction, end) = span isDigit f
                    in  not (null fraction) && end == "Z.json"
                _ -> False
            _ -> False
        _ -> False

-- | A receipt of an application's own: two keys no Singular command uses, among keys Singular's commands do.
demoReceipt :: Value
demoReceipt =
    receipt
        "demo command"
        Success
        [ ("demo-key-a", toJSON ("one" :: T.Text))
        , ("stateToken", toJSON (T.pack sampleToken))
        , ("demo-key-b", toJSON ("two" :: T.Text))
        , ("booking-output", toJSON (T.pack (bookingTransaction <> "#0")))
        ]

-- | An action under a file creation mask, restored after it.
withUmask :: FileMode -> IO a -> IO a
withUmask mask action = do
    previous <- setFileCreationMask mask
    action `finally` setFileCreationMask previous

-- | An action whose standard error cannot be written to: its handle is closed for the length of the action, so every write to it fails.
withFailingStandardError :: IO a -> IO a
withFailingStandardError action = do
    hFlush stderr
    saved <- hDuplicate stderr
    hClose stderr
    action `finally` (hDuplicateTo saved stderr >> hClose saved)
