{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}

{- |
Module      : Singular.Registry.Trace
Description : The typed events a command's reads report: views, queries, evaluations, waits and body builds
License     : Apache-2.0

The mechanics below the protocol, in the vocabulary of the provider and the
local services: a view opened and released, a query answered or failed, a
script evaluation and its units, a horizon wait, a validity selection, a
transaction body built. Each is one typed value; how it is shown (indented
narration, a JSON line, the @SINGULAR_LOG@ phase log) is a renderer at the
command's entry point, never decided here.

No event carries key material, a credential or the text of an error. A
failure carries the type of what was thrown ('ErrorClass'), as the phase log
always has, and nothing an error message could embed.
-}
module Singular.Registry.Trace
    ( -- * Events
      ReadEvent (..)
    , BackendEvent (..)
    , Query (..)
    , QueryEnd (..)
    , QueryWork (..)
    , QuerySummary (..)
    , sessionQueryWork
    , ViewOpening (..)
    , ViewRelease (..)
    , Evaluation (..)
    , HorizonWait (..)
    , HorizonEnd (..)
    , ValiditySelection (..)
    , BodyBuild (..)
    , BodyEnd (..)

      -- * Failures
    , ErrorClass (..)
    , errorClassOf
    , failureTag

      -- * Measuring
    , startTimer
    , timedTrace
    , tracedQuery
    , isoNow
    , evaluationOf
    ) where

import Cardano.Ledger.Plutus (ExUnits (..))
import Control.Exception (SomeException (..), throwIO, try)
import Control.Tracer (Tracer, traceWith)
import Data.Aeson
    ( FromJSON (..)
    , ToJSON (..)
    , object
    , withObject
    , (.:)
    , (.=)
    )
import Data.Data (Data)
import Data.Either (rights)
import Data.Foldable (fold)
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time (defaultTimeLocale, formatTime, getCurrentTime)
import Data.Typeable (typeOf)
import Data.Word (Word64)
import GHC.Clock (getMonotonicTimeNSec)

{- | The type of what an operation threw, as @show (typeOf e)@ names it: never
its message.
-}
newtype ErrorClass = ErrorClass Text
    deriving stock (Eq, Show, Data)

-- | One event of the reads a command makes.
data ReadEvent
    = -- | One read through a view or a session
      Queried Query
    | -- | A view or session acquired
      ViewOpened ViewOpening
    | -- | A view or session given back
      ViewReleased ViewRelease
    | -- | One local script evaluation, summed over its redeemers
      Evaluated Evaluation
    | -- | A node session opened, in milliseconds
      SessionOpened Double
    | -- | A bounded wait for the conversion horizon to move
      HorizonWaited HorizonWait
    | -- | The validity interval a build selected
      ValiditySelected ValiditySelection
    | -- | One transaction body built by a builder
      BodyBuilt BodyBuild
    deriving stock (Eq, Show, Data)

{- | One step of a backend's own mechanics, below the provider boundary: an
exchange with its service, a session or view it holds. These carry no protocol
context, and never a credential or a raw body.
-}
data BackendEvent
    = -- | One exchange: an HTTP call, a node query
      Exchanged Query
    | BackendViewOpened ViewOpening
    | BackendViewReleased ViewRelease
    deriving stock (Eq, Show, Data)

-- | A read: its name, the session it ran in, how long it took and its end.
data Query = Query
    { queryName :: Text
    , querySource :: Text
    -- ^ What answered it: a backend (@Koios@, @node@) or the local services
    , querySession :: Maybe Text
    , queryElapsed :: Double
    -- ^ Milliseconds
    , queryEnd :: QueryEnd
    , queryWork :: Maybe QueryWork
    -- ^ Transport answer measurements; absent for purely local computations.
    , queryRefusal :: Maybe Text
    {- ^ The rendering of a refusal a provider returned as a value, beside its
    class; absent for an answered read, for a thrown exception and for every
    exchange.
    -}
    }
    deriving stock (Eq, Show, Data)

-- | Work actually observed at the provider transport, including each page.
data QueryWork = QueryWork
    { workCalls :: Integer
    , workRows :: Integer
    , workBytes :: Integer
    }
    deriving stock (Eq, Show, Data)

instance Semigroup QueryWork where
    QueryWork ac ar ab <> QueryWork bc br bb = QueryWork (ac + bc) (ar + br) (ab + bb)

instance Monoid QueryWork where
    mempty = QueryWork 0 0 0

instance ToJSON QueryWork where
    toJSON work =
        object
            [ "calls" .= workCalls work
            , "rows" .= workRows work
            , "bytes" .= workBytes work
            ]

instance FromJSON QueryWork where
    parseJSON = withObject "query work" $ \o -> do
        work <- QueryWork <$> o .: "calls" <*> o .: "rows" <*> o .: "bytes"
        if all (>= 0) [workCalls work, workRows work, workBytes work]
            then pure work
            else fail "query work cannot be negative"

-- | Per-read work and its total, computed from one acquisition's events.
data QuerySummary = QuerySummary
    { perReadWork :: Map Text QueryWork
    , totalWork :: QueryWork
    }
    deriving stock (Eq, Show)

-- | Ignore other sessions and local events; every transport page contributes.
sessionQueryWork :: Text -> [BackendEvent] -> QuerySummary
sessionQueryWork identity events = QuerySummary perRead (fold perRead)
  where
    perRead =
        Map.fromListWith
            (<>)
            [ (queryName q, work)
            | Exchanged q <- events
            , querySession q == Just identity
            , Just work <- [queryWork q]
            ]

-- | How a read ended.
data QueryEnd
    = -- | Answered, with the size of the answer where it is counted
      Answered (Maybe Int)
    | -- | The index had not yet reached the view's point
      Lagged
    | -- | It threw
      QueryFailed ErrorClass
    deriving stock (Eq, Show, Data)

