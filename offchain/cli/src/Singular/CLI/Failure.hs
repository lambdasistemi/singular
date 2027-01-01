{-# LANGUAGE RankNTypes #-}

{- |
Module      : Singular.CLI.Failure
Description : How a command stops, and what it runs with
License     : Apache-2.0

The part of a write session every command module reads without the
session itself: why a command stopped, in its outcome class, with the
mark that its refusal was already reported, and the environment the
entry point composes (where it traces, and how it opens the provider for
reads and for writes). It reads no chain and holds no state, so the
session, the submit core and the reconciliation can all stand on it.
-}
module Singular.CLI.Failure
    ( CommandFailure (..)
    , Reported (..)
    , SayAfterwards (..)
    , Warned (..)
    , OfACreation (..)
    , SeedOnScreen (..)
    , reportedOf
    , markedLike
    , failWith
    , failWithFields
    , Env (..)
    , ioReason
    ) where

import Control.Exception
    ( Exception (..)
    , IOException
    , SomeException (..)
    , throwIO
    )
import Control.Exception.Annotation (ExceptionAnnotation (..))
import Control.Tracer (Tracer)
import Data.Aeson (Value)
import Data.Text (Text)
import Data.Typeable (cast)
import System.IO.Error
    ( ioeGetErrorString
    , isDoesNotExistError
    , isPermissionError
    )

import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.CLI.Trace (Trace)
import Singular.Registry.Evidence qualified as Cage
import Singular.Registry.ProviderSettings (ProviderSettings)
import Singular.Registry.Terminal (Capabilities)

{- | Why a command stopped, in its outcome class, with any receipt fields
that name what it left behind.
-}
data CommandFailure = CommandFailure OutcomeClass String [(Text, Value)]
    deriving stock (Show)

-- | A failure is seen through the mark that its refusal was reported ('Reported').
instance Exception CommandFailure where
    fromException (SomeException inner) = case cast inner of
        Just failure -> Just failure
        Nothing -> case cast inner of
            Just (Reported failure) -> fromException failure
            Nothing -> Nothing

{- | Something more to tell a person, said once the command has said its own
words. It rides on a failure as a note, so what a caller catches, by its type,
is the failure itself.
-}
newtype SayAfterwards = SayAfterwards (IO ())

instance ExceptionAnnotation SayAfterwards where
    displayExceptionAnnotation _ = ""

{- | Noted on a failure no command classified, of a write that warned before
it went on: the warning, which its receipt keeps.
-}
newtype Warned = Warned Value

instance ExceptionAnnotation Warned where
    displayExceptionAnnotation _ = ""

{- | Noted on a stop whose handed-over transaction creates a registry: the
seed it is made from, where its body names exactly one. The reason of a wait
that gave up then advises running again only with that seed.
-}
newtype OfACreation = OfACreation (IO (Maybe (Maybe Text)))

instance ExceptionAnnotation OfACreation where
    displayExceptionAnnotation _ = ""

{- | Noted on a creation's stop: whether the session of a run signed from a
vault has already told a person the seed in its own lines. Where it has, the
screen's reason does not repeat the advice the receipt's reason carries.
-}
newtype SeedOnScreen = SeedOnScreen (IO Bool)

instance ExceptionAnnotation SeedOnScreen where
    displayExceptionAnnotation _ = ""

{- | A failure whose refusal was already reported where it happened, in the
scopes it happened in: a build that failed, a submission refused or
unanswered. The entry point ('Singular.CLI.Finish') reports a refusal for
any other refusal outcome, so a command's stream carries exactly one. The
failure inside is unchanged, and seen through the mark as itself.
-}
newtype Reported = Reported SomeException

instance Show Reported where
    showsPrec p (Reported e) = showsPrec p e

instance Exception Reported

-- | Whether a failure's refusal was reported, and the failure itself.
reportedOf :: SomeException -> (Bool, SomeException)
reportedOf e = case fromException e of
    Just (Reported inner) -> (True, inner)
    Nothing -> (False, e)

-- | The failure, marked as reported when the original was.
markedLike :: Bool -> SomeException -> SomeException
markedLike reported e
    | reported = toException (Reported e)
    | otherwise = e

failWith :: OutcomeClass -> String -> IO a
failWith c why = throwIO (CommandFailure c why [])

-- | Stop, naming in the receipt what the command left behind.
failWithFields :: OutcomeClass -> String -> [(Text, Value)] -> IO a
failWithFields c why fields = throwIO (CommandFailure c why fields)

{- | What a command runs with, composed by the entry point: where it traces, and
how it opens the provider its caller named, for reads and for writes. The
packaged command opens the chain service ('serviceEnv'); a test opens its own.
-}
data Env = Env
    { envTracer :: Tracer IO Trace
    , envSigningNotice :: IO [Text] -> IO ()
    {- ^ lines for a person at a plain terminal about a run that builds
    everything before it sends: what it costs, each signature, and what a
    stop leaves. The action making them runs only when there is such a
    person.
    -}
    , envProgram :: Text
    {- ^ the words that name the program's commands to a person: what a
    command it prints begins with
    -}
    , envSource :: Text
    -- ^ The name the provider's reads report as
    , envReads
        :: forall a
         . ProviderSettings
        -> (Capabilities Cage.NoWitness IO -> IO a)
        -> IO a
    , envReaderReads
        :: forall a
         . ProviderSettings
        -> (Capabilities Cage.NoWitness IO -> IO a)
        -> IO a
    -- ^ Reader acquisition without builder parameter or network-time startup.
    , envWrites
        :: forall a
         . ProviderSettings
        -> (Capabilities Cage.NoWitness IO -> IO a)
        -> IO a
    }

{- | Why a file operation failed, as a person says it: the cause alone,
never the library's name for it.
-}
ioReason :: IOException -> String
ioReason e
    | isDoesNotExistError e = "it does not exist"
    | isPermissionError e = "permission denied"
    | otherwise = ioeGetErrorString e
