{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Testing.RecordedSpec
Description : The refusals of the recorded-exchange loader
License     : Apache-2.0

The registry's and the applications' tests read their recordings through
'loadFixtureSet'. A set it would accept in any state could make a test pass
over answers nobody recorded, so each way a directory can disagree with
itself is refused, by a copy of real recordings altered in exactly one way.
-}
module Singular.Testing.RecordedSpec (spec) where

import Control.Monad (forM_, (>=>))
import Data.Aeson (Value (..), decodeStrict', encode)
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as BL
import Data.List (isSuffixOf, nub, sort)
import Data.Text (Text)
import Singular.Testing.Recorded
    ( Fixture (..)
    , FixtureFailure (..)
    , FixtureSet (..)
    , loadFixtureSet
    )
import System.Directory
    ( copyFile
    , createDirectory
    , listDirectory
    )
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

-- | The registry's recordings, as the tests read them from the package directory.
recordedDirectory :: FilePath
recordedDirectory = "test/fixtures/exchanges/preprod"

spec :: Spec
spec = describe "the recorded-exchange loader" $ do
    it "loads the recordings it ships with, under the revision they name" $ do
        revision <- recordedRevision recordedDirectory
        loadFixtureSet recordedDirectory >>= \case
            Right set -> do
                setRevision set `shouldBe` revision
                map fixtureRevision (setFixtures set)
                    `shouldSatisfy` all (== revision)
                length (setFixtures set) `shouldSatisfy` (> 1)
            Left failure -> expectationFailure (show failure)

    it "refuses a set with a recording under another schema revision"
        $ withAlteredCopy
            (KM.insert "schema_revision" (String "another-revision"))
        $ \dir -> do
            revision <- recordedRevision dir
            loadFixtureSet dir >>= \case
                Left (RevisionMismatch revisions) ->
                    sort (nub (map snd revisions))
                        `shouldBe` sort [revision, "another-revision"]
                other -> expectationFailure (show (fmap setRevision other))

    it "refuses a recording whose answer no longer matches its hash" $
        withAlteredCopy alterBody $
            loadFixtureSet
                >=> \case
                    Left (FixtureHashMismatch path) ->
                        path `shouldSatisfy` (".json" `isSuffixOf`)
                    other -> expectationFailure (show (fmap setRevision other))

    it "names a recording file it cannot read" $
        withCopy $ \dir -> do
            let unreadable = dir </> "zz-unreadable.json"
            createDirectory unreadable
            loadFixtureSet dir >>= \case
                Left (FixtureUnreadable path _) ->
                    path `shouldBe` unreadable
                other -> expectationFailure (show (fmap setRevision other))

    it "refuses a file that is not a recording" $
        withCopy $ \dir -> do
            let stray = dir </> "zz-stray.json"
            BS.writeFile stray "{\"not\": \"a recording\"}"
            loadFixtureSet dir >>= \case
                Left (FixtureUnreadable path _) -> path `shouldBe` stray
                other -> expectationFailure (show (fmap setRevision other))

    it "refuses two recordings of one request" $
        withCopy $ \dir -> do
            names <- recordingNames dir
            case names of
                first' : _ ->
                    copyFile (dir </> first') (dir </> "zz-again.json")
                [] -> expectationFailure "no recording to copy"
            loadFixtureSet dir >>= \case
                Left (DuplicateRequest _ _) -> pure ()
                other -> expectationFailure (show (fmap setRevision other))

    it "refuses an empty directory" $
        withSystemTempDirectory "recorded-empty" $ \dir ->
            loadFixtureSet dir `shouldReturn` Left (NoFixtures dir)

{- | The revision the recordings of a directory name, read from the files
themselves: the revision of the last one, which the alteration of a copy
(made to the first) leaves unchanged.
-}
recordedRevision :: FilePath -> IO Text
recordedRevision dir = do
    names <- recordingNames dir
    case reverse names of
        [] -> fail "no recording to read"
        name : _ ->
            BS.readFile (dir </> name) >>= \bytes ->
                case decodeStrict' bytes of
                    Just (Object o)
                        | Just (String revision) <-
                            KM.lookup "schema_revision" o ->
                            pure revision
                    _ -> fail ("not a recording: " <> name)

recordingNames :: FilePath -> IO [FilePath]
recordingNames dir =
    sort . filter (".json" `isSuffixOf`) <$> listDirectory dir

-- | A copy of the shipped recordings, to be changed by one test.
withCopy :: (FilePath -> IO a) -> IO a
withCopy action =
    withSystemTempDirectory "recorded-copy" $ \dir -> do
        names <- recordingNames recordedDirectory
        forM_ names $ \name ->
            copyFile (recordedDirectory </> name) (dir </> name)
        action dir

{- | A copy with the first recording rewritten by the change. The change is
checked to have taken effect, so a test cannot pass over an unchanged copy.
-}
withAlteredCopy
    :: (KM.KeyMap Value -> KM.KeyMap Value) -> (FilePath -> IO a) -> IO a
withAlteredCopy change action = withCopy $ \dir -> do
    names <- recordingNames dir
    case names of
        [] -> fail "no recording to alter"
        name : _ -> do
            bytes <- BS.readFile (dir </> name)
            case decodeStrict' bytes of
                Just (Object o) -> do
                    let altered = Object (change o)
                    altered `shouldNotBe` Object o
                    BL.writeFile (dir </> name) (encode altered)
                _ -> fail ("not a recording: " <> name)
    action dir

-- | Append a space to the answer's body, leaving its recorded hash.
alterBody :: KM.KeyMap Value -> KM.KeyMap Value
alterBody = KM.mapWithKey (\key -> if key == "answer" then answer else id)
  where
    answer (Object a) =
        Object (KM.mapWithKey (\key -> if key == "body" then body else id) a)
    answer other = other
    body (String text) = String (text <> " ")
    body other = other
