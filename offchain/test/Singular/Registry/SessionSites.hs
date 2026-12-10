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

The reviewer's decisions are kept with the package whose sites they
classify, one tab-separated file per package, so a package carries the account
of its own sites and the census reads them all at run time. A package nested
in another, with no suite of its own that runs the census, has no table: the
enclosing package's table classifies its sites, naming its files below its own
directory. Blank lines and lines starting with @#@ are ignored, and each other
line has the columns

> file  binding  kind  count  decision  reason

where @file@ is relative to the table's own directory, @kind@ is @update@ or
@construction@, @count@ is the number of sites of that binding, and
@decision@ is one of

* @carries@: the record sets the exact read and the several-reference read
  together, and a behavioural test exercises it;
* @builds@: the record constructs a session and supplies both reads itself;
* @answers-alike@: the record rewrites only answers the several-reference
  read does not depend on;
* @world@: the record updates the empty fixture session with a world whose
  exact read never answers an output reference, so the several-reference
  read can stay its explicit refusal without disagreeing with it;
* @double@: a test double over a real session, for a consumer that does not
  read several references at once.

A decision that withholds the several-reference read gives its reason in the
last column; one that supplies it gives none.

Every package that has a table also carries this module, unchanged, and its
own suite runs the census over its own package, so the extent of its sites
is checked by a suite that does not depend on another suite's snapshot of
the repository; the repository-wide census requires each copy to equal the
registry's.
-}
module Singular.Registry.SessionSites
    ( Kind (..)
    , Batch (..)
    , Disposition (..)
    , Site
    , Found
    , supplies
    , classifications
    , expectedSites
    , disagreements
    , outputSites
    , tableName
    , sourceFiles
    , packageDirectories
    , unscannedPackages
    ) where

import Control.Monad (forM)

import Data.Char (isAlphaNum, isLower, isSpace, isUpper)
import Data.List (group, isPrefixOf, nub, sort, sortOn)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import System.Directory (doesDirectoryExist, listDirectory)
import System.FilePath
    ( isRelative
    , normalise
    , splitDirectories
    , takeDirectory
    , takeExtension
    , (</>)
    )
import Text.Read (readMaybe)

-- | How a record sets its fields: from nothing, or from another record.
data Kind = Construction | Update
    deriving stock (Eq, Ord, Show)

{- | Whether the record that sets the exact read also sets the
several-reference read: derived from the source, never typed.
-}
data Batch = WithBatchRead | WithoutBatchRead
    deriving stock (Eq, Ord, Show)

-- | What a reviewer decided about a site that sets the exact read.
data Disposition
    = Carries
    | Builds
    | -- | the reason only answers the several-reference read ignores are rewritten
      AnswersAlike Text
    | -- | the reason the fixture world answers no output reference
      World Text
    | -- | the reason the test double does not read several references
      Double Text
    deriving stock (Eq, Show)

{- | A site as a table names it: the file from the repository root, the
enclosing top-level binding and how the record sets its fields.
-}
type Site = (FilePath, Text, Kind)

{- | Whether a disposition has the record that sets the exact read also set
the several-reference read.
-}
supplies :: Disposition -> Batch
supplies = \case
    Carries -> WithBatchRead
    Builds -> WithBatchRead
    AnswersAlike _ -> WithoutBatchRead
    World _ -> WithoutBatchRead
    Double _ -> WithoutBatchRead

{- | The decisions of every table, keyed by site from the repository root:
each table is given with its own path from the root, and its files are read
relative to the directory that holds it. A line that does not parse, and a
site two lines classify, refuse with the table, the line and the reason.
-}
classifications
    :: [(FilePath, Text)] -> Either String (Map Site (Int, Disposition))
classifications tables = do
    rows <- concat <$> traverse (uncurry tableRows) tables
    case [site | site : _ : _ <- group (sort (map fst rows))] of
        (path, binding, _) : _ ->
            Left $
                "classified twice: "
                    <> path
                    <> " "
                    <> T.unpack binding
        [] -> Right (Map.fromList rows)

tableRows
    :: FilePath -> Text -> Either String [(Site, (Int, Disposition))]
tableRows table text =
    traverse
        (uncurry parseRow)
        [ (number, line)
        | (number, raw) <- zip [1 :: Int ..] (T.lines text)
        , let line = T.strip raw
        , not (T.null line)
        , not ("#" `T.isPrefixOf` line)
        ]
  where
    parseRow number line =
        either
            (\why -> Left (table <> ":" <> show number <> ": " <> why))
            Right
            (parseLine line)
    parseLine line = case map T.strip (T.splitOn "\t" line) of
        file : binding : kind : count : decision : reason -> do
            path <- located (T.unpack file)
            how <- kindOf kind
            sites <- countOf count
            disposition <- dispositionOf decision (T.unwords reason)
            Right ((path, binding, how), (sites, disposition))
        _ ->
            Left
                "expected tab-separated: file, binding, kind, count, decision, reason"
    -- a table speaks of its own package: nothing absolute, nothing above it
    located file
        | isRelative file && ".." `notElem` splitDirectories file =
            Right (normalise (takeDirectory table </> file))
        | otherwise = Left ("not a path inside the package: " <> file)
    kindOf = \case
        "update" -> Right Update
        "construction" -> Right Construction
        other -> Left ("unknown kind: " <> T.unpack other)
    countOf word = case readMaybe (T.unpack word) of
        Just n | n > 0 -> Right n
        _ -> Left ("not a positive count: " <> T.unpack word)
    dispositionOf decision reason = case decision of
        "carries" -> supplied Carries
        "builds" -> supplied Builds
        "answers-alike" -> withheld AnswersAlike
        "world" -> withheld World
        "double" -> withheld Double
        other -> Left ("unknown decision: " <> T.unpack other)
      where
        supplied disposition
            | T.null reason = Right disposition
            | otherwise =
                Left
                    ( "a decision that supplies the batch read gives no reason: "
                        <> T.unpack reason
                    )
        withheld disposition
            | T.null reason =
                Left
                    ( "a decision that withholds the batch read gives its reason: "
                        <> T.unpack decision
                    )
            | otherwise = Right (disposition reason)