-- | A view acquired.
data ViewOpening
    = -- | A node view at its chain point, after this many milliseconds
      NodeViewOpened
        { openedElapsed :: Double
        , openedSlot :: Word64
        , openedHash :: Text
        -- ^ Base16
        , openedEra :: Text
        }
    | -- | A node view that could not be acquired
      NodeViewFailed Double ErrorClass
    | -- | A provider session opened, and how it is bound to the chain
      SessionViewOpened
        { openedSession :: Text
        , openedBinding :: Text
        }
    deriving stock (Eq, Show, Data)

-- | A view given back.
data ViewRelease
    = -- | A node view, held this many milliseconds
      NodeViewHeld Double
    | -- | A provider session closed
      SessionViewClosed Text
    deriving stock (Eq, Show, Data)

-- | One evaluation: redeemers evaluated, failed, and the units of those that ran.
data Evaluation = Evaluation
    { evalElapsed :: Double
    -- ^ Milliseconds the evaluation took
    , evalRedeemers :: Int
    , evalFailed :: Int
    , evalMemory :: Integer
    , evalSteps :: Integer
    }
    deriving stock (Eq, Show, Data)

-- | A bounded wait for the horizon past which slots convert.
data HorizonWait = HorizonWait
    { waitTip :: Word64
    , waitHorizon :: Word64
    , waitLower :: Maybe Word64
    , waitWindowUpper :: Word64
    , waitMinimumSlots :: Integer
    , waitSlotLimit :: Integer
    , waitWallLimitMs :: Integer
    , waitElapsed :: Double
    , waitEnd :: HorizonEnd
    }
    deriving stock (Eq, Show, Data)

-- | How a horizon wait ended.
data HorizonEnd
    = -- | The horizon moved: the tip and horizon observed then
      HorizonMoved Word64 Word64
    | HorizonFailed ErrorClass
    deriving stock (Eq, Show, Data)

-- | The validity interval a build selected under the observed horizon.
data ValiditySelection = ValiditySelection
    { selectedTip :: Word64
    , selectedHorizon :: Word64
    , selectedLower :: Maybe Word64
    , selectedEffectiveLower :: Integer
    , selectedWindowUpper :: Word64
    , selectedUpper :: Word64
    , selectedMinimumSlots :: Integer
    }
    deriving stock (Eq, Show, Data)

-- | One body built by a named builder.
data BodyBuild = BodyBuild
    { bodyBuilder :: Text
    , bodyElapsed :: Double
    , bodyEnd :: BodyEnd
    }
    deriving stock (Eq, Show, Data)

-- | How a body build ended.
data BodyEnd
    = BodyReady
    | -- | The builder refused, naming no text
      BodyRefused
    | BodyFailed ErrorClass
    deriving stock (Eq, Show, Data)

-- | The type of an exception, never its message.
errorClassOf :: SomeException -> ErrorClass
errorClassOf (SomeException inner) = ErrorClass (T.pack (show (typeOf inner)))

{- | The constructor naming a failure a provider returned as a value: the
first word of its rendering, never the text after it.
-}
failureTag :: (Show e) => e -> ErrorClass
failureTag = ErrorClass . T.takeWhile (/= ' ') . T.pack . show

{- | Start a monotonic timer; the action it returns reads the milliseconds
elapsed since, to the microsecond.
-}
startTimer :: IO (IO Double)
startTimer = do
    t0 <- getMonotonicTimeNSec
    pure $ do
        t1 <- getMonotonicTimeNSec
        pure (fromIntegral ((t1 - t0) `div` 1_000) / 1_000)

{- | Run an action, and trace one event for it built from the milliseconds it
took and how it ended: its result, or the type of what it threw, which is
thrown again. The time is measured here, where the step happens.
-}
timedTrace
    :: Tracer IO e -> (Double -> Either ErrorClass a -> e) -> IO a -> IO a
timedTrace tracer event act = do
    elapsed <- startTimer
    try act >>= \case
        Right a -> do
            ms <- elapsed
            traceWith tracer (event ms (Right a))
            pure a
        Left e -> do
            ms <- elapsed
            traceWith tracer (event ms (Left (errorClassOf e)))
            throwIO e

{- | One read, timed and traced as 'Queried': its name, its source, its
session, and the size of its answer where it is counted.
-}
tracedQuery
    :: Tracer IO ReadEvent
    -> Text
    -> Maybe Text
    -> Text
    -> (a -> Maybe Int)
    -> IO a
    -> IO a
tracedQuery tracer source session name size =
    timedTrace tracer $ \ms end ->
        Queried
            Query
                { queryName = name
                , querySource = source
                , querySession = session
                , queryElapsed = ms
                , queryEnd = either QueryFailed (Answered . size) end
                , queryWork = Nothing
                , queryRefusal = Nothing
                }

-- | The current time, ISO-8601 UTC, to the millisecond.
isoNow :: IO Text
isoNow =
    T.pack . formatTime defaultTimeLocale "%Y-%m-%dT%H:%M:%S%3QZ"
        <$> getCurrentTime

{- | What an evaluation measured: the redeemers it evaluated, those that
failed, and the units of those that ran.
-}
evaluationOf :: Double -> Map k (Either e ExUnits) -> Evaluation
evaluationOf ms result =
    Evaluation
        { evalElapsed = ms
        , evalRedeemers = Map.size result
        , evalFailed = Map.size result - length done
        , evalMemory = sum [toInteger m | ExUnits m _ <- done]
        , evalSteps = sum [toInteger s | ExUnits _ s <- done]
        }
  where
    done = rights (Map.elems result)
