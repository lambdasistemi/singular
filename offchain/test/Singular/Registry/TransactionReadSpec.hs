{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Registry.TransactionReadSpec
Description : The session's read of transactions by exact id, through every wrapper
License     : Apache-2.0

The raw chain fixture records transactions; what it answers for an id is
what it recorded. Each wrapper of a session (the chained view, the session
evidence, the trace) must answer the same, in the asked order, and the trace
must name the read @transactions@.
-}
module Singular.Registry.TransactionReadSpec (spec) where

import Cardano.Ledger.Api.PParams (emptyPParams)
import Cardano.Ledger.Api.Tx (mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body (feeTxBodyL, mkBasicTxBody)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (forM, forM_, void, (>=>))
import Control.Tracer (Tracer (..), nullTracer)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Lens.Micro ((&), (.~))
import Singular.CLI.Trace
    ( Event (..)
    , How (..)
    , Trace (..)
    , renderJsonLine
    )
import Singular.Registry.ChainedView (chainedSession)
import Singular.Registry.Evidence (NoWitness, unverifiedVerifier)
import Singular.Registry.LedgerProvider
    ( Acquisition (..)
    , ArchivedTransaction (..)
    , HistoricalTransaction (..)
    , HistoryFailure (..)
    , LedgerProvider (..)
    , Network (..)
    , ReadFailure (..)
    , Session (..)
    , SubmitResult (..)
    , TransactionLookup (..)
    )
import Singular.Registry.ProviderTrace (tracedLedgerProvider)
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , advanceChain
    , newRawChain
    , rawChainProvider
    , recordTransaction
    , recordedTransaction
    )
import Singular.Registry.SessionEvidence (observeProvider)
import Singular.Registry.StubSession (stubSession)
import Singular.Registry.SyntheticTime (syntheticTime)
import Test.Hspec

spec :: Spec
spec = describe "the session's read of transactions by exact id" $ do
    carried
    traced

genesis :: ChainFacts
genesis =
    ChainFacts
        { csNetwork = 42
        , csTip = Nothing
        , csPParams = emptyPParams
        , csUTxO = Map.empty
        , csRegistered = Set.empty
        , csNetworkTime = syntheticTime
        }

-- | A transaction told apart from another by its fee.
transactionOf :: Integer -> ConwayTx
transactionOf fee = mkBasicTx (mkBasicTxBody & feeTxBodyL .~ Coin fee)

{- | The provider itself and each wrapper a session passes through over it:
the chained view, the session evidence and the trace.
-}
wrappers
    :: [ ( String
         , LedgerProvider NoWitness IO -> LedgerProvider NoWitness IO
         )
       ]
wrappers =
    [ ("the session itself", id)
    ,
        ( "the chained view"
        , \base ->
            base
                { acquire = \request action ->
                    acquire base request (chainedSession (pure []) >=> action)
                }
        )
    ,
        ( "the session evidence"
        , observeProvider unverifiedVerifier (\_ -> pure ())
        )
    , ("the trace", tracedLedgerProvider "fixture" nullTracer)
    ]

-- | A session of the provider; an acquisition that is refused fails the example.
through
    :: LedgerProvider NoWitness IO
    -> Network
    -> (Session NoWitness IO -> IO a)
    -> IO a
through provider network use =
    acquire provider (Latest network) use >>= either (fail . show) pure

-- | A provider whose one session is this one.
providing :: Session NoWitness IO -> LedgerProvider NoWitness IO
providing session =
    LedgerProvider
        { acquire = \_ action -> Right <$> action session
        , submitTx = \_ _ -> pure (SubmitFailed "unused")
        }

carried :: Spec
carried =
    describe "every wrapper of a session carries the read" $
        forM_ wrappers $ \(name, wrap) -> describe name $ do
            it "answers each asked position in the asked order, held or not held" $ do
                chain <- newRawChain genesis
                let recorded = map transactionOf [1, 2, 3]
                    (network, base) = rawChainProvider chain
                forM_ recorded (recordTransaction chain)
                advanceChain chain id
                let ids = map txIdTx recorded
                    idAt = (ids !!)
                    unrecorded = txIdTx (transactionOf 99)
                    asked = [idAt 2, unrecorded, idAt 0, idAt 2, idAt 1]
                -- what the chain recorded, obtained from the chain
                expected <- forM asked $ \identity ->
                    recordedTransaction chain identity >>= \case
                        Nothing -> pure (NotHeldByArchive identity)
                        Just found ->
                            pure . HeldByArchive $
                                ArchivedTransaction
                                    { archivedId = historicalId found
                                    , archivedCbor = historicalCbor found
                                    , archivedTx = historicalTx found
                                    , archivedScriptValid = scriptValid found
                                    }
                length [() | HeldByArchive _ <- expected] `shouldBe` 4
                through (wrap base) network $ \session ->
                    transactions session (NE.fromList asked)
                        >>= (`shouldBe` Right (NE.fromList expected))
            it "refuses as released once the scope is over" $ do
                chain <- newRawChain genesis
                forM_ [1, 2] (recordTransaction chain . transactionOf)
                advanceChain chain id
                let (network, base) = rawChainProvider chain
                escaped <- through (wrap base) network pure
                result <- transactions escaped (txIdTx (transactionOf 1) :| [])
                void result
                    `shouldBe` Left
                        (HistoryReadFailure (ReleasedSession (sessionId escaped)))
            it "passes on the refusal the session gave" $ do
                let refusal =
                        HistoryReadFailure (BackendReadFailure "the archive is down")
                    refusing = stubSession{transactions = \_ -> pure (Left refusal)}
                through (wrap (providing refusing)) (Network 42) $ \session -> do
                    result <- transactions session (txIdTx (transactionOf 1) :| [])
                    void result `shouldBe` Left refusal

traced :: Spec
traced =
    it "the trace names the read transactions, answered or refused" $ do
        events <- newIORef []
        let refusal = HistoryReadFailure (BackendReadFailure "fixture refuses")
            asked = txIdTx (transactionOf 1)
            held =
                HeldByArchive
                    ArchivedTransaction
                        { archivedId = asked
                        , archivedCbor = mempty
                        , archivedTx = transactionOf 1
                        , archivedScriptValid = True
                        }
            reading found =
                acquire
                    ( tracedLedgerProvider
                        "fixture"
                        (Tracer (\event -> modifyIORef' events (event :)))
                        (providing stubSession{transactions = \_ -> pure found})
                    )
                    (Latest (Network 42))
                    (\session -> transactions session (asked :| []))
                    >>= either (fail . show) pure
        answered <- reading (Right (held :| []))
        answered `shouldBe` Right (held :| [])
        refused <- reading (Left refusal)
        void refused `shouldBe` Left refusal
        rendered <-
            map (renderJsonLine . Trace [] . How . Read) . reverse
                <$> readIORef events
        [ KeyMap.lookup "name" row
          | Just row <- map Aeson.decodeStrict rendered
          ]
            `shouldBe` replicate 2 (Just (Aeson.String "transactions"))
