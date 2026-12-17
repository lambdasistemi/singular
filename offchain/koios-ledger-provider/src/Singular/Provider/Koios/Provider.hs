{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE RankNTypes #-}

{- | The shipping generic Koios constructor. The caller supplies scope and
observation effects; the shared client owns every HTTP decoder and page.
-}
module Singular.Provider.Koios.Provider
    ( koiosProvider
    , ProviderRuntime (..)
    , ProviderEvent (..)
    , ReadEnd (..)
    , SubmissionId (..)
    , TimeSource (..)
    ) where

import Cardano.Ledger.Address (AccountAddress (..), AccountId (..))
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body (outputsTxBodyL)
import Cardano.Ledger.Api.Tx.Out (TxOut, addrTxOutL, valueTxOutL)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.BaseTypes qualified as Ledger
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Credential (Credential (ScriptHashObj))
import Cardano.Ledger.Mary.Value (MaryValue (..), MultiAsset (..))
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Control.Monad (foldM)
import Control.Monad.Except
    ( ExceptT (..)
    , liftEither
    , runExceptT
    , throwError
    )
import Control.Tracer (nullTracer)
import Data.Bifunctor (first)
import Data.Bifunctor qualified
import Data.ByteString qualified as BS
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (toList)
import Data.List (sortOn, unfoldr)
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Lens.Micro ((^.))
import Singular.Provider.Koios.Client qualified as Client
import Singular.Provider.Koios.History (assetHistory)
import Singular.Provider.Koios.Wire qualified as Wire
import Singular.Registry.Evidence
import Singular.Registry.LedgerProvider
import Singular.Registry.NetworkTime
    ( validateNetworkTime
    )
import Singular.Registry.Signing (signedTx)
import Singular.Registry.TimeSource (TimeSource (..))

{- | Every exchange and local raw time read carries its acquisition identity.
Authorization headers are removed before an observation leaves this module.
-}
data ProviderEvent
    = SessionOpened SessionId Network
    | SessionClosed SessionId
    | RawExchange SessionId Client.RawRequest Client.Exchange
    | -- | A submission's exchange, outside any session, with its attempts
      SubmissionExchange SubmissionId Client.RawRequest Client.Exchange
    | -- | The submission of this identity ends.
      SubmissionSettled SubmissionId ReadEnd
    | RawTime SessionId TimeSource
    | RawTimeFailure SessionId ReadFailure
    | -- | A read of this session begins: the exchanges until its end are its own.
      ReadStarted SessionId
    | -- | The read that began last in this session ends.
      ReadSettled SessionId ReadEnd

{- | The identity of one submission. Submissions overlap, and an exchange belongs
to the submission whose identity it carries and to no other.
-}
newtype SubmissionId = SubmissionId Integer
    deriving stock (Eq, Ord, Show)

{- | How a read ended. The client goes on only past an answer it took as the
whole of what it asked, so a read that returned a value took every answer it
made, and a read that returned a failure refused one or refused for its own
reasons. Only an answered read has published answers.
-}
data ReadEnd = ReadAnswered | ReadRefused
    deriving stock (Eq, Show)

{- | Scope effects are explicit. Pure State implementations keep their open
session set and events in State; IO implementations release on exceptions.
-}
data ProviderRuntime m = ProviderRuntime
    { scopedSession
        :: forall a. (SessionId -> m a) -> (SessionId -> m ()) -> m a
    , sessionOpen :: SessionId -> m Bool
    , recordEvent :: ProviderEvent -> m ()
    , submissionIdentity :: m SubmissionId
    -- ^ A fresh identity for a submission
    , measureRead
        :: forall a. SessionId -> Text -> (a -> ProviderEvent) -> m a -> m a
    }

{- | Acquire unbound raw sessions over the shared Koios client.

A 'HoldingPolicy' query pages through @policy_asset_list@, then reads
@asset_utxos@ in batches of at most the configured page size or 1000 names,
whichever is smaller. For positive page size @s@ and page ceiling @p@,
with batch width @b = min(s, 1000)@, it makes at most
@p + ceiling(s*p/b)*p@ exchanges, each subject to the transport's bounded
retry policy. Every exchange uses the session's normal measurement path;
duplicate output references are merged only when their full outputs agree.
Any incomplete read fails the whole query. Separate reads do not establish
an atomic chain point.

A 'referencedOutputs' read makes one @tx_info@ exchange per batch of at most b
distinct producing transactions of the whole ask (and one more for each
producing transaction the service does not know) and the exact read's own
@address_utxos@ request, with its pages, once for each distinct address of
what they produced.
-}
koiosProvider
    :: (Monad m)
    => ProviderRuntime m
    -> Network
    -> m (Either ReadFailure TimeSource)
    -> Client.Koios m
    -> LedgerProvider NoWitness m
koiosProvider runtime configured loadSource client =
    LedgerProvider
        { acquire = \requested action -> case requested of
            AtPoint network point
                | network /= configured ->
                    pure (Left (WrongNetwork configured network))
                | otherwise -> pure (Left (PointNotSupported point))
            Latest network
                | network /= configured ->
                    pure (Left (WrongNetwork configured network))
                | otherwise ->
                    scopedSession
                        runtime
                        ( \identity -> do
                            recordEvent runtime (SessionOpened identity configured)
                            source <-
                                measureRead
                                    runtime
                                    identity
                                    "network-time"
                                    (timeEvent identity)
                                    (fmap validated loadSource)
                            Right <$> action (session identity source)
                        )
                        (recordEvent runtime . SessionClosed)
        , submitTx = \network signed ->
            if network /= configured
                then pure (SubmitWrongNetwork configured network)
                else do
                    -- The shared signed-only raw submitter is the allowlisted
                    -- transport composition. Submission is outside a read scope.
                    let submitted = txIdTx (signedTx signed)
                    identity <- submissionIdentity runtime
                    result <- Client.submitTx (recordingClient identity) signed
                    let outcome = case result of
                            Left failure -> SubmitFailed (Text.pack (show failure))
                            Right (Client.SubmitAccepted key)
                                | key == submitted -> SubmitAccepted key
                                | otherwise ->
                                    SubmitUncertain
                                        ( "the node accepted "
                                            <> Wire.txIdHex key
                                            <> ", not the transaction submitted, "
                                            <> Wire.txIdHex submitted
                                            <> "; it may or may not be on chain"
                                        )
                            Right (Client.SubmitRefused reason) -> SubmitRefused reason
                            Right (Client.SubmitRefusedAfterUnanswered reason attempts) ->
                                SubmitUncertain
                                    ( "refused after "
                                        <> Text.pack (show attempts)
                                        <> " attempts, the earlier ones without an answer, \
                                           \so the transaction may or may not be on chain: "
                                        <> reason
                                    )
                    -- the answer of a submission is published only when the node
                    -- accepted the transaction submitted
                    recordEvent
                        runtime
                        ( SubmissionSettled identity $ case outcome of
                            SubmitAccepted _ -> ReadAnswered
                            _ -> ReadRefused
                        )
                    pure outcome
        }
  where
    -- A submission belongs to no read session; its exchange is recorded
    -- on its own, with the attempts it took.
    recordingClient identity =
        client
            { Client.koiosTransport = Client.Transport $ \request -> do
                response <- Client.exchange (Client.koiosTransport client) request
                recordEvent
                    runtime
                    ( SubmissionExchange
                        identity
                        request
                            { Client.rawHeaders =
                                filter ((/= "authorization") . fst) (Client.rawHeaders request)
                            }
                        response
                    )
                pure response
            }
    timeEvent identity = either (RawTimeFailure identity) (RawTime identity . fst)
    -- The pinned source is read and validated together, content and digests
    -- included. Its raw bytes are evidence only of a source that validated; a
    -- source that is read and refused is named by the class of its failure.
    validated loaded = do
        source@(TimeSource manifest genesis eras) <- loaded
        let Network magic = configured
        context <-
            first
                NetworkTimeRefusal
                (validateNetworkTime magic manifest genesis eras)
        pure (source, context)
    session identity source =
        let scopedClient =
                client
                    { Client.koiosTransport = Client.Transport $ \request -> do
                        measureRead
                            runtime
                            identity
                            (Wire.callName (Client.rawCall request))
                            ( RawExchange
                                identity
                                request
                                    { Client.rawHeaders =
                                        filter ((/= "authorization") . fst) (Client.rawHeaders request)
                                    }
                            )
                            (Client.exchange (Client.koiosTransport client) request)
                    }
            readFact action =
                guarded
                    identity
                    ( fmap
                        (first backendFailure . fmap (`Evidenced` Nothing))
                        action
                    )
            localTime =
                pure (fmap (\(_, context) -> Evidenced context Nothing) source)
            readHistory asset range = do
                open <- sessionOpen runtime identity
                if not open
                    then pure (Left (HistoryReadFailure (ReleasedSession identity)))
                    else
                        fmap
                            (fmap (guardStream identity))
                            (settled identity (assetHistory scopedClient asset range))
        in  Session
                { sessionNetwork = configured
                , sessionId = identity
                , sessionBinding = Unbound
                , sessionTracer = nullTracer
                , sessionEvaluated = \_ -> pure ()
                , servedNetwork =
                    readFact (fmap (fmap Network) (Client.networkMagic scopedClient))
                , outputs =
                    guarded
                        identity
                        . fmap
                            (fmap (`Evidenced` Nothing))
                        . runExceptT
                        . queryOutputs scopedClient
                , protocolParameters = readFact (Client.cliProtocolParams scopedClient)
                , tipObservation =
                    readFact (fmap (fmap observation) (Client.tip scopedClient))
                , networkTime = guarded identity localTime
                , scriptRegistered =
                    readFact
                        . Client.accountRegistered
                            scopedClient
                        . AccountAddress Ledger.Testnet
                        . AccountId
                        . ScriptHashObj
                , mintRecord =
                    guarded identity
                        . fmap (fmap (`Evidenced` Nothing))
                        . runExceptT
                        . mintRecordOf scopedClient
                , history = readHistory
                , tokenPath = \asset checkpoints ->
                    readHistory asset (HistoryRange Nothing Nothing)
                        >>= \case
                            Left failure -> pure (Left failure)
                            Right stream ->
                                fmap (pathOf asset checkpoints)
                                    <$> drained stream []
                , inclusion =
                    guarded identity
                        . fmap (fmap (`Evidenced` Nothing))
                        . inclusionOf scopedClient
                , referencedOutputs =
                    guarded identity
                        . fmap (fmap (`Evidenced` Nothing))
                        . referencedOutputsOf scopedClient
                }
    guarded identity action = do
        open <- sessionOpen runtime identity
        if open
            then settled identity action
            else pure (Left (ReleasedSession identity))
    -- The exchanges a read made are recorded as they happen, before the client
    -- has taken their answers; the read's end is what says whether it did, and
    -- an exchange outside a read that began and ended has no say.
    settled identity action = do
        recordEvent runtime (ReadStarted identity)
        result <- action
        recordEvent
            runtime
            ( ReadSettled
                identity
                (either (const ReadRefused) (const ReadAnswered) result)
            )
        pure result
    guardStream identity stream = HistoryStream $ do
        open <- sessionOpen runtime identity
        if open
            then
                fmap
                    ( fmap
                        ( fmap
                            (\pair -> pair `seq` Data.Bifunctor.second (guardStream identity) pair)
                        )
                    )
                    (settled identity (nextBlock stream))
            else pure (Left (HistoryReadFailure (ReleasedSession identity)))

backendFailure :: Client.ClientFailure -> ReadFailure
backendFailure = BackendReadFailure . Client.publicFailure

observation :: Wire.Tip -> TipObservation
observation tip =
    TipObservation
        { observedSlot = Wire.tipSlot tip
        , observedHash = Wire.tipBlockHash tip
        , observedHeight = Wire.tipBlockHeight tip
        , observedBlockTime = Wire.tipBlockTime tip
        }

queryOutputs
    :: (Monad m)
    => Client.Koios m -> OutputQuery -> ExceptT ReadFailure m Outputs
queryOutputs client = \case
    AtAddress address -> fetch (Client.addressUtxos client [address]) >>= mergeOutputs
    HoldingAsset asset -> do
        found <- fetch (Client.assetUtxos client [asset])
        case filter (not . holdsAsset asset . snd) found of
            [] -> mergeOutputs found
            (TxIn key (TxIx index), _) : _ ->
                throwError
                    ( BackendReadFailure
                        ( "asset_utxos returned the output "
                            <> Wire.txIdHex key
                            <> "#"
                            <> Text.pack (show index)
                            <> " without the requested asset"
                        )
                    )
    HoldingPolicy policy -> do
        names <- fetch (Client.policyAssetNames client policy)
        if length names /= Set.size (Set.fromList names)
            then
                throwError
                    (BackendReadFailure "policy_asset_list returned duplicate asset names")
            else do
                found <-
                    fmap
                        concat
                        ( traverse
                            (fetch . Client.assetUtxos client . map (policy,))
                            (batches names)
                        )
                if all (holdsPolicy . snd) found
                    then mergeOutputs found
                    else
                        throwError
                            ( BackendReadFailure
                                "asset_utxos returned an output without the requested policy"
                            )
      where
        holdsPolicy output = case output ^. valueTxOutL of
            MaryValue _ (MultiAsset assets) -> maybe False (any (/= 0)) (Map.lookup policy assets)
        -- At most pageSize * pageCeiling names are listed. Each batch has
        -- at most min(pageSize, 1000) names and at most pageCeiling pages.
        -- The common scoped transport measures every page's actual work.
        batches = map NE.toList . inBatchesOf (batchWidth client)
    AtTxIn reference@(TxIn key _) -> do
        -- tx_info includes spent outputs: current visibility requires the
        -- shared UTxO endpoint at the resolved output's address as well.
        infos <-
            ExceptT $ fmap (first missingTransaction) (Client.txInfo client [key])
        produced <- liftEither (producedOutput reference infos)
        case produced of
            Nothing -> throwError (MissingOutput reference)
            Just output -> do
                listed <-
                    fetch (Client.addressUtxos client [output ^. addrTxOutL])
                live <- liftEither (confirmedLive reference output listed)
                if live
                    then pure [(reference, output)]
                    else throwError (MissingOutput reference)
      where
        missingTransaction failure
            | Client.UnknownFact (Client.UnknownTransaction missing) <-
                Client.failureReason failure
            , missing == key =
                MissingOutput reference
            | otherwise = backendFailure failure
    CarryingReferenceScript script -> do
        -- Koios names a hash per row; it is not read. The consumer computes
        -- each candidate's hash from the output itself.
        listed <- fetch (Client.referenceScriptUtxos client (script :| []))
        case NE.nonEmpty (nubOrd (map snd listed)) of
            Nothing -> pure []
            Just candidates -> do
                infos <- fetch (Client.utxoInfo client candidates)
                let unspent =
                        Set.fromList
                            [ Wire.utxoInfoReference i
                            | i <- infos
                            , not (Wire.utxoInfoSpent i)
                            ]
                    live = filter (`Set.member` unspent) (NE.toList candidates)
                case NE.nonEmpty (nubOrd [key | TxIn key _ <- live]) of
                    Nothing -> pure []
                    Just producers -> do
                        txs <- fetch (Client.txCbor client (NE.toList producers))
                        let produced =
                                Map.fromList
                                    [ (TxIn (Wire.txCborId tx) (TxIx index), output)
                                    | tx <- txs
                                    , (index, output) <-
                                        zip
                                            [0 ..]
                                            (toList (Wire.txCborTx tx ^. bodyTxL . outputsTxBodyL))
                                    ]
                        exact <-
                            traverse
                                ( \reference -> case Map.lookup reference produced of
                                    Just output -> pure (reference, output)
                                    Nothing -> throwError (MissingOutput reference)
                                )
                                live
                        mergeOutputs exact
    AnyOf queries ->
        traverse (queryOutputs client) (NE.toList queries)
            >>= mergeOutputs . concat
    AllOf queries -> do
        found <- traverse (queryOutputs client) (NE.toList queries)
        combined <- mergeOutputs (concat found)
        pure
            [ pair
            | pair@(reference, _) <- combined
            , all (elem reference . map fst) found
            ]
  where
    fetch = ExceptT . fmap (first backendFailure)

mergeOutputs :: (Monad m) => Outputs -> ExceptT ReadFailure m Outputs
mergeOutputs = liftEither . mergedOutputs

-- | The outputs by reference; two different outputs for one reference refuse.
mergedOutputs :: Outputs -> Either ReadFailure Outputs
mergedOutputs = fmap Map.toAscList . foldM step Map.empty
  where
    step known (reference, output) = case Map.lookup reference known of
        Just other | other /= output -> Left (ConflictingOutput reference)
        _ -> Right (Map.insert reference output known)

{- | The output a reference's producing transaction gives it, if its rows
name one. @tx_info@ includes spent outputs, so this is not yet liveness.
-}
producedOutput
    :: TxIn -> [Wire.TxInfo] -> Either ReadFailure (Maybe (TxOut ConwayEra))
producedOutput reference infos =
    lookup reference
        <$> mergedOutputs (concatMap Wire.txInfoOutputs infos)

{- | Whether the live outputs listed at a produced output's address confirm
it: not when they do not list the reference, a refusal when they list
another output for it.
-}
confirmedLive
    :: TxIn -> TxOut ConwayEra -> Outputs -> Either ReadFailure Bool
confirmedLive reference output listed = do
    current <- mergedOutputs listed
    case lookup reference current of
        Nothing -> Right False
        Just actual
            | actual /= output -> Left (ConflictingOutput reference)
            | otherwise -> Right True

-- | Names or references asked of the service in one request: the page size, at most 1000.
batchWidth :: Client.Koios m -> Int
batchWidth client =
    max 1 (min 1000 (Client.pageSize (Client.koiosConfig client)))

-- | Consecutive batches of at most this many items, none empty.
inBatchesOf :: Int -> [a] -> [NonEmpty a]
inBatchesOf width = unfoldr step
  where
    step items = case NE.nonEmpty items of
        Nothing -> Nothing
        Just (item :| others) ->
            let (more, rest) = splitAt (width - 1) others
            in  Just (item :| more, rest)

{- | Several output references answered together. The distinct producing
transactions of the whole ask are read in batches of at most 'batchWidth'
with one @tx_info@ request each, and each distinct address of everything
they produced is read once, with the exact read's own single-address
@address_utxos@ request. References that share a producer or an address
share the read wherever they stand in the ask, and a page limit refuses
the read only where it would refuse the exact read of one of its
references. A producer the service does not know is named by the
service's failure, set aside and its batch repeated without it, as the
exact read treats an unknown transaction. Every reference is then settled
by the rules of the exact read ('producedOutput', 'confirmedLive'), so a
failure, an omission or a different row at either endpoint reaches the
answer as it reaches the exact read of that reference, and the first
refusal in reference order refuses the whole read.
-}
referencedOutputsOf
    :: (Monad m)
    => Client.Koios m
    -> NonEmpty TxIn
    -> m (Either ReadFailure ReferencedOutputs)
referencedOutputsOf client references = do
    produced <-
        concat
            <$> traverse
                produceBatch
                (inBatchesOf (batchWidth client) (Map.toAscList byProducer))
    let atAddress =
            Map.fromListWith
                (flip (<>))
                [ (output ^. addrTxOutL, [(r, output)])
                | (r, Right (Just output)) <- produced
                ]
        unplaced =
            [ (r, Nothing <$ answer)
            | (r, answer) <- produced
            , not (placed answer)
            ]
    settledAtAddresses <- traverse settleAddress (Map.toList atAddress)
    pure (settle (sortOn fst (unplaced <> concat settledAtAddresses)))
  where
    distinct = Set.toAscList (Set.fromList (NE.toList references))
    byProducer =
        Map.fromListWith (flip (<>)) [(key, [r]) | r@(TxIn key _) <- distinct]
    settle answers = do
        found <- traverse (\(r, answer) -> (,) r <$> answer) answers
        pure
            ReferencedOutputs
                { liveOutputs = [(r, output) | (r, Just output) <- found]
                , missingReferences = [r | (r, Nothing) <- found]
                }
    -- the references of each producer in the batch, as the producers' rows say
    produceBatch batch = do
        producing <- producingRows (map fst (NE.toList batch))
        pure $ case producing of
            Left failure ->
                [(r, Left failure) | (_, rs) <- NE.toList batch, r <- rs]
            Right (infos, unknown) ->
                [ (r, producedBy infos unknown key r)
                | (key, rs) <- NE.toList batch
                , r <- rs
                ]
    producedBy infos unknown key r
        | key `elem` unknown = Right Nothing
        | otherwise =
            producedOutput r [info | info <- infos, Wire.txInfoId info == key]
    placed = \case
        Right (Just _) -> True
        _ -> False
    -- one listing per distinct address, the exact read's own request
    settleAddress (address, group) = do
        listing <-
            first backendFailure <$> Client.addressUtxos client [address]
        pure
            [ (r, listing >>= settled r output)
            | (r, output) <- group
            ]
    settled r output listed = do
        live <- confirmedLive r output listed
        pure (if live then Just output else Nothing)
    -- the producing transactions' rows, and the ones the service does not know
    producingRows keys = case NE.nonEmpty keys of
        Nothing -> pure (Right ([], []))
        Just asked -> do
            result <- Client.txInfo client (NE.toList asked)
            case result of
                Right infos -> pure (Right (infos, []))
                Left failure
                    | Client.UnknownFact (Client.UnknownTransaction missing) <-
                        Client.failureReason failure
                    , missing `elem` keys ->
                        fmap (Data.Bifunctor.second (missing :))
                            <$> producingRows (filter (/= missing) keys)
                    | otherwise -> pure (Left (backendFailure failure))

{- | The asset's mint record: its latest minting transaction and supply from
@asset_info@, and the inputs that transaction spent from @tx_info@. No row
is no record.
-}
mintRecordOf
    :: (Monad m)
    => Client.Koios m -> Asset -> ExceptT ReadFailure m (Maybe MintRecord)
mintRecordOf client asset = do
    found <-
        ExceptT (first backendFailure <$> Client.assetInfo client asset)
    case found of
        Nothing -> pure Nothing
        Just info -> do
            let minting = Wire.assetInfoMintingTx info
            transactions <-
                ExceptT (first backendFailure <$> Client.txInfo client [minting])
            case transactions of
                [transaction] ->
                    pure $
                        Just
                            MintRecord
                                { mintTransaction = minting
                                , mintSpentInputs = map fst (Wire.txInfoInputs transaction)
                                , mintSupply = Wire.assetInfoSupply info
                                }
                _ ->
                    throwError
                        ( BackendReadFailure
                            "tx_info did not answer the asset's minting transaction once"
                        )

{- | Where each named transaction sits on the chain, in the order asked:
one @tx_status@ call answers which are seen and with how many
confirmations, then one @tx_info@ call carries the chain point of each
seen one. A transaction @tx_status@ has not seen is not on the chain;
a seen one whose point the service does not name is a named read
failure, never a guess.
-}
inclusionOf
    :: (Monad m)
    => Client.Koios m
    -> [TxId]
    -> m (Either ReadFailure [InclusionStatus])
inclusionOf client asked = do
    statusResult <- Client.txStatus client asked
    case statusResult of
        Left failure -> pure (Left (backendFailure failure))
        Right statuses -> do
            let seen =
                    [ (identity, confirmations)
                    | (identity, Wire.TxStatus _ (Just confirmations)) <- zip asked statuses
                    ]
            infoResult <- Client.txInfo client (map fst seen)
            case infoResult of
                Left failure -> pure (Left (backendFailure failure))
                Right infos ->
                    pure $ do
                        points <- traverse (pointOf infos) seen
                        let found = Map.fromList points
                        pure
                            [ case Map.lookup identity found of
                                Just (point, confirmations) -> IncludedAt point confirmations
                                Nothing -> NotOnChain
                            | identity <- asked
                            ]
  where
    pointOf infos (identity, confirmations) =
        case [info | info <- infos, Wire.txInfoId info == identity] of
            (info : _)
                | not (BS.null (Wire.txInfoBlockHash info))
                , Just slot <- Wire.txInfoSlot info ->
                    Right
                        ( identity
                        , (At (SlotNo slot) (Wire.txInfoBlockHash info), confirmations)
                        )
                | otherwise ->
                    Left
                        ( BackendReadFailure
                            ( "tx_info names no block point for the transaction "
                                <> Text.pack (show identity)
                            )
                        )
            [] ->
                Left
                    ( BackendReadFailure
                        ( "tx_status has seen the transaction "
                            <> Text.pack (show identity)
                            <> " and tx_info does not answer it"
                        )
                    )

-- | Whether an output holds a positive quantity of exactly this asset.
holdsAsset :: Asset -> TxOut ConwayEra -> Bool
holdsAsset (policy, name) output = case output ^. valueTxOutL of
    MaryValue _ (MultiAsset assets) ->
        maybe False (> 0) (Map.lookup policy assets >>= Map.lookup name)

-- the records of a history stream, newest first
drained
    :: (Monad m)
    => HistoryStream m
    -> [HistoricalTransaction]
    -> m (Either HistoryFailure [HistoricalTransaction])
drained stream sofar =
    nextBlock stream >>= \case
        Left failure -> pure (Left failure)
        Right Nothing -> pure (Right sofar)
        Right (Just (block, rest)) ->
            drained
                rest
                (reverse (NE.toList (blockTransactions block)) <> sofar)

-- the path of a token over its whole history, newest first: cut after the
-- newest checkpoint among the outputs holding it
pathOf :: Asset -> [TxIn] -> [HistoricalTransaction] -> TokenPath
pathOf asset checkpoints = cut []
  where
    cut later = \case
        [] -> TokenPath MintReached later
        step : older ->
            case [ reference
                 | (reference, output) <- createdOutputs step
                 , holdsAsset asset output
                 , reference `elem` checkpoints
                 ] of
                reference : _ ->
                    TokenPath (CheckpointMet reference) later
                [] -> cut (step : later) older
