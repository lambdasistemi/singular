{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.SessionSites
Description : Where Haskell sources set the exact read of a ledger session
License     : Apache-2.0

A wrapper that rewrites the @outputs@ field of a session by a record update
leaves every other field pointing at the session it wrapped. This module
discovers every place in a set of sources that sets a field named @outputs@
of the ledger-provider session record, so a suite can require each to be
classified, instead of relying on a list somebody keeps.

The scan reads source text, so it is a lead and never evidence by itself:
what it names is classified by a reviewer and exercised by behavioural
tests elsewhere. It is exact about three things only, each checked by the
controls in "Singular.Registry.SessionSitesSpec": comments and string
literals never match; the field of another record never matches; and a
record update is told from a construction.
-}
module Singular.Registry.SessionSites
    ( Kind (..)
    , outputSites
    , packageDirectories
    , unscannedPackages
    ) where

import Data.Char (isAlphaNum, isLower, isSpace, isUpper)
import Data.List (isPrefixOf, nub, sort, sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import System.FilePath (takeDirectory, takeExtension)

-- | How a record sets its fields: from nothing, or from another record.
data Kind = Construction | Update
    deriving stock (Eq, Ord, Show)

{- | Every site setting the session's @outputs@ field, with the number of
such sites for each file, enclosing top-level binding and kind.
-}
outputSites :: [(FilePath, Text)] -> Map (FilePath, Text, Kind) Int
outputSites sources =
    Map.fromListWith
        (+)
        [ ((path, binding, kind), 1)
        | (path, source) <- sources
        , (binding, kind) <- sitesOf source
        ]

sitesOf :: Text -> [(Text, Kind)]
sitesOf source =
    [ (bindingAt scrubbed position, kindAt scrubbed position)
    | position <- fieldPositions
    ]
  where
    scrubbed = scrub source
    qualifiers = providerQualifiers scrubbed
    fieldPositions =
        [ position
        | position <- wordPositions "outputs" scrubbed
        , assignedField scrubbed position
        , belongsToSession qualifiers scrubbed position
        ]

-- ---------------------------------------------------------------------
-- Comments and literals leave no text behind
-- ---------------------------------------------------------------------

{- | The source with comments, string literals and character literals
replaced by spaces, newlines kept, so every offset and line is unchanged.
-}
scrub :: Text -> Text
scrub = T.pack . go (0 :: Int) . T.unpack
  where
    go depth = \case
        '{' : '-' : rest -> "  " <> go (depth + 1) rest
        '-' : '}' : rest | depth > 0 -> "  " <> go (depth - 1) rest
        c : rest
            | depth > 0 -> blank c : go depth rest
        '-' : '-' : rest
            | lineComment rest -> "--" <> blankLine rest
        '"' : rest -> ' ' : string rest
        '\'' : rest
            | Just (literal, after) <- character rest ->
                replicate (length literal + 1) ' ' <> go depth after
        c : rest -> c : go depth rest
        [] -> []
    blank c = if c == '\n' then '\n' else ' '
    -- a line comment is two dashes not followed by an operator symbol
    lineComment rest = case rest of
        c : _ | c `elem` ("!#$%&*+./<=>?@\\^|~:" :: String) -> False
        _ -> True
    blankLine rest =
        let (line, after) = break (== '\n') rest
        in  map (const ' ') line <> go 0 after
    string = \case
        '\\' : c : rest -> ' ' : blank c : string rest
        '"' : rest -> ' ' : go 0 rest
        c : rest -> blank c : string rest
        [] -> []
    -- 'x' or '\n' or '\'' ... never the prime of an identifier
    character rest = case rest of
        '\\' : c : '\'' : after -> Just (['\\', c, '\''], after)
        c : '\'' : after | c /= '\\' -> Just ([c, '\''], after)
        _ -> Nothing

-- ---------------------------------------------------------------------
-- Which field, of which record
-- ---------------------------------------------------------------------

-- | Offsets where this identifier stands alone as a word.
wordPositions :: Text -> Text -> [Int]
wordPositions word = go 0
  where
    width = T.length word
    go offset remaining = case T.breakOn word remaining of
        (before, found)
            | T.null found -> []
            | otherwise ->
                let position = offset + T.length before
                    prior = lastChar before
                    after = T.drop width found
                in  [ position
                    | not (maybe False identChar prior)
                    , not (maybe False identChar (T.uncons after >>= Just . fst))
                    ]
                        <> go (position + width) after
    lastChar t = if T.null t then Nothing else Just (T.last t)

identChar :: Char -> Bool
identChar c = isAlphaNum c || c == '_' || c == '\''

-- | A record field being set: @{ outputs =@ or @, outputs =@.
assignedField :: Text -> Int -> Bool
assignedField text position =
    startsRecordField (T.dropWhileEnd isSpace (qualifierFree before))
        && isAssignment (T.drop (position + T.length "outputs") text)
  where
    before = T.take position text
    qualifierFree = T.dropWhileEnd (\c -> identChar c || c == '.')
    startsRecordField t = maybe False ((`elem` ("{," :: String)) . snd) (T.unsnoc t)
    isAssignment rest = case T.unpack (T.stripStart rest) of
        '=' : next : _ -> next `notElem` ("=>" :: String) && not (isSymbol' next)
        _ -> False
    isSymbol' c = c `elem` ("!#$%&*+./<>?@\\^|~:-" :: String)

{- | Whether the field belongs to the ledger-provider session: written with
a qualifier the source imports that module under, or bare in a source that
imports it unqualified.
-}
belongsToSession :: [Text] -> Text -> Int -> Bool
belongsToSession qualifiers text position =
    case qualifierBefore of
        "" -> "" `elem` qualifiers
        q -> q `elem` qualifiers
  where
    before = T.take position text
    qualifierBefore =
        T.dropWhileEnd
            (== '.')
            (T.takeWhileEnd (\c -> identChar c || c == '.') before)

{- | The qualifiers under which a source names the provider module: its
alias, and the empty qualifier when it imports it unqualified.
-}
providerQualifiers :: Text -> [Text]
providerQualifiers text =
    [ qualifier
    | line <- T.lines text
    , Just rest <- [T.stripPrefix "import " line]
    , let ws = T.words rest
    , Just qualifier <- [importQualifier ws]
    ]
  where
    importQualifier ws = case dropWhile (== "safe") ws of
        "qualified" : m : more | m == provider -> Just (aliasOf more m)
        m : more
            | m == provider ->
                case more of
                    "qualified" : more' -> Just (aliasOf more' m)
                    _ -> Just (fromMaybe "" (alias more))
        _ -> Nothing
    aliasOf more m = fromMaybe m (alias more)
    alias more = case dropWhile (/= "as") more of
        "as" : name : _ -> Just name
        _ -> Nothing
    provider = "Singular.Registry.LedgerProvider"

-- ---------------------------------------------------------------------
-- Update or construction, and the binding that holds it
-- ---------------------------------------------------------------------

-- | The record's opening brace is preceded by a constructor or by a value.
kindAt :: Text -> Int -> Kind
kindAt text position = case openingBrace (T.take position text) of
    Nothing -> Construction
    Just beforeBrace ->
        let trimmed = T.dropWhileEnd isSpace beforeBrace
            word = T.takeWhileEnd (\c -> identChar c || c == '.') trimmed
            base = T.takeWhileEnd (/= '.') word
        in  if T.null trimmed
                then Construction
                else
                    if T.last trimmed == ')'
                        then Update
                        else case T.uncons base of
                            Just (c, _) | isUpper c -> Construction
                            Just (c, _) | isLower c || c == '_' -> Update
                            _ -> Construction

-- | The text before the innermost unmatched opening brace.
openingBrace :: Text -> Maybe Text
openingBrace before = go (0 :: Int) (T.length before)
  where
    go depth index
        | index <= 0 = Nothing
        | otherwise = case T.index before (index - 1) of
            '}' -> go (depth + 1) (index - 1)
            '{'
                | depth == 0 -> Just (T.take (index - 1) before)
                | otherwise -> go (depth - 1) (index - 1)
            _ -> go depth (index - 1)

{- | The name of the top-level binding that holds an offset: the first word
of the nearest line above it that starts in the first column with a
lowercase word.
-}
bindingAt :: Text -> Int -> Text
bindingAt text position =
    case [ name
         | line <- reverse (T.lines (T.take position text))
         , Just (c, _) <- [T.uncons line]
         , isLower c
         , let name = T.takeWhile identChar line
         , name `notElem` keywords
         ] of
        name : _ -> name
        [] -> "<top>"
  where
    keywords =
        [ "module"
        , "import"
        , "where"
        , "data"
        , "type"
        , "newtype"
        , "instance"
        , "class"
        , "deriving"
        ]

-- ---------------------------------------------------------------------
-- Which packages were read
-- ---------------------------------------------------------------------

{- | The directory of every package description among repository paths
(relative to the repository root), so the packages a repository has are
discovered from the repository and not listed.
-}
packageDirectories :: [FilePath] -> [FilePath]
packageDirectories paths =
    sort
        ( nub
            [takeDirectory path | path <- paths, takeExtension path == ".cabal"]
        )

{- | The packages none of whose own Haskell sources were scanned. A source
belongs to the innermost package directory that contains it, so a package
nested in another does not make the outer one look read.
-}
unscannedPackages :: [FilePath] -> [FilePath] -> [FilePath]
unscannedPackages packages scanned =
    [package | package <- packages, package `notElem` owners]
  where
    owners = [owner path | path <- scanned, owner path /= ""]
    owner path =
        case sortOn
            (negate . length)
            [ package
            | package <- packages
            , (package <> "/") `isPrefixOf` path
            ] of
            package : _ -> package
            [] -> ""
