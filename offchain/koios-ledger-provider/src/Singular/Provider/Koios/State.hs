{-# LANGUAGE FlexibleContexts #-}

{- | Pure lifecycle and observation effects for the shipping Koios provider.
The shared recorded transport can run directly in the same State monad.
-}
module Singular.Provider.Koios.State
    ( ProviderState (..)
    , initialProviderState
    , stateRuntime
    , stateRuntimeIn
    ) where

import Control.Monad.State.Strict (MonadState, gets, modify')
import Data.Set qualified as Set
import Data.Text qualified as Text
import Singular.Provider.Koios.Provider
    ( ProviderEvent
    , ProviderRuntime (..)
    , SubmissionId (..)
    )
import Singular.Registry.Evidence (SessionId (..))

data ProviderState = ProviderState
    { nextSessionNumber :: Integer
    , openSessions :: Set.Set SessionId
    , providerEvents :: [ProviderEvent]
    , nextSubmissionNumber :: Integer
    }

initialProviderState :: ProviderState
initialProviderState = ProviderState 0 Set.empty [] 0

{- | Every acquisition allocates a fresh identity, then releases it before
returning. No IORef, external clock or process state is involved.
-}
stateRuntime :: (MonadState ProviderState m) => ProviderRuntime m
stateRuntime = stateRuntimeIn id const

{- | Compose the same pure lifecycle into a caller's larger State value, such
as a logical clock or wallet model, without hiding external effects.
-}
stateRuntimeIn
    :: (MonadState s m)
    => (s -> ProviderState)
    -> (ProviderState -> s -> s)
    -> ProviderRuntime m
stateRuntimeIn select replace =
    ProviderRuntime
        { scopedSession = \action release -> do
            number <- gets (nextSessionNumber . select)
            let identity = SessionId ("koios-" <> Text.pack (show number))
            update
                ( \state ->
                    state
                        { nextSessionNumber = number + 1
                        , openSessions = Set.insert identity (openSessions state)
                        }
                )
            result <- action identity
            release identity
            update
                ( \state -> state{openSessions = Set.delete identity (openSessions state)}
                )
            pure result
        , sessionOpen = \identity -> gets (Set.member identity . openSessions . select)
        , submissionIdentity = do
            number <- gets (nextSubmissionNumber . select)
            update (\state -> state{nextSubmissionNumber = number + 1})
            pure (SubmissionId number)
        , recordEvent = \event ->
            update
                (\state -> state{providerEvents = providerEvents state <> [event]})
        , measureRead = \_ _ event action -> do
            result <- action
            update
                ( \state -> state{providerEvents = providerEvents state <> [event result]}
                )
            pure result
        }
  where
    update change = modify' (\whole -> replace (change (select whole)) whole)
