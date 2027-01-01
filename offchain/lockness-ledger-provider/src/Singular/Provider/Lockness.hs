{-# LANGUAGE DataKinds #-}
{-# LANGUAGE DisambiguateRecordFields #-}
{-# LANGUAGE GADTs #-}

{- |
Module      : Singular.Provider.Lockness
Description : Singular's ledger provider over haskell-lockness
License     : Apache-2.0

The adapter from a haskell-lockness chain provider and submitter to
Singular's ledger-provider interface. It names no backend: what can be read,
and whether a named point can be, is what the provider declares.

A session asked at the tip asks every state read at the tip and takes each
answer as stated. A session asked at a point exists only for a provider that
reads at named points; every state read names that point, an answer stated
elsewhere is refused by name, and a point the provider holds no more turns
the reads into the released session.

A script whose stake credential the provider has no record of is answered
as not registered: the adapter passes haskell-lockness's answer through.
-}
module Singular.Provider.Lockness
    ( locknessLedgerProvider
    , locknessLedgerProviderObserved
    , Singular.Provider.Lockness.tokenPath
    , submitVerbatim
    , tellingHandOver
    ) where

import Cardano.Ledger.Api.Tx (txIdTx)
import Cardano.Ledger.Api.Tx.Out (TxOut, valueTxOutL)
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Mary.Value
    ( MaryValue (..)
    , MultiAsset (..)
    , PolicyID
    )
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Slotting.Slot (SlotNo (..))
import Control.Exception
    ( SomeAsyncException (..)
    , SomeException
    , finally
    , fromException
    , throwIO
    , try
    )
import Control.Monad (foldM)
import Control.Monad.Except
    ( ExceptT (..)
    , liftEither
    , runExceptT
    , throwError
    )
import Control.Tracer (nullTracer)
import Data.Bifunctor (bimap, first)
import Data.ByteString (ByteString)
import Data.ByteString.Base16 qualified as B16
import Data.Foldable (toList)
import Data.IORef (newIORef, readIORef, writeIORef)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8With)
import Data.Text.Encoding qualified as TE
import Data.Text.Encoding.Error (lenientDecode)
import Data.Time.Clock (getCurrentTime)
import Data.Time.Format.ISO8601 (iso8601Show)
import Data.Unique (hashUnique, newUnique)
import Lens.Micro ((^.))
import Lockness.Seam.Capability (needNothing)
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Provider (Provider)
import Lockness.Seam.Reader
    ( At
    , ProfileRefusal
    , ReadRefusal (..)
    , Reader
    , profileOf
    , withProvider
    )
import Lockness.Seam.Reader qualified as R
import Lockness.Submit (Submitter)
import Lockness.Submit qualified as L
import Singular.Provider.Lockness.Convert
import Singular.Provider.Lockness.Material (archivedTransactions)
import Singular.Provider.Lockness.Operations
    ( Operation
    , observedProvider
    )
import Singular.Provider.Lockness.Parameters (ledgerParameters)
import Singular.Provider.Lockness.Refusal
import Singular.Provider.Lockness.Stand (standing)
import Singular.Provider.Lockness.Verdict
    ( refusalText
    , unknownText
    , unreadText
    )
import Singular.Provider.Lockness.Walk (walkPath)
import Singular.Registry.Evidence
    ( Evidenced (..)
    , NoWitness
    , SessionBinding (..)
    , SessionId (..)
    )
import Singular.Registry.LedgerProvider
import Singular.Registry.NetworkTime
    ( NetworkTime
    , validateNetworkTime
    )
import Singular.Registry.Signing (SignedTx, signedTx)
import Singular.Registry.TimeSource (TimeSource (..))

{- | Every acquisition and read through @provider@, every submission through
@submitter@; a request for another network than @configured@ is refused
before anything is asked. @loadSource@ is the pinned network time each
session reads.
-}
locknessLedgerProvider
    :: Network
    -> IO (Either ReadFailure TimeSource)
    -> Provider
    -> Submitter
    -> LedgerProvider NoWitness IO
locknessLedgerProvider =
    locknessLedgerProviderObserved (\_ _ -> pure ())

{- | 'locknessLedgerProvider' with every operation asked of the provider
reported as it ends, under the identity of the session that asked it.
-}
locknessLedgerProviderObserved
    :: (SessionId -> Operation -> IO ())
    -> Network
    -> IO (Either ReadFailure TimeSource)
    -> Provider
    -> Submitter
    -> LedgerProvider NoWitness IO
locknessLedgerProviderObserved observe configured loadSource provider submitter =
    LedgerProvider
        { acquire = \requested action -> case requested of
            Latest network ->
                serving network $
                    acquireAt Nothing action
            AtPoint network point ->
                serving network $ case point of
                    Genesis -> pure (Left (PointNotSupported point))
                    At slot hash ->
                        acquireAt (Just (slot, hash)) action
        , submitTx = \network signed ->
            if network == configured
                then submit submitter signed
                else pure (SubmitWrongNetwork configured network)
        }
  where
    serving
        :: Network
        -> IO (Either AcquireFailure a)
        -> IO (Either AcquireFailure a)
    serving network run
        | network == configured = run
        | otherwise =
            pure (Left (WrongNetwork configured network))
    seamNetwork = toNetwork configured
    acquireAt
        :: Maybe (SlotNo, ByteString)
        -> (Session NoWitness IO -> IO a)
        -> IO (Either AcquireFailure a)
    acquireAt asked action = do
        identity <- newSessionId
        let asking = observedProvider (observe identity) provider
        let at = case asked of
                Nothing -> O.AtTip
                Just (SlotNo slot, hash) ->
                    O.AtPoint
                        (O.ChainPoint slot (O.BlockHash hash))
            unsupported =
                maybe
                    Genesis
                    (uncurry At)
                    asked
        made <-
            withProvider needNothing seamNetwork asking $ \reader ->
                case standing (profileOf reader) at of
                    Nothing ->
                        pure (Left (PointNotSupported unsupported))
                    Just here ->
                        probe unsupported at reader here >>= \case
                            Left refused -> pure (Left refused)
                            Right () ->
                                Right
                                    <$> opened
                                        asking
                                        identity
                                        at
                                        (uncurry At <$> asked)
                                        (binding asked)
                                        (Stand reader here)
                                        action
        pure $ case made of
            Left refusal ->
                Left
                    (acquisitionRefusal (uncurry At <$> asked) refusal)
            Right result -> result
    binding = \case
        Nothing -> Unbound
        Just (SlotNo slot, hash) -> Bound (toInteger slot) hash
    -- a named point is asked about once before the session exists
    probe
        :: ChainPoint
        -> O.ReadAt
        -> Reader p
        -> At p
        -> IO (Either AcquireFailure ())
    probe point at reader here = case at of
        O.AtTip -> pure (Right ())
        O.AtPoint _ ->
            bimap (probeRefusal point) (const ())
                <$> R.protocolParameters reader here
    opened
        :: Provider
        -> SessionId
        -> O.ReadAt
        -> Maybe ChainPoint
        -> SessionBinding
        -> Stand
        -> (Session NoWitness IO -> IO a)
        -> IO a
    opened asking identity at point bound stand action = do
        open <- newIORef True
        time <- networkContext configured <$> loadSource
        action
            (session asking identity at point bound stand open time)
            `finally` writeIORef open False
    session asking identity at point bound stand open time =
        Session
            { sessionNetwork = configured
            , sessionId = identity
            , sessionBinding = bound
            , sessionTracer = nullTracer
            , sessionEvaluated = \_ -> pure ()
            , -- a provider refusing another network states which one it
              -- serves, and that is what this read answers: its reader
              -- compares it with the registry's and names both
              servedNetwork =
                fact $ case stand of
                    Stand reader _ ->
                        ExceptT $
                            R.servedNetwork reader >>= \case
                                Right answer ->
                                    pure . Right $
                                        fromNetwork (O.answerValue answer)
                                Left
                                    ( Refused
                                            ( O.RefuseWrongNetwork
                                                    (O.WrongNetworkRefusal _ served)
                                                )
                                        ) ->
                                        pure (Right (fromNetwork served))
                                Left refusal ->
                                    pure (Left (readFailure identity refusal))
            , outputs = fact . queryOutputs
            , protocolParameters =
                fact $
                    reads'
                        ( \reader here ->
                            valued (R.protocolParameters reader here)
                        )
                        (converted . ledgerParameters)
            , tipObservation =
                fact $
                    reads' (\reader _ -> valued (R.tip reader)) $
                        pure . observation
            , networkTime = fact (liftEither time)
            , scriptRegistered = \script ->
                fact $
                    reads'
                        ( \reader here ->
                            valued $
                                R.scriptRegistered
                                    reader
                                    here
                                    (toScriptHash script)
                        )
                        pure
            , mintRecord = \asset ->
                fact $
                    reads'
                        ( \reader here ->
                            valued
                                (R.mintRecord reader here (toAsset asset))
                        )
                        (converted . traverse ledgerRecord)
            , tokenPath = \asset checkpoints -> do
                stillOpen <- readIORef open
                if stillOpen
                    then
                        walkPath
                            asking
                            seamNetwork
                            at
                            (unacquiredFailure point)
                            (readFailure identity)
                            asset
                            checkpoints
                    else
                        pure . Left . HistoryReadFailure $
                            ReleasedSession identity
            , inclusion = \ids -> fact $ case NE.nonEmpty ids of
                Nothing -> pure []
                Just asked ->
                    reads'
                        ( \reader here ->
                            valued $
                                R.inclusion
                                    reader
                                    here
                                    (NE.map toTxId asked)
                        )
                        (pure . map status . toList)
            , transactions = \asked -> do
                stillOpen <- readIORef open
                if stillOpen
                    then case stand of
                        Stand reader _ ->
                            archivedTransactions
                                (readFailure identity)
                                reader
                                asked
                    else
                        pure . Left . HistoryReadFailure $
                            ReleasedSession identity
            , referencedOutputs = fact . referenced
            }
      where
        -- a read outside the session's scope is refused as released
        fact
            :: ExceptT ReadFailure IO a
            -> IO (Either ReadFailure (Evidenced NoWitness a))
        fact run = do
            stillOpen <- readIORef open
            if stillOpen
                then
                    fmap (fmap (`Evidenced` Nothing)) (runExceptT run)
                else pure (Left (ReleasedSession identity))
        reads'
            :: ( forall p
                  . Reader p
                 -> At p
                 -> IO (Either ReadRefusal answer)
               )
            -> (answer -> ExceptT ReadFailure IO a)
            -> ExceptT ReadFailure IO a
        reads' run use = case stand of
            Stand reader here ->
                ExceptT
                    (first (readFailure identity) <$> run reader here)
                    >>= use
        queryOutputs
            :: OutputQuery -> ExceptT ReadFailure IO Outputs
        queryOutputs = \case
            AtAddress address ->
                entries (O.QueryAddress (toAddress address))
                    >>= merge
            HoldingAsset asset -> do
                found <- entries (O.QueryAsset (toAsset asset))
                only
                    "an output without the requested asset"
                    (holdsAsset asset . snd)
                    found
            HoldingPolicy policy -> do
                found <- entries (O.QueryPolicy (toPolicy policy))
                only
                    "an output without the requested policy"
                    (holdsPolicy policy . snd)
                    found
            AtTxIn reference -> do
                found <- entries (O.QueryInput (toInput reference))
                if null found
                    then throwError (MissingOutput reference)
                    else
                        only
                            "an output of another reference"
                            ((== reference) . fst)
                            found
            CarryingReferenceScript script ->
                entries
                    (O.QueryReferenceScript (toScriptHash script))
                    >>= merge
            AnyOf queries ->
                traverse queryOutputs (NE.toList queries)
                    >>= merge . concat
            AllOf queries -> do
                found <- traverse queryOutputs (NE.toList queries)
                combined <- merge (concat found)
                pure
                    [ pair
                    | pair@(reference, _) <- combined
                    , all (elem reference . map fst) found
                    ]
        entries :: O.OutputQuery -> ExceptT ReadFailure IO Outputs
        entries query =
            reads'
                (\reader here -> valued (R.outputs reader here query))
                (converted . traverse fromEntry)
        only what holds found = case filter (not . holds) found of
            [] -> merge found
            (reference, _) : _ ->
                throwError
                    ( BackendReadFailure
                        ( "the provider answered "
                            <> what
                            <> ": "
                            <> written reference
                        )
                    )
        written reference =
            let O.TxInput (O.TxId key) index = toInput reference
            in  TE.decodeUtf8 (B16.encode key)
                    <> "#"
                    <> Text.pack (show index)
        referenced references = do
            let distinct =
                    Set.toAscList
                        (Set.fromList (NE.toList references))
            found <-
                entries $
                    O.QueryAnyOf
                        ( NE.map
                            (O.QueryInput . toInput)
                            (NE.fromList distinct)
                        )
            live <-
                merge
                    [ pair
                    | pair@(reference, _) <- found
                    , reference `elem` distinct
                    ]
            pure
                ReferencedOutputs
                    { liveOutputs = live
                    , missingReferences =
                        [ reference
                        | reference <- distinct
                        , reference `notElem` map fst live
                        ]
                    }
    valued
        :: IO (Either ReadRefusal (O.OperationAnswer value witness))
        -> IO (Either ReadRefusal value)
    valued = fmap (fmap O.answerValue)
    converted :: Either Text a -> ExceptT ReadFailure IO a
    converted = liftEither . first BackendReadFailure
    newSessionId = do
        now <- getCurrentTime
        unique <- newUnique
        pure . SessionId . Text.pack $
            "lockness-"
                <> iso8601Show now
                <> "-"
                <> show (hashUnique unique)

{- | A reader and where it stands, for a session: the point is one the
reader's profile admits.
-}
data Stand where
    Stand :: Reader p -> At p -> Stand

toNetwork :: Network -> O.Network
toNetwork (Network magic) = O.Network (fromIntegral magic)

fromNetwork :: O.Network -> Network
fromNetwork (O.Network magic) = Network (fromIntegral magic)

-- | The outputs by reference; two different outputs for one reference refuse.
merge :: Outputs -> ExceptT ReadFailure IO Outputs
merge = liftEither . fmap Map.toAscList . foldM step Map.empty
  where
    step known (reference, output) =
        case Map.lookup reference known of
            Just other
                | other /= output ->
                    Left (ConflictingOutput reference)
            _ -> Right (Map.insert reference output known)

holdsAsset :: Asset -> TxOut ConwayEra -> Bool
holdsAsset (policy, name) output = case output ^. valueTxOutL of
    MaryValue _ (MultiAsset assets) ->
        maybe
            False
            ((> 0) . Map.findWithDefault 0 name)
            (Map.lookup policy assets)

holdsPolicy :: PolicyID -> TxOut ConwayEra -> Bool
holdsPolicy policy output = case output ^. valueTxOutL of
    MaryValue _ (MultiAsset assets) ->
        maybe False (any (/= 0)) (Map.lookup policy assets)

observation :: O.TipValue -> TipObservation
observation (O.TipValue slot (O.BlockHash hash) height time) =
    TipObservation
        { observedSlot = SlotNo slot
        , observedHash = hash
        , observedHeight = height
        , observedBlockTime = time
        }

ledgerRecord :: O.MintRecord -> Either Text MintRecord
ledgerRecord (O.MintRecord transaction spent supply) = do
    minting <- fromTxId transaction
    inputs <- traverse fromInput spent
    pure
        MintRecord
            { mintTransaction = minting
            , mintSpentInputs = inputs
            , mintSupply = toInteger supply
            }

status :: O.InclusionResult -> InclusionStatus
status = \case
    O.Included (O.ChainPoint slot (O.BlockHash hash)) confirmations ->
        IncludedAt (At (SlotNo slot) hash) confirmations
    O.NotFound -> NotOnChain

-- | The pinned source, read and validated together.
networkContext
    :: Network
    -> Either ReadFailure TimeSource
    -> Either ReadFailure NetworkTime
networkContext (Network magic) loaded = do
    TimeSource manifest genesis eras <- loaded
    first
        NetworkTimeRefusal
        (validateNetworkTime magic manifest genesis eras)

{- | The signed bytes go to the submitter once. An interrupted or failed send
leaves the outcome unknown, never refused.
-}
submit :: Submitter -> SignedTx -> IO SubmitResult
submit =
    submitSaying
        Words
            { saidRefused = refusalText
            , saidUnknown = unknownText
            , saidUnread = const unreadText
            }

{- | The same submitter, telling its caller the bytes of each signed
transaction just before they are handed on. The action the caller gives back
is run where the answer is a refusal. Nothing of what is sent or answered, or
of when, changes.
-}
tellingHandOver
    :: (ByteString -> IO (IO ())) -> Submitter -> Submitter
tellingHandOver handOver submitter =
    L.Submitter $ \signed@(L.SignedTransaction sent) -> do
        refused <- handOver sent
        answer <- L.submitTx submitter signed
        case answer of
            L.Rejected _ -> refused
            _ -> pure ()
        pure answer

{- | Submit signed bytes and keep the service's answer in its own words, for a
diagnostic tool that judges the node's answer. Never for a receipt, a journal
or a trace.
-}
submitVerbatim :: Submitter -> SignedTx -> IO SubmitResult
submitVerbatim =
    submitSaying
        Words
            { saidRefused = decodeUtf8With lenientDecode
            , saidUnknown = id
            , saidUnread = \e ->
                "the submission failed: " <> Text.pack (show e)
            }

-- | How a submission's answers are said.
data Words = Words
    { saidRefused :: ByteString -> Text
    , saidUnknown :: Text -> Text
    , saidUnread :: SomeException -> Text
    }

submitSaying :: Words -> Submitter -> SignedTx -> IO SubmitResult
submitSaying Words{..} submitter signed = do
    let transaction = signedTx signed
        own = txIdTx transaction
        bytes = serialize' (eraProtVerHigh @ConwayEra) transaction
    sent <-
        try (L.submitTx submitter (L.SignedTransaction bytes))
    case sent of
        Left (e :: SomeException)
            | Just (SomeAsyncException _) <- fromException e -> throwIO e
            | otherwise -> pure (SubmitUncertain (saidUnread e))
        Right (L.Submitted named)
            | named == toTxId own -> pure (SubmitAccepted own)
            | otherwise ->
                pure . SubmitUncertain $
                    "the provider named another transaction than the one sent"
        Right (L.Rejected verdict) ->
            pure (SubmitRefused (saidRefused verdict))
        Right (L.NotKnown reason) ->
            pure (SubmitUncertain (saidUnknown reason))

{- | The walk of the token from its live output, at the tip, back to the
newest of the checkpoints on its path or to its mint, each step's outputs
resolved.
-}
tokenPath
    :: Provider
    -> Network
    -> Asset
    -> [TxIn]
    -> IO (Either HistoryFailure TokenPath)
tokenPath provider network =
    walkPath
        provider
        (toNetwork network)
        O.AtTip
        (unacquiredFailure Nothing)
        (readFailure (SessionId "lockness-token-path"))

-- a walk whose provider could not be read at all, as a failed read
unacquiredFailure
    :: Maybe ChainPoint -> ProfileRefusal -> ReadFailure
unacquiredFailure point refusal =
    case acquisitionRefusal point refusal of
        WrongNetwork served asked ->
            BackendReadFailure
                ( "the provider serves network "
                    <> Text.pack (show served)
                    <> ", not "
                    <> Text.pack (show asked)
                )
        PointNotSupported unsupported ->
            BackendReadFailure (Text.pack (show unsupported))
        AcquisitionReadFailure failure -> failure
