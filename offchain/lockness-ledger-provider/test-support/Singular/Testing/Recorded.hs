{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Testing.Recorded
Description : Recorded service exchanges read from a directory
License     : Apache-2.0

Each recording is one JSON file holding a request, the schema revision of
the service, the time of recording, the SHA-256 of the answer body and the
answer. Loading a directory refuses a recording whose body does not match
its hash, a set whose recordings disagree on the revision, two recordings
of one request, and an empty directory.
-}
module Singular.Testing.Recorded
    ( -- * Recordings
      Method (..)
    , Body (..)
    , Answer (..)
    , FixtureRequest (..)
    , Fixture (..)

      -- * Recording sets
    , FixtureSet (..)
    , FixtureFailure (..)
    , loadFixtureSet
    ) where

import Control.Exception (IOException, try)
import Crypto.Hash (Digest, SHA256, hash)
import Data.Aeson
    ( Value (..)
    , eitherDecodeStrict'
    , withObject
    , (.:)
    )
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteArray.Encoding (Base (Base16), convertToBase)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as Base16
import Data.List (isSuffixOf, nub, sort, tails)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import System.Directory (listDirectory)
import System.FilePath ((</>))

-- | The method of a recorded request.
data Method = Get | Post
    deriving stock (Eq, Show)

-- | The body of a recorded request.
data Body
    = NoBody
    | -- | a JSON document
      JsonBody Value
    | -- | raw CBOR bytes
      CborBody ByteString
    deriving stock (Eq, Show)

-- | A recorded answer.
data Answer = Answer
    { answerStatus :: Int
    , answerHeaders :: [(Text, Text)]
    , answerBody :: ByteString
    }
    deriving stock (Eq, Show)

{- | The part of a request a recording is keyed by. Headers, such as a
bearer token, are never part of it.
-}
data FixtureRequest = FixtureRequest
    { fixtureCall :: Text
    -- ^ the recording's own name for the call
    , fixtureMethod :: Method
    , fixturePath :: Text
    , fixtureQuery :: [(Text, Text)]
    , fixtureBody :: Body
    }
    deriving stock (Eq, Show)

-- | One recorded exchange.
data Fixture = Fixture
    { fixtureRequest :: FixtureRequest
    , fixtureRevision :: Text
    -- ^ the schema revision the answer was recorded under
    , fixtureSha256 :: Text
    -- ^ hex SHA-256 of the answer body
    , fixtureAnswer :: Answer
    }
    deriving stock (Eq, Show)

-- | A loaded directory, all under one schema revision.
data FixtureSet = FixtureSet
    { setRevision :: Text
    , setFixtures :: [Fixture]
    }
    deriving stock (Eq, Show)

-- | Why a directory of recordings cannot be used.
data FixtureFailure
    = -- | a file that is not a recording, or a directory that cannot be read
      FixtureUnreadable FilePath Text
    | -- | a recording whose body does not hash to its recorded SHA-256
      FixtureHashMismatch FilePath
    | -- | recordings made under different schema revisions
      RevisionMismatch [(FilePath, Text)]
    | -- | two recordings of one request
      DuplicateRequest FilePath FilePath
    | -- | a directory with no recording
      NoFixtures FilePath
    deriving stock (Eq, Show)

-- | Load every @.json@ recording of a directory.
loadFixtureSet :: FilePath -> IO (Either FixtureFailure FixtureSet)
loadFixtureSet dir =
    try (listDirectory dir) >>= \case
        Left (e :: IOException) ->
            pure (Left (FixtureUnreadable dir (T.pack (show e))))
        Right entries -> do
            loaded <-
                traverse load (sort (filter (".json" `isSuffixOf`) entries))
            pure (sequence loaded >>= assemble)
  where
    load name = do
        let path = dir </> name
        try (BS.readFile path) >>= \case
            Left (e :: IOException) ->
                pure (Left (FixtureUnreadable path (T.pack (show e))))
            Right bytes -> pure (fixtureAt path bytes)
    fixtureAt path bytes = case decodeFixture bytes of
        Left e -> Left (FixtureUnreadable path e)
        Right f
            | sha256 (answerBody (fixtureAnswer f)) /= fixtureSha256 f ->
                Left (FixtureHashMismatch path)
            | otherwise -> Right (path, f)
    assemble = \case
        [] -> Left (NoFixtures dir)
        loaded@((_, first') : _)
            | length (nub (map (fixtureRevision . snd) loaded)) > 1 ->
                Left
                    ( RevisionMismatch
                        [(p, fixtureRevision f) | (p, f) <- loaded]
                    )
            | (a, b) : _ <- duplicates loaded ->
                Left (DuplicateRequest a b)
            | otherwise ->
                Right
                    FixtureSet
                        { setRevision = fixtureRevision first'
                        , setFixtures = map snd loaded
                        }
    duplicates loaded =
        [ (p, q)
        | (p, f) : later <- tails loaded
        , (q, g) <- later
        , fixtureRequest f == fixtureRequest g
        ]

sha256 :: ByteString -> Text
sha256 body =
    TE.decodeUtf8 (convertToBase Base16 (hash body :: Digest SHA256))

decodeFixture :: ByteString -> Either Text Fixture
decodeFixture bytes =
    either (Left . T.pack) Right $
        eitherDecodeStrict' bytes >>= parseEither fixture
  where
    fixture = withObject "recording" $ \o ->
        Fixture
            <$> (o .: "request" >>= requestOf)
            <*> o .: "schema_revision"
            <*> o .: "sha256"
            <*> (o .: "answer" >>= answerOf)
    answerOf = withObject "answer" $ \a ->
        Answer
            <$> a .: "status"
            <*> a .: "headers"
            <*> (TE.encodeUtf8 <$> a .: "body")
    requestOf :: Value -> Parser FixtureRequest
    requestOf = withObject "request" $ \r -> do
        method <-
            r .: "method" >>= \case
                "GET" -> pure Get
                "POST" -> pure Post
                other -> fail ("unknown method: " <> T.unpack other)
        body <-
            r .: "body" >>= \case
                Null -> pure NoBody
                Object b
                    | Just j <- KM.lookup "json" b -> pure (JsonBody j)
                    | Just (String c) <- KM.lookup "cbor" b ->
                        either fail (pure . CborBody) $
                            Base16.decode (TE.encodeUtf8 c)
                _ -> fail "unknown body"
        FixtureRequest
            <$> r .: "call"
            <*> pure method
            <*> r .: "path"
            <*> (sort <$> r .: "query")
            <*> pure body