{- | What the scan found, or what the tables say exist: for each file,
enclosing top-level binding, kind and whether the same record sets
@referencedOutputs@, the number of sites.
-}
type Found = Map (FilePath, Text, Kind, Batch) Int

{- | Every site setting the session's @outputs@ field, with the number of
such sites for each file, enclosing top-level binding, kind and whether the
same record sets @referencedOutputs@.
-}
outputSites :: [(FilePath, Text)] -> Found
outputSites sources =
    Map.fromListWith
        (+)
        [ ((path, binding, kind, batch), 1)
        | (path, source) <- sources
        , (binding, kind, batch) <- sitesOf source
        ]

sitesOf :: Text -> [(Text, Kind, Batch)]
sitesOf source =
    [ ( bindingAt scrubbed position
      , kindAt scrubbed position
      , batchAt qualifiers scrubbed position
      )
    | position <- fieldPositions
    ]
  where
    scrubbed = scrub source
    qualifiers = providerQualifiers scrubbed
    fieldPositions =
        [ position
        | position <- wordPositions "outputs" scrubbed
        , assignedField "outputs" scrubbed position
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
assignedField :: Text -> Text -> Int -> Bool
assignedField field text position =
    startsRecordField (T.dropWhileEnd isSpace (qualifierFree before))
        && isAssignment (T.drop (position + T.length field) text)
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
openingBrace before = (`T.take` before) <$> openingIndex before

-- | The offset of the innermost unmatched opening brace.
openingIndex :: Text -> Maybe Int
openingIndex before = go (0 :: Int) (T.length before)
  where
    go depth index
        | index <= 0 = Nothing
        | otherwise = case T.index before (index - 1) of
            '}' -> go (depth + 1) (index - 1)
            '{'
                | depth == 0 -> Just (index - 1)
                | otherwise -> go (depth - 1) (index - 1)
            _ -> go depth (index - 1)

{- | Whether the record around a field of the exact read also sets the
several-reference read at its own level: between the record's braces, not
in a record nested in it, and with the qualifier of the session record.
-}
batchAt :: [Text] -> Text -> Int -> Batch
batchAt qualifiers text position = case openingIndex (T.take position text) of
    Nothing -> WithoutBatchRead
    Just open ->
        let inside = T.drop (open + 1) text
            body = T.take (closingOffset inside) inside
        in  if any (sets open) (wordPositions "referencedOutputs" body)
                then WithBatchRead
                else WithoutBatchRead
  where
    -- a field of the record itself: one level inside its braces
    sets open at =
        let absolute = open + 1 + at
        in  nestingBefore (T.drop (open + 1) (T.take absolute text)) == 0
                && assignedField "referencedOutputs" text absolute
                && belongsToSession qualifiers text absolute
    closingOffset inside = go (0 :: Int) 0 (T.unpack inside)
      where
        go depth index = \case
            [] -> index
            '}' : _ | depth == 0 -> index
            '}' : rest -> go (depth - 1) (index + 1) rest
            '{' : rest -> go (depth + 1) (index + 1) rest
            _ : rest -> go depth (index + 1) rest
    nestingBefore t = T.count "{" t - T.count "}" t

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
-- The census: what the scan found against what the tables say
-- ---------------------------------------------------------------------

-- | The name of the file that classifies the sites of the package that holds it.
tableName :: FilePath
tableName = "session-sites.tsv"

{- | The sites the tables say exist: each with the batch read the record is
said to set, which the scan derives from the source and must agree with.
-}
expectedSites :: Map Site (Int, Disposition) -> Found
expectedSites classified =
    Map.fromList
        [ ((file, binding, kind, supplies disposition), count)
        | ((file, binding, kind), (count, disposition)) <-
            Map.toList classified
        ]

{- | Where the scan and the tables disagree: each site whose number the scan
found differs from the number the tables say, with both numbers, so a
failure names the sites and nothing else.
-}
disagreements
    :: Found -> Found -> [((FilePath, Text, Kind, Batch), Int, Int)]
disagreements found said =
    [ (site, inFound, inSaid)
    | site <- Map.keys (Map.union found said)
    , let inFound = Map.findWithDefault 0 site found
          inSaid = Map.findWithDefault 0 site said
    , inFound /= inSaid
    ]

{- | The relative paths of the Haskell sources, package descriptions and
tables of session sites under a root. Build output, worktree copies and
recorded fixtures are not sources.
-}
sourceFiles :: FilePath -> IO [FilePath]
sourceFiles root = go ""
  where
    go directory = do
        names <- sort <$> listDirectory (root </> directory)
        fmap concat . forM names $ \name -> do
            let path = if null directory then name else directory </> name
            isDirectory <- doesDirectoryExist (root </> path)
            if isDirectory
                then if skipped name then pure [] else go path
                else
                    pure
                        [ path
                        | takeExtension name `elem` [".hs", ".cabal"]
                            || name == tableName
                        ]
    skipped name =
        "." `isPrefixOf` name
            || name == "dist-newstyle"
            || name == "fixtures"
            || name == "result"
            || "result-" `isPrefixOf` name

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
