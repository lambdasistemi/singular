{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RecordWildCards #-}

{- |
Module      : Singular.Application.OpenDatum.ParserCorpusSpec
Description : Every command line in use gives the same parse result as before
License     : Apache-2.0

The corpus is the command lines the Demo 1 journeys, the Demo 1 guide and the
documentation use, then every flag the shared group owns appended to each
command's valid line, each required flag removed in turn, bad values, every
mixture of signer flags, and the structural cases (unknown flag, missing
value, extra words, repeated flags, flags in front of the command words,
removed settings). Each line carries the parse result recorded from the
parser that read command lines by hand; the parser reading them now must give
the same result. A line whose result is allowed to differ carries the new
result in an @after@ field, and the difference is listed in the pull
request.

A result is the parse outcome as the user meets it: the command or the
refusal, with the refusal's own text. Help is one outcome whichever command's
help it is, because the help text itself is pinned by the help snapshots.

Set @CLI_CORPUS_RECORD=FILE@ to write the corpus with freshly parsed results
to FILE instead of comparing.
-}
module Singular.Application.OpenDatum.ParserCorpusSpec (spec) where

import Cardano.Ledger.BaseTypes (Network (Testnet))
import Crypto.Hash (Digest, SHA256, hash)
import Data.Aeson (Value (..), object, (.=))
import Data.Aeson qualified as Aeson (decodeStrict, encode)
import Data.Aeson.Key qualified as Key (fromString, toString)
import Data.Aeson.KeyMap qualified as KeyMap (lookup, toList)
import Data.ByteString qualified as BS
    ( readFile
    , replicate
    , writeFile
    )
import Data.ByteString.Char8 qualified as BC (intercalate, pack)
import Data.ByteString.Lazy.Char8 qualified as LBC (unpack)
import Data.Either (isLeft)
import Data.Foldable (toList)
import Data.Function (on)
import Data.List (isInfixOf, nub, nubBy, sort)
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Text qualified as T (unpack)
import Singular.Application.OpenDatum.Command
    ( CLIError
    , OpenDatumCommand (..)
    , parseOpenDatumCommand
    , parseOpenDatumInvocation
    , renderCLIError
    )
import Singular.CLI.Options (Accepted (..), readLine)
import Singular.CLI.Trace (TraceRequest)
import Singular.Registry.TxBuilder.Internal
    ( addrFromKeyHashBytes
    )
import Singular.Registry.Wallet (bech32Address)
import System.Environment (lookupEnv)
import Test.Hspec
    ( Spec
    , describe
    , expectationFailure
    , it
    , pendingWith
    , shouldBe
    , shouldSatisfy
    )

-- | Where the committed corpus lives, relative to the package.
corpusFile :: FilePath
corpusFile = "test/fixtures/cli-corpus/open-datum.json"

spec :: Spec
spec = describe "the command lines in use" $ do
    it "keep the parse results recorded before the parser changed" $ do
        recording <- lookupEnv "CLI_CORPUS_RECORD"
        entries <- readCorpus corpusFile
        case recording of
            Just out -> do
                BS.writeFile out $
                    "[\n"
                        <> BC.intercalate
                            ",\n"
                            [ BC.pack
                                ( LBC.unpack
                                    ( Aeson.encode
                                        (withResult (fst (outcome entry)) entry)
                                    )
                                )
                            | entry <- entries
                            ]
                        <> "\n]\n"
                pendingWith
                    ("recorded " <> show (length entries) <> " lines to " <> out)
            Nothing -> do
                let mismatches =
                        [ (entry, expected, got, detail)
                        | entry <- entries
                        , let expected = expectedResult entry
                        , let (got, detail) = outcome entry
                        , expected /= got
                        ]
                case mismatches of
                    [] -> pure ()
                    _ ->
                        expectationFailure . unlines $
                            [ show (length mismatches)
                                <> " of "
                                <> show (length entries)
                                <> " command lines changed their result; the first:"
                            ]
                                <> concat
                                    [ [ "  " <> show (entryArgs e)
                                      , "    was: " <> expected
                                      , "    now: " <> got
                                      , "    in full: " <> detail
                                      ]
                                    | (e, expected, got, detail) <- take 8 mismatches
                                    ]
    it "reach every command, accepted and refused" $ do
        entries <- readCorpus corpusFile
        let accepted = nub (sort (mapMaybe acceptedKind entries))
        accepted
            `shouldBe` sort
                [ "OpenHelp"
                , "OpenInspect"
                , "OpenContinue"
                , "OpenHoldingUpdate"
                , "OpenHoldingTerminate"
                , "OpenRegistrationBook"
                , "OpenRegistrationCleanup"
                , "OpenRegistrationReclaim"
                , "OpenStateCreate"
                , "OpenStateFold"
                ]
        length entries `shouldSatisfy` (> 1500)
        length [() | e <- entries, "refused" `isPrefix` expectedResult e]
            `shouldSatisfy` (> 500)
    it "show no part of a provider address placed anywhere in them" $ do
        entries <- readCorpus corpusFile
        let leaks =
                [ (accepted, name, unwords line)
                | entry <- acceptedShapes entries
                , address <- markedAddresses
                , (name, line) <- placed address (entryArgs entry)
                , (accepted, shown) <- shownResults entry line
                , any (`isInfixOf` shown) marks
                ]
        -- no refusal repeats a part of it, wherever it stood
        take 8 [line | (False, _, line) <- leaks] `shouldBe` []
        -- an accepted command keeps what was typed as the value of another
        -- setting, as that setting, and nothing else
        sort (nub [name | (True, name, _) <- leaks])
            `shouldBe` sort keptAsTyped
    it "show the value of the address flag only when it is an address" $ do
        entries <- readCorpus corpusFile
        let given =
                [ (entry, line)
                | entry <- acceptedShapes entries
                , value <- unreadValues
                , line <- asAddressValue value (entryArgs entry)
                ]
        -- every line has a flat reading to show
        take 8 [unwords line | (_, line) <- given, isLeft (flatReading line)]
            `shouldBe` []
        take
            8
            [ unwords line
            | (entry, line) <- given
            , shown <-
                show (flatReading line)
                    : map snd (shownResults entry line)
            , any (`isInfixOf` shown) marks
            ]
            `shouldBe` []
  where
    isPrefix p s = take (length p) s == p
    -- the line read flat, its own flags taken as what they are followed by
    flatReading line =
        let valuedHere =
                nub $
                    "--koios-url"
                        : [ takeWhile (/= '=') flag
                          | (flag@('-' : '-' : _), next) <- zip line (drop 1 line)
                          , take 2 next /= "--" || '=' `elem` flag
                          ]
            switches =
                [ flag
                | flag@('-' : '-' : _) <- line
                , takeWhile (/= '=') flag `notElem` valuedHere
                ]
        in  readLine (Accepted valuedHere [] switches) line
    acceptedKind entry = case parseEntry entry of
        Right (OpenHelp{}, _) -> Just "OpenHelp"
        Right (command, _) -> Just (takeWhile (/= ' ') (show command))
        Left _ -> Nothing
    shownResults entry line =
        [ readResult (parseOpenDatumInvocation (entryEnv entry) line)
        , readResult (parseOpenDatumCommand line)
        ]
    readResult result =
        ( either (const False) (const True) result
        , show result <> either renderCLIError (const "") result
        )

{- | Values of the address setting that are no address, with a mark in each part
that could be a secret.
-}
unreadValues :: [String]
unreadValues =
    [ "host.invalid/api?t=TOKENMARK#FRAGMARK"
    , "USERMARK:PASSMARK.host.invalid"
    , "TOKENMARK"
    ]

{- | The line with a value given to the address setting: after it, before it,
and in place of the value it holds, in both spellings.
-}
asAddressValue :: String -> [String] -> [[String]]
asAddressValue value line =
    concat
        [ [line <> spelling, spelling <> line]
            <> [ front <> spelling <> drop (width flag) rest
               | i <- [0 .. length line - 1]
               , (front, rest@(flag : _)) <- [splitAt i line]
               , takeWhile (/= '=') flag == "--koios-url"
               ]
        | spelling <-
            [["--koios-url", value], ["--koios-url=" <> value]]
        ]
  where
    width flag = if '=' `elem` flag then 1 else 2

{- | The paths, the file operand and the bundle hash an accepted command holds
as they were typed.
-}
keptAsTyped :: [String]
keptAsTyped =
    [ "--blueprint"
    , "--bundle"
    , "--koios-token-file"
    , "--network-time"
    , "--payload"
    , "--receipt"
    , "--signing-key"
    , "--signing-key-vault"
    , "--state-dir"
    , "--trace-to"
    , "operand"
    ]

{- | The accepted lines, one for each arrangement of command words and flags:
the values they were recorded with do not matter to where a word is placed.
-}
acceptedShapes :: [Entry] -> [Entry]
acceptedShapes entries =
    nubBy
        ((==) `on` shape)
        [e | e <- entries, take 8 (expectedResult e) == "accepted"]
  where
    shape e = (map fst (entryEnv e), dropValues (entryArgs e))
    dropValues = \case
        flag@('-' : '-' : _) : rest
            | '=' `elem` flag ->
                takeWhile (/= '=') flag : dropValues rest
            | value : others <- rest
            , take 2 value /= "--" ->
                flag : dropValues others
        word : rest -> word : dropValues rest
        [] -> []

{- | Provider addresses with a mark in their secret parts: one that reads as
an address, and two that do not, one of them with a single slash.
-}
markedAddresses :: [String]
markedAddresses =
    [ "http://USERMARK:PASSMARK@host.invalid/api?t=TOKENMARK#FRAGMARK"
    , "htp//USERMARK:PASSMARK@host?t=TOKENMARK#FRAGMARK"
    , "HTTPS:/host.invalid?token=TOKENMARK#FRAGMARK"
    ]

marks :: [String]
marks = ["USERMARK", "PASSMARK", "TOKENMARK", "FRAGMARK"]

{- | Every way of placing @word@ in a command line: before each word and at
the end, in place of each word, written as a flag, and joined to the word it
replaces. Each is named by the setting it was given as: the flag in front of
it, or the flag it is written with, or none.
-}
placed :: String -> [String] -> [(String, [String])]
placed word line =
    [ (setting front put, front <> (put : rest))
    | i <- [0 .. length line]
    , let (front, back) = splitAt i line
    , (put, rest) <-
        [(word, back), ("--" <> word, back)]
            <> [ choice
               | old : others <- [back]
               , choice <- [(word, others), (old <> "=" <> word, others)]
               ]
    ]
  where
    setting front put
        | flag@('-' : '-' : _) : _ <- reverse front
        , '=' `notElem` flag =
            flag
        | take 2 put == "--"
        , (flag, '=' : _) <- break (== '=') put =
            flag
        | otherwise = "operand"

-- | One recorded command line.
data Entry = Entry
    { entryEnv :: [(String, String)]
    , entryArgs :: [String]
    , entryRecorded :: Maybe String
    , entryAfter :: Maybe String
    }

withResult :: String -> Entry -> Value
withResult result Entry{..} =
    object $
        [ "args" .= entryArgs
        , "result" .= result
        ]
            <> [ "env" .= object [Key.fromString k .= v | (k, v) <- entryEnv]
               | not (null entryEnv)
               ]
            <> maybe [] (\a -> ["after" .= a]) entryAfter

expectedResult :: Entry -> String
expectedResult entry = case entryAfter entry of
    Just changed -> changed
    Nothing -> fromMaybe "" (entryRecorded entry)

{- | What a line gives, as pinned: a refusal in full, help as one outcome, an
accepted command by its name and the digest of everything it carries. The
second component is the full account, printed when a pinned result changes.
-}
outcome :: Entry -> (String, String)
outcome entry = case parseEntry entry of
    Left err ->
        let line = "refused: " <> show err <> " | " <> renderCLIError err
        in  (line, line)
    Right (OpenHelp{}, _) -> ("help", "help")
    Right (command, request) ->
        let full = show command <> " " <> show request
            digest = hash (BC.pack full) :: Digest SHA256
        in  ( "accepted "
                <> takeWhile (/= ' ') (show command)
                <> " sha256:"
                <> take 32 (show digest)
            , "accepted: " <> full
            )

parseEntry
    :: Entry -> Either CLIError (OpenDatumCommand, TraceRequest)
parseEntry entry = parseOpenDatumInvocation (entryEnv entry) (entryArgs entry)

-- | Read a corpus file, putting the run-time spellings in place of the placeholders.
readCorpus :: FilePath -> IO [Entry]
readCorpus path = do
    contents <- BS.readFile path
    case Aeson.decodeStrict contents of
        Just values -> pure [entry | v <- values, Just entry <- [decodeEntry v]]
        Nothing -> fail ("not a JSON array of command lines: " <> path)
  where
    decodeEntry value = do
        Object o <- Just value
        args <- strings =<< KeyMap.lookup "args" o
        let env = case KeyMap.lookup "env" o of
                Just (Object e) ->
                    [ (Key.toString k, T.unpack t)
                    | (k, String t) <- KeyMap.toList e
                    ]
                _ -> []
            text key = case KeyMap.lookup key o of
                Just (String t) -> Just (T.unpack t)
                _ -> Nothing
        Just
            Entry
                { entryEnv = [(k, spell v) | (k, v) <- env]
                , entryArgs = map spell args
                , entryRecorded = text "result"
                , entryAfter = text "after"
                }
    strings = \case
        Array vs ->
            traverse
                (\case String t -> Just (T.unpack t); _ -> Nothing)
                (toList vs)
        _ -> Nothing
    spell s
        | s == "@ADDRESS@" = anAddress
        | otherwise = s

-- | A bech32 payment-key address, produced from a key hash, never typed.
anAddress :: String
anAddress = bech32Address (addrFromKeyHashBytes Testnet (BS.replicate 28 0x5a))
