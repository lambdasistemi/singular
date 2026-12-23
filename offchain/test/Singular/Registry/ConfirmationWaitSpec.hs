{-# LANGUAGE MultiWayIf #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.ConfirmationWaitSpec
Description : How long a confirmation waits, and what ends the wait
License     : Apache-2.0

A confirmation polls for the first output of the transaction. It is bounded
by the transaction's validity window, it says the window closed only when
the chain passed it, and its deadline interrupts a read in flight. The chain
and the clock are played here: no real time passes, except in the two
examples about interruption.
-}
module Singular.Registry.ConfirmationWaitSpec (spec) where

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Api.Tx (bodyTxL, mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( inputsTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out (mkBasicTxOut)
import Cardano.Ledger.BaseTypes
    ( Network (Testnet)
    , SlotNo (..)
    , StrictMaybe (..)
    , TxIx (..)
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value (MaryValue (..))
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Concurrent
    ( newEmptyMVar
    , putMVar
    , readMVar
    , tryPutMVar
    )
import Control.Exception (finally, try)
import Control.Monad (forM_, void, when)
import Control.Tracer (nullTracer)
import Data.Aeson (Value (..))
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString qualified as BS
import Data.IORef
    ( IORef
    , modifyIORef'
    , newIORef
    , readIORef
    , writeIORef
    )
import Data.List (sort)
import Data.Maybe (fromJust, isJust)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import GHC.Clock (getMonotonicTime)
import Lens.Micro ((&), (.~), (^.))
import System.Timeout (timeout)
import Test.Hspec

import Singular.Testing.FakeService
import Singular.Testing.Recorded (loadFixtureSet)

import Cardano.Ledger.Core (TxOut)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Confirmation
import Singular.Registry.Evidence (Evidenced (..), NoWitness)
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider qualified as LP
import Singular.Registry.NetworkTime
    ( NetworkTime
    , NetworkTimeManifest (..)
    , validateNetworkTime
    )
import Singular.Registry.NetworkTimeSpec (loadNetworkFixture)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.StubSession (stubSession)
import Singular.Registry.Terminal (newCapabilities)
import Singular.Registry.Wait (WaitFailure (..), WaitStage (..))

spec :: Spec
spec = describe "a confirmation waiting for its transaction" $ do
    it
        "polls past the finite horizon until the output is there, or its bound ends it"
        $ do
            (time, genesisMs) <- devnetTime
            let base = genesisMs + 1000
            forM_ [Just (base + 300), Just (base + 10000), Nothing] $
                \shownAt -> do
                    played <-
                        play
                            time
                            base
                            (chain genesisMs)
                                { visibleAt = shownAt
                                , deadAfter = Just (base + 312000)
                                }
                            unbounded
                    playedBounds played `shouldBe` [30, 310]
                    playedOpen played `shouldBe` 0
                    playedSessions played `shouldSatisfy` (> 2)
                    case (shownAt, playedResult played) of
                        (Just wanted, Right ()) -> do
                            playedClock played `shouldSatisfy` (>= wanted)
                            if wanted == base + 300
                                then playedClock played `shouldBe` base + 1000
                                else
                                    playedClock played
                                        `shouldSatisfy` (< wanted + 5000)
                        (Nothing, Left (ConfirmationWaitFailure failure)) -> do
                            waitStage failure `shouldBe` SessionConfirmationWait
                            waitTxId failure `shouldBe` txIdTx unbounded
                            -- a window made of the clock alone, with no upper
                            -- slot, is never called closed
                            waitClosedAt failure `shouldBe` Nothing
                            waitBound failure `shouldBe` 310
                            playedReads played `shouldSatisfy` (<= readsBound)
                        other ->
                            expectationFailure
                                ("another outcome: " <> show (snd other))

    forM_
        [ ("a chain that stopped just after the window", (+ 3000), True)
        , ("a chain that stopped before the window ended", subtract 1000, False)
        ]
        $ \(label, stoppedAt, closes) ->
            it
                ( "says the window closed only when the chain passed it and the margin has elapsed: "
                    <> label
                )
                $ do
                    (time, genesisMs) <- devnetTime
                    let upperStart = genesisMs + 40000
                        deadline = upperStart + 120000
                        -- the clock starts after the window, before the margin
                        base = upperStart + 5000
                    played <-
                        play
                            time
                            base
                            (chain genesisMs)
                                { tipAt = min (stoppedAt upperStart)
                                , deadAfter = Just (deadline + 20000)
                                , showsAnother = True
                                }
                            (spending source (boundedBy 400))
                    playedOpen played `shouldBe` 0
                    case (closes, playedResult played) of
                        (True, Left (ConfirmationWaitFailure failure)) -> do
                            waitClosedAt failure `shouldBe` Just deadline
                            playedClock played `shouldSatisfy` (>= deadline)
                            playedClock played
                                `shouldSatisfy` (< deadline + 5000)
                        (False, Left (ConfirmationWaitFailure failure)) -> do
                            -- it went on through the margin and gave up by its
                            -- bound
                            waitClosedAt failure `shouldBe` Nothing
                            playedClock played
                                `shouldSatisfy` (> deadline + 15000)
                        other ->
                            expectationFailure
                                ("another outcome: " <> show (snd other))

    -- the transaction spends one input and its first output is not there. One
    -- look after the window closed tells what became of it
    forM_
        [
            ( "not held, its input live: not on the chain"
            , NotHeld
            , InputLive
            , Just (SessionConfirmationWait, True)
            )
        ,
            ( "held by its id: it landed"
            , Held
            , InputGone
            , Nothing
            )
        ,
            ( "not held, its input gone: not known"
            , NotHeld
            , InputGone
            , Just (UndecidedConfirmationWait, False)
            )
        ,
            ( "the read by id fails: not known, whatever the input"
            , ArchiveFails
            , InputLive
            , Just (UndecidedConfirmationWait, False)
            )
        ,
            ( "the read of the input fails: not known"
            , NotHeld
            , InputFails
            , Just (UndecidedConfirmationWait, False)
            )
        ]
        $ \(label, held, input, ending) ->
            it ("looks once after the window closed: " <> label) $ do
                (time, genesisMs) <- devnetTime
                let upperStart = genesisMs + 40000
                    deadline = upperStart + 120000
                    base = upperStart + 5000
                played <-
                    play
                        time
                        base
                        (chain genesisMs)
                            { deadAfter = Just (deadline + 20000)
                            , archive = held
                            , spentInput = input
                            }
                        (spending source (boundedBy 400))
                playedOpen played `shouldBe` 0
                playedLooks played `shouldBe` 1
                playedClock played `shouldSatisfy` (>= deadline)
                case (ending, playedResult played) of
                    (Nothing, Right ()) -> pure ()
                    ( Just (stage, closed)
                        , Left (ConfirmationWaitFailure failure)
                        ) -> do
                            waitStage failure `shouldBe` stage
                            waitClosedAt failure
                                `shouldBe` (if closed then Just deadline else Nothing)
                    other ->
                        expectationFailure ("another outcome: " <> show other)

    it "does not call a window closed whose upper slot could not be read" $
        do
            (time, genesisMs) <- devnetTime
            let base = genesisMs + 1000
                unreadable =
                    ConfirmationReadFailure
                        (LP.BackendReadFailure "the window could not be read")
            played <-
                playWith
                    (\runtime -> runtime{attemptWindowRead = \_ -> pure (Left unreadable)})
                    time
                    base
                    (chain genesisMs){deadAfter = Just (base + 312000)}
                    (boundedBy 400)
            case playedResult played of
                Left (ConfirmationWaitFailure failure) -> do
                    waitClosedAt failure `shouldBe` Nothing
                    playedClock played `shouldSatisfy` (>= base + 300000)
                other ->
                    expectationFailure ("another outcome: " <> show other)
            playedOpen played `shouldBe` 0

    it
        "bounds the reads of a 310 s wait by its schedule, not a poll every second"
        $ do
            readsOver (\delay -> min 5 (delay * 2)) 310
                `shouldSatisfy` (<= readsBound)
            readsOver (const 1) 310 `shouldSatisfy` (> readsBound)

    it
        "ends at the deadline of the transaction's upper bound and its margin"
        $ do
            (time, genesisMs) <- devnetTime
            let base = genesisMs + 1000
                deadline = genesisMs + 160000
            played <-
                play
                    time
                    base
                    (chain genesisMs)
                    (spending source (boundedBy 400))
            playedBounds played `shouldBe` [30, 169, 30]
            case playedResult played of
                Left (ConfirmationWaitFailure failure) -> do
                    waitClosedAt failure `shouldBe` Just deadline
                    waitBound failure `shouldBe` 169
                    playedClock played `shouldSatisfy` (>= deadline)
                    playedClock played `shouldSatisfy` (< deadline + 5000)
                other ->
                    expectationFailure ("another outcome: " <> show other)
            playedOpen played `shouldBe` 0

    it "confirms an output whose upper bound is beyond the old horizon" $ do
        (time, genesisMs) <- devnetTime
        let base = genesisMs + 1000
        played <-
            play
                time
                base
                (chain genesisMs){visibleAt = Just base}
                (boundedBy 501)
        either (Left . show) Right (playedResult played) `shouldBe` Right ()
        playedBounds played `shouldBe` [30, 180]
        playedClock played `shouldBe` base
        playedReads played `shouldSatisfy` (> 0)
        playedSessions played `shouldBe` 2
        playedOpen played `shouldBe` 0
        playedLooks played `shouldBe` 0

    -- the sessions counted are the ones the capabilities open and close
    -- themselves. The backend gives a request 20 s to answer, less than the
    -- 30 s bound: the window's read fails, the clock's fallback reads the tip
    -- once more, and the bound cancels that one
    it "cancels a stalled window read under its own IO bound" $ do
        hold <- newEmptyMVar
        let scene _ _ = readMVar hold >> respond 404 [] "released"
        withFakeService scene $ \url serverSeen -> do
            capabilities <- shipping url
            let (network, provider) = capReads capabilities
            ( do
                    result <-
                        try
                            ( timeout
                                35000000
                                (awaitTransaction provider network unbounded)
                            )
                    case result :: Either WaitFailure (Maybe ()) of
                        Left failure -> do
                            waitStage failure
                                `shouldBe` SessionConfirmationWait
                            waitTxId failure `shouldBe` txIdTx unbounded
                            waitBound failure `shouldBe` 30
                            waitClosedAt failure `shouldBe` Nothing
                            waitElapsed failure
                                `shouldSatisfy` ( \seconds ->
                                                    seconds >= 29.9 && seconds < 35
                                                )
                        Right _ ->
                            expectationFailure
                                "the stalled read was not cancelled"
                    map seenPath <$> serverSeen
                        `shouldReturn` ["/tip", "/tip"]
                    (opened, closed) <- sessionsOf capabilities
                    opened `shouldBe` closed
                    length opened `shouldBe` 2
                )
                `finally` void (tryPutMVar hold ())

    it "is interrupted in a read in flight by a caller's shorter deadline" $ do
        acquired <- newIORef (0 :: Int)
        entered <- newEmptyMVar
        released <- newEmptyMVar
        hold <- newEmptyMVar
        let held =
                stubSession
                    { LP.outputs = \_ ->
                        ( getMonotonicTime
                            >>= putMVar entered
                            >> readMVar hold
                            >> pure (Left (LP.MissingOutput (first unbounded)))
                        )
                            `finally` putMVar released ()
                    , LP.networkTime = do
                        (time, _) <- devnetTime
                        pure (Right (Evidenced time Nothing))
                    }
        runtime <- newIOConfirmationRuntime
        ( do
                started <- getMonotonicTime
                result <-
                    timeout
                        300000
                        ( confirmTransaction
                            runtime
                            (over acquired held)
                            (LP.Network 42)
                            unbounded
                        )
                finished <- getMonotonicTime
                entry <- timeout 1000000 (readMVar entered)
                void (pure result)
                isJust result `shouldBe` False
                entry `shouldSatisfy` isJust
                (finished - started)
                    `shouldSatisfy` (\seconds -> seconds >= 0.25 && seconds < 1.3)
            )
            `finally` do
                void (tryPutMVar hold ())
                timeout 1000000 (readMVar released) `shouldReturn` Just ()

    it "is interrupted in a real HTTP read by a caller's shorter deadline" $ do
        loaded <- loadFixtureSet "test/fixtures/exchanges/preprod"
        set <- either (fail . show) pure loaded
        armed <- newIORef False
        entered <- newEmptyMVar
        released <- newEmptyMVar
        hold <- newEmptyMVar
        let scene seen number = do
                blocking <- readIORef armed
                if blocking && seenPath seen == "/tip"
                    then
                        ( getMonotonicTime
                            >>= putMVar entered
                            >> readMVar hold
                            >> replayFixtures set seen number
                        )
                            `finally` putMVar released ()
                    else replayFixtures set seen number
        withFakeService scene $ \url serverSeen -> do
            capabilities <- shipping url
            let (network, provider) = capReads capabilities
            runtime <- newIOConfirmationRuntime
            window <- confirmationWindow runtime provider network unbounded
            either (fail . show) (const (pure ())) window
            setup <- countAt "/tip" <$> serverSeen
            setup `shouldBe` 1
            writeIORef armed True
            ( do
                    started <- getMonotonicTime
                    result <- timeout 300000 (capConfirm capabilities unbounded)
                    finished <- getMonotonicTime
                    entry <- timeout 1000000 (readMVar entered)
                    isJust result `shouldBe` False
                    case entry of
                        Just at ->
                            (at - started)
                                `shouldSatisfy` (< 0.3)
                        Nothing ->
                            expectationFailure "the read never reached HTTP"
                    (finished - started)
                        -- a second of scheduler tolerance past the deadline
                        `shouldSatisfy` (\seconds -> seconds >= 0.25 && seconds < 1.3)
                    countAt "/tip" <$> serverSeen `shouldReturn` 2
                    (opened, closed) <- sessionsOf capabilities
                    opened `shouldBe` closed
                    length opened `shouldBe` 2
                )
                `finally` do
                    void (tryPutMVar hold ())
                    timeout 1000000 (readMVar released) `shouldReturn` Just ()

-- | The capabilities a command gets for a preprod service at this address.
shipping :: Text -> IO (Capabilities NoWitness IO)
shipping url =
    newCapabilities
        nullTracer
        (preprod url)

-- | The settings of a preprod service at this address.
preprod :: Text -> ProviderSettings
preprod url = ProviderSettings (T.unpack url) 1 Nothing Nothing

-- | The sessions the trace says were acquired, and those it says released.
sessionsOf :: Capabilities NoWitness IO -> IO ([Text], [Text])
sessionsOf capabilities = do
    trace <- capTrace capabilities
    let of_ kind =
            sort
                [ identity
                | Object fields <- trace
                , KM.lookup "kind" fields == Just (String kind)
                , Just (String identity) <- [KM.lookup "session" fields]
                ]
    pure (of_ "acquire", of_ "release")

-- | The devnet time source and the POSIX milliseconds of its first slot.
devnetTime :: IO (NetworkTime, Integer)
devnetTime = do
    (manifest, genesis, eras, _) <- loadNetworkFixture "devnet"
    time <-
        either
            (fail . show)
            pure
            (validateNetworkTime 42 manifest genesis eras)
    pure (time, timeSystemStartMs manifest)

-- | What the played chain shows at a clock in POSIX milliseconds.
data Chain = Chain
    { chainGenesisMs :: Integer
    , visibleAt :: Maybe Integer
    -- ^ the clock from which the awaited output is there
    , tipAt :: Integer -> Integer
    -- ^ the chain's own time at the clock: a chain may stop or lag
    , deadAfter :: Maybe Integer
    -- ^ past this clock the tip read fails, so that no poll runs forever
    , showsAnother :: Bool
    -- ^ whether an answer without the awaited output holds another one
    , spentInput :: SpentInput
    -- ^ what a read of the input the transaction spends shows
    , archive :: Archive
    -- ^ what a read of the transaction by its id shows
    }

data SpentInput = InputLive | InputGone | InputFails

data Archive = Held | NotHeld | ArchiveFails

chain :: Integer -> Chain
chain genesisMs =
    Chain
        { chainGenesisMs = genesisMs
        , visibleAt = Nothing
        , tipAt = id
        , deadAfter = Nothing
        , showsAnother = False
        , spentInput = InputLive
        , archive = NotHeld
        }

data Played = Played
    { playedResult :: Either ConfirmationFailure ()
    , playedClock :: Integer
    , playedBounds :: [Int]
    , playedReads :: Int
    , playedSessions :: Int
    , playedOpen :: Int
    , playedLooks :: Int
    -- ^ the reads of the transaction by its id
    }

play :: NetworkTime -> Integer -> Chain -> ConwayTx -> IO Played
play = playWith id

{- | Confirm the transaction over the played chain, on a clock that only the
pauses of the wait move.
-}
playWith
    :: (ConfirmationRuntime IO -> ConfirmationRuntime IO)
    -> NetworkTime
    -> Integer
    -> Chain
    -> ConwayTx
    -> IO Played
playWith change time origin played tx = do
    clock <- newIORef origin
    bounds <- newIORef []
    reads' <- newIORef (0 :: Int)
    sessions <- newIORef (0 :: Int)
    open <- newIORef (0 :: Int)
    looks <- newIORef (0 :: Int)
    let visible now = maybe False (now >=) (visibleAt played)
        session =
            stubSession
                { LP.outputs = \query -> do
                    modifyIORef' reads' (+ 1)
                    now <- readIORef clock
                    pure $
                        if
                            | LP.AtTxIn wanted <- query
                            , wanted /= first tx -> case spentInput played of
                                InputLive -> served [(wanted, paid)]
                                InputGone -> Left (LP.MissingOutput wanted)
                                InputFails ->
                                    Left
                                        (LP.BackendReadFailure "the input read failed")
                            | visible now -> served [(first tx, paid)]
                            | showsAnother played ->
                                served [(TxIn (txIdTx tx) (TxIx 7), paid)]
                            | otherwise -> Left (LP.MissingOutput (first tx))
                , LP.tipObservation = do
                    now <- readIORef clock
                    pure $
                        if maybe False (now >) (deadAfter played)
                            then
                                Left
                                    (LP.BackendReadFailure "the tip read failed")
                            else served (tipAtClock now)
                , LP.networkTime = pure (served time)
                , LP.transactions = \asked -> do
                    modifyIORef' looks (+ 1)
                    pure $ case archive played of
                        Held -> Right (fmap (const (held tx)) asked)
                        NotHeld -> Right (fmap LP.NotHeldByArchive asked)
                        ArchiveFails ->
                            Left
                                ( LP.HistoryReadFailure
                                    (LP.BackendReadFailure "the archive read failed")
                                )
                }
        held body =
            LP.HeldByArchive
                (LP.ArchivedTransaction (txIdTx body) "" body True)
        served answer = Right (Evidenced answer Nothing)
        tipAtClock now =
            LP.TipObservation
                ( SlotNo
                    ( fromInteger
                        ((tipAt played now - chainGenesisMs played) `div` 100)
                    )
                )
                (BS.replicate 32 0)
                1
                (fromInteger (tipAt played now `div` 1000))
        provider =
            LP.LedgerProvider
                { LP.acquire = \_ action -> do
                    modifyIORef' sessions (+ 1)
                    modifyIORef' open (+ 1)
                    answer <- action session
                    modifyIORef' open (subtract 1)
                    pure (Right answer)
                , LP.submitTx = \_ _ -> fail "a confirmation submits nothing"
                }
        runtime =
            ConfirmationRuntime
                { currentPosixMs = readIORef clock
                , attemptWindowRead = fmap Right
                , pausePolling = \seconds ->
                    modifyIORef' clock (+ toInteger seconds * 1000)
                , boundedConfirmation = bounded clock origin bounds
                }
    result <-
        confirmTransaction (change runtime) provider (LP.Network 42) tx
    Played result
        <$> readIORef clock
        <*> readIORef bounds
        <*> readIORef reads'
        <*> readIORef sessions
        <*> readIORef open
        <*> readIORef looks

-- | The bound of a wait on the played clock, as the IO runtime states it.
bounded
    :: IORef Integer
    -> Integer
    -> IORef [Int]
    -> TxId
    -> Int
    -> IO (Either Integer a)
    -> IO (Either WaitFailure a)
bounded clock origin bounds tid bound action = do
    started <- readIORef clock
    modifyIORef' bounds (<> [bound])
    outcome <- action
    ended <- readIORef clock
    let failure =
            WaitFailure
                SessionConfirmationWait
                tid
                (fromInteger (ended - origin) / 1000)
                bound
    when (ended < started) $ fail "the played clock went back"
    pure $ case outcome of
        Left deadline -> Left (failure (Just deadline))
        Right answer
            | ended - started >= toInteger bound * 1000 -> Left (failure Nothing)
            | otherwise -> Right answer

-- | A provider of one session, counting its acquisitions.
over :: IORef Int -> LP.Session w IO -> LP.LedgerProvider w IO
over acquired session =
    LP.LedgerProvider
        { LP.acquire = \_ action -> do
            modifyIORef' acquired (+ 1)
            Right <$> action session
        , LP.submitTx = \_ _ -> fail "a confirmation submits nothing"
        }

paid :: TxOut ConwayEra
paid =
    mkBasicTxOut
        (Addr Testnet (ScriptHashObj script) StakeRefNull)
        (MaryValue (Coin 2000000) mempty)
  where
    script = ScriptHash (fromJust (hashFromBytes (BS.replicate 28 1)))

-- | A transaction with one output and no upper bound.
unbounded :: ConwayTx
unbounded =
    mkBasicTx (mkBasicTxBody & outputsTxBodyL .~ StrictSeq.singleton paid)

-- | The same transaction, valid before the slot.
boundedBy :: Word -> ConwayTx
boundedBy upper =
    unbounded
        & bodyTxL . vldtTxBodyL
            .~ ValidityInterval SNothing (SJust (SlotNo (fromIntegral upper)))

-- | The output a transaction under test spends.
source :: TxIn
source = TxIn (txIdTx unbounded) (TxIx 1)

-- | The transaction, spending this output.
spending :: TxIn -> ConwayTx -> ConwayTx
spending input tx =
    tx & bodyTxL . inputsTxBodyL .~ Set.singleton input

first :: ConwayTx -> TxIn
first tx
    | null (tx ^. bodyTxL . outputsTxBodyL) =
        error "a body with no output"
    | otherwise = TxIn (txIdTx tx) (TxIx 0)

{- | The most reads a wait of 310 s may make: the schedule is one second, then
doubling to five, then every five seconds, about 66 reads; a poll every
second would make 311.
-}
readsBound :: Int
readsBound = 70

-- | The reads a schedule of delays makes until the bound, in seconds.
readsOver :: (Int -> Int) -> Int -> Int
readsOver next bound = go 0 1
  where
    go elapsed delay
        | elapsed > bound = 0
        | otherwise = 1 + go (elapsed + delay) (next delay)
