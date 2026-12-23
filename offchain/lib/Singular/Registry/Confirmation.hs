{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE RankNTypes #-}
{-# LANGUAGE ScopedTypeVariables #-}

{- | Exact-output confirmation from generic sessions and explicit clock effects.
Confirmation reads have their own acquisitions, after the body is prepared.
-}
module Singular.Registry.Confirmation
    ( ConfirmationRuntime (..)
    , ConfirmationFailure (..)
    , confirmTransaction
    , confirmationWindow
    , newIOConfirmationRuntime
    , awaitTransaction
    ) where

import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Api.Tx
    ( bodyTxL
    , outputsTxBodyL
    , txIdTx
    , vldtTxBodyL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Concurrent (threadDelay)
import Control.Exception (Exception, fromException, throwIO, try)
import Control.Monad qualified
import Data.Either (fromRight)
import Data.Foldable (toList)
import Data.Maybe qualified
import Data.Text qualified as Text
import Data.Time.Clock.POSIX (getPOSIXTime)
import Lens.Micro ((^.))
import Singular.Registry.Evidence (value)
import Singular.Registry.LedgerProvider
import Singular.Registry.NetworkTime (NetworkTimeFailure)
import Singular.Registry.SessionServices qualified as Services
import Singular.Registry.Wait
    ( WaitFailure (..)
    , WaitStage (..)
    , boundWaitClosingSince
    , startWaitClock
    , tryOutcome
    )

{- | The consumer supplies clock, sleep and whole-action cancellation effects.
A pure State interpreter supplies the same vocabulary without embedded IO.
-}
data ConfirmationRuntime m = ConfirmationRuntime
    { currentPosixMs :: m Integer
    , pausePolling :: Int -> m ()
    , attemptWindowRead :: forall a. m a -> m (Either ConfirmationFailure a)
    , boundedConfirmation
        :: forall a
         . TxId -> Int -> m (Either Integer a) -> m (Either WaitFailure a)
    }

-- | Raw refusals and infrastructure timeouts remain distinct.
data ConfirmationFailure
    = ConfirmationAcquireFailure AcquireFailure
    | ConfirmationReadFailure ReadFailure
    | ConfirmationTimeFailure NetworkTimeFailure
    | ConfirmationNoOutput TxId
    | ConfirmationWaitFailure WaitFailure
    deriving stock (Show)

instance Exception ConfirmationFailure

data PollObservation = OutputVisible | WindowOpen | WindowClosed

{- | What one look after the window closed shows of a transaction whose first output is not there: the
chain included it, it can no longer be included and an input it spends is live so it never landed, or
neither can be said.
-}
data AfterClosing = FoundIncluded | FoundNotLanded | FoundNeither

{- | How long after the slot that ends a transaction's validity the confirmation waits before it
 calls the window closed: the provider's index of outputs may trail the chain by that much, so an
 output that is on its way is not given up.
-}
windowMargin :: Integer
windowMargin = 120000

{- | The transaction landed when its first output is visible under its exact reference. That output may
already be spent, so a closed window is not yet an absence: one more acquisition then reads where the
transaction sits on the chain. Included, it is confirmed. Not on the chain, with the tip of that same
acquisition still past the window and an input it spends live there, the wait ends with its window
closed. Anything else, a look that cannot be made included, ends the wait as undecided.
A transaction included with its scripts failed has landed in this sense; the read of its output says the
rest.
The finite upper bound is validated before its uncapped two-minute margin;
an unbounded body, or one whose bound could not be resolved, waits the five-minute wall-clock window and
ends by that bound, never as a closed window: the transaction may still land.
Retry after one second, then back off to the original five-second interval
so a slow or missing transaction does not multiply provider traffic.
-}
confirmTransaction
    :: forall m w
     . (Monad m)
    => ConfirmationRuntime m
    -> LedgerProvider w m
    -> Network
    -> ConwayTx
    -> m (Either ConfirmationFailure ())
confirmTransaction runtime provider network tx = case toList (tx ^. bodyTxL . outputsTxBodyL) of
    [] -> pure (Left (ConfirmationNoOutput tid))
    _ : _ -> do
        windowResult <- derivedWindow runtime provider network tx
        case windowResult of
            Left failure -> pure (Left failure)
            Right (resolved, deadline, bound) -> do
                result <-
                    boundedConfirmation runtime tid bound (poll resolved deadline 1)
                case result of
                    Left failure@WaitFailure{waitClosedAt = Just _} ->
                        afterClosing resolved deadline failure
                    Left failure -> pure (Left (ConfirmationWaitFailure failure))
                    Right outcome -> pure outcome
  where
    tid = txIdTx tx
    wanted = TxIn tid (TxIx 0)
    -- the look has a bound of its own, and every way it can fail leaves the
    -- end unknown: none of them shows the transaction absent
    afterClosing resolved deadline closed = do
        now <- currentPosixMs runtime
        looked <-
            boundedConfirmation runtime tid 30 $
                fmap (Right . Control.Monad.join) $
                    attemptWindowRead runtime $
                        readScope
                            provider
                            network
                            (look (tipShowsClosed resolved now deadline))
        pure $ case fmap (fromRight FoundNeither) looked of
            Right FoundIncluded -> Right ()
            Right FoundNotLanded -> Left (ConfirmationWaitFailure closed)
            Right FoundNeither -> undecided
            Left _ -> undecided
      where
        undecided =
            Left $
                ConfirmationWaitFailure
                    closed
                        { waitStage = UndecidedConfirmationWait
                        , waitClosedAt = Nothing
                        }
    -- the tip is read in the same acquisition as the input: an input live in
    -- a view that has gone back before the window's end may still be spent
    look stillClosed session =
        inclusion session [tid] >>= \case
            Right fact
                | [IncludedAt{}] <- value fact -> pure (Right FoundIncluded)
                | [NotOnChain] <- value fact ->
                    tipObservation session >>= \case
                        Right tip
                            | stillClosed (value tip) ->
                                Right <$> liveInput session (spentInputsOf tx)
                        _ -> pure (Right FoundNeither)
            _ -> pure (Right FoundNeither)
    -- one input still live is enough: a landed transaction spent them all
    liveInput _ [] = pure FoundNeither
    liveInput session (input : rest) =
        outputs session (AtTxIn input) >>= \case
            Right fact
                | any ((== input) . fst) (value fact) -> pure FoundNotLanded
                | otherwise -> liveInput session rest
            Left (MissingOutput _) -> liveInput session rest
            Left _ -> pure FoundNeither
    poll resolved deadline delay = do
        now <- currentPosixMs runtime
        observed <- readScope provider network $ \session -> do
            exact <- outputs session (AtTxIn wanted)
            -- only an output that is not there yet is waited for. Every way
            -- a read can fail is named, so that a new one cannot be polled
            -- as though the output were merely missing
            let ended = pure . Left . ConfirmationReadFailure
                waited = do
                    tip <- tipObservation session
                    pure $ case tip of
                        Left failure -> Left (ConfirmationReadFailure failure)
                        Right fact ->
                            Right
                                ( if tipShowsClosed resolved now deadline (value fact)
                                    then WindowClosed
                                    else WindowOpen
                                )
            case exact of
                Right fact
                    | any ((== wanted) . fst) (value fact) ->
                        pure (Right OutputVisible)
                    | otherwise -> waited
                Left failure -> case failure of
                    MissingOutput missing
                        | missing == wanted -> waited
                        | otherwise -> ended failure
                    ConflictingOutput _ -> ended failure
                    ReleasedSession _ -> ended failure
                    BackendReadFailure _ -> ended failure
                    ProviderUnavailable _ -> ended failure
                    NetworkTimeRefusal _ -> ended failure
        case observed of
            Left failure -> pure (Right (Left failure))
            Right WindowClosed -> pure (Left deadline)
            Right WindowOpen ->
                pausePolling runtime delay
                    >> poll resolved deadline (min 5 (delay * 2))
            Right OutputVisible -> pure (Right (Right ()))

{- | Derive the same bounded window used by 'confirmTransaction'. A private
read-only recorder may inspect it without inventing a transaction output or
starting a visibility poll. This performs no submission or confirmation.
-}
confirmationWindow
    :: (Monad m)
    => ConfirmationRuntime m
    -> LedgerProvider w m
    -> Network
    -> ConwayTx
    -> m (Either ConfirmationFailure (Integer, Int))
confirmationWindow runtime provider network tx =
    fmap (\(_, deadline, bound) -> (deadline, bound))
        <$> derivedWindow runtime provider network tx

{- | The window, with whether its end is a slot the transaction names and the provider resolved. A window
without that (no upper slot, or one that could not be read) is made of the clock alone, and ends only by
its bound: it is never a closed window.
-}
derivedWindow
    :: (Monad m)
    => ConfirmationRuntime m
    -> LedgerProvider w m
    -> Network
    -> ConwayTx
    -> m (Either ConfirmationFailure (Bool, Integer, Int))
derivedWindow runtime provider network tx = do
    result <-
        boundedConfirmation runtime (txIdTx tx) 30 (Right <$> window)
    pure (either (Left . ConfirmationWaitFailure) id result)
  where
    window = do
        attempted <- attemptWindowRead runtime $ readScope provider network $ \session -> case invalidHereafter (tx ^. bodyTxL . vldtTxBodyL) of
            SJust upper -> do
                start <- Services.slotStart session upper
                pure $ case start of
                    Right ms -> Right (Just (ms + windowMargin))
                    Left (Services.ServiceTimeFailure failure) -> Left (ConfirmationTimeFailure failure)
                    Left (Services.ServiceReadFailure failure) -> Left (ConfirmationReadFailure failure)
                    Left failure ->
                        Left
                            (ConfirmationReadFailure (BackendReadFailure (showService failure)))
            SNothing -> do
                tip <- tipObservation session
                case tip of
                    Left failure -> pure (Left (ConfirmationReadFailure failure))
                    Right fact -> do
                        checked <- Services.slotStart session (observedSlot (value fact))
                        pure $ case checked of
                            Right _ -> Right Nothing
                            Left (Services.ServiceTimeFailure failure) -> Left (ConfirmationTimeFailure failure)
                            Left (Services.ServiceReadFailure failure) -> Left (ConfirmationReadFailure failure)
                            Left failure ->
                                Left
                                    (ConfirmationReadFailure (BackendReadFailure (showService failure)))
        let derived = Control.Monad.join attempted
        selected <- case derived of
            -- Preserve the historical synchronous context-read fallback. Its
            -- independent block-time read is still within the window-read bound.
            Left (ConfirmationReadFailure _) -> do
                fallback <- readScope provider network $ \session ->
                    fmap
                        (either (Left . ConfirmationReadFailure) (const (Right ())))
                        (tipObservation session)
                pure (Nothing <$ fallback)
            other -> pure other
        case selected of
            Left failure -> pure (Left failure)
            Right supplied -> do
                now <- currentPosixMs runtime
                let deadline = Data.Maybe.fromMaybe (now + 300000) supplied
                    seconds = max 0 ((deadline - now + 999) `div` 1000)
                pure
                    (Right (Data.Maybe.isJust supplied, deadline, fromInteger seconds + 10))

readScope
    :: (Monad m)
    => LedgerProvider w m
    -> Network
    -> (Session w m -> m (Either ConfirmationFailure a))
    -> m (Either ConfirmationFailure a)
readScope provider network action = do
    acquired <- acquire provider (Latest network) action
    pure (either (Left . ConfirmationAcquireFailure) id acquired)

-- | IO cancellation preserves the original wait failure and other exceptions.
newIOConfirmationRuntime :: IO (ConfirmationRuntime IO)
newIOConfirmationRuntime = do
    clock <- startWaitClock
    pure
        ConfirmationRuntime
            { currentPosixMs = round . (* 1000) <$> getPOSIXTime
            , pausePolling = \seconds -> threadDelay (seconds * 1000000)
            , attemptWindowRead = \action -> do
                result <- tryOutcome action
                pure $ case result of
                    Right answer -> Right answer
                    Left failure -> case fromException failure of
                        Just timeFailure -> Left (ConfirmationTimeFailure timeFailure)
                        Nothing ->
                            Left
                                ( ConfirmationReadFailure
                                    (BackendReadFailure (Text.pack (show failure)))
                                )
            , boundedConfirmation = \tid bound action ->
                try
                    (boundWaitClosingSince clock SessionConfirmationWait tid bound action)
            }

{- | Production IO callers rethrow wait failures as infrastructure exceptions,
retaining the existing timeout identity instead of publishing a refusal.
-}
awaitTransaction
    :: LedgerProvider w IO -> Network -> ConwayTx -> IO ()
awaitTransaction provider network tx = do
    runtime <- newIOConfirmationRuntime
    result <- confirmTransaction runtime provider network tx
    case result of
        Left (ConfirmationWaitFailure failure) -> throwIO failure
        Left failure -> throwIO failure
        Right () -> pure ()

showService :: Services.ServiceFailure -> Text.Text
showService = Text.pack . show

-- | 'windowClosed' of the chain's time at this tip.
tipShowsClosed :: Bool -> Integer -> Integer -> TipObservation -> Bool
tipShowsClosed resolved now deadline tip =
    windowClosed
        resolved
        now
        deadline
        (toInteger (observedBlockTime tip) * 1000)

{- | Whether the transaction can no longer be included. Only a window whose end is a resolved upper slot
can be closed: once the chain has shown a block at or after that slot, no later block can take the
transaction, and the margin for the output index has elapsed on the clock. A window made of the clock
alone is never closed, and neither is one the chain has not passed: the wait then ends by its bound,
with the transaction possibly still to land.
-}
windowClosed :: Bool -> Integer -> Integer -> Integer -> Bool
windowClosed resolved now deadline observedMs =
    resolved && now >= deadline && observedMs >= deadline - windowMargin
