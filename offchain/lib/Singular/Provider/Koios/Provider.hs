{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE RankNTypes #-}

{- | The shipping generic Koios constructor. The caller supplies scope and
observation effects; the shared client owns every HTTP decoder and page.
-}
module Singular.Provider.Koios.Provider
    ( koiosProvider
    , ProviderRuntime (..)
    , ProviderEvent (..)
    , TimeSource (..)
    ) where

import Cardano.Ledger.Address (AccountAddress (..), AccountId (..))
import Cardano.Ledger.Api.Tx (bodyTxL)
import Cardano.Ledger.Api.Tx.Body (outputsTxBodyL)
import Cardano.Ledger.Api.Tx.Out (addrTxOutL, valueTxOutL)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.BaseTypes qualified as Ledger
import Cardano.Ledger.Credential (Credential (ScriptHashObj))
import Cardano.Ledger.Mary.Value (MaryValue (..), MultiAsset (..))
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Control.Monad.Except (ExceptT (..), runExceptT, throwError)
import Control.Tracer (nullTracer)
import Data.Bifunctor (first)
import Data.Bifunctor qualified
import Data.ByteString qualified as BS
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (toList)
import Data.List (partition, unfoldr)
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
import Singular.Registry.TimeSource (TimeSource (..))

{- | Every exchange and local raw time read carries its acquisition identity.
Authorization headers are removed before an observation leaves this module.
-}
data ProviderEvent
    = SessionOpened SessionId Network
    | SessionClosed SessionId
    | RawExchange SessionId Client.RawRequest Client.Exchange
    | RawTime SessionId TimeSource
    | RawTimeFailure SessionId ReadFailure

{- | Scope effects are explicit. Pure State implementations keep their open
session set and events in State; IO implementations release on exceptions.
-}
data ProviderRuntime m = ProviderRuntime
    { scopedSession
        :: forall a. (SessionId -> m a) -> (SessionId -> m ()) -> m a
    , sessionOpen :: SessionId -> m Bool
    , recordEvent :: ProviderEvent -> m ()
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

A 'referencedOutputs' read makes at most 2 * ceiling(n/b) exchanges for n
distinct references and batch width b (the policy read's width): one
@utxo_info@ and one @tx_info@ per batch, and no address listing, so the
count does not depend on what else the addresses hold.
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
                                    loadSource
                            Right <$> action (session identity source)
                        )
                        (recordEvent runtime . SessionClosed)
        , submitTx = \network signed ->
            if network /= configured
                then pure (SubmitWrongNetwork configured network)
                else do
                    -- The shared signed-only raw submitter is the allowlisted
                    -- transport composition. Submission is outside a read scope.
                    result <- Client.submitTx client signed
                    pure $ case result of
                        Left failure -> SubmitFailed (Text.pack (show failure))
                        Right (Client.SubmitAccepted key) -> SubmitAccepted key
                        Right (Client.SubmitRefused reason) -> SubmitRefused reason
        }
  where
    timeEvent identity = either (RawTimeFailure identity) (RawTime identity)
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
            localTime = pure $ do
                TimeSource manifest genesis eras <- source
                let Network magic = configured
                first NetworkTimeRefusal $
                    fmap
                        (`Evidenced` Nothing)
                        (validateNetworkTime magic manifest genesis eras)
            readHistory asset range = do
                open <- sessionOpen runtime identity
                if not open
                    then pure (Left (HistoryReadFailure (ReleasedSession identity)))
                    else
                        fmap
                            (fmap (guardStream identity))
                            (assetHistory scopedClient asset range)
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
                , inclusion =
                    guarded identity
                        . fmap (fmap (`Evidenced` Nothing))
                        . inclusionOf scopedClient
                , referencedOutputs =
                    guarded identity
                        . fmap (fmap (`Evidenced` Nothing))
                        . runExceptT
                        . referencedOutputsOf scopedClient
                }
    guarded identity action = do
        open <- sessionOpen runtime identity
        if open then action else pure (Left (ReleasedSession identity))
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
                    (nextBlock stream)
            else pure (Left (HistoryReadFailure (ReleasedSession identity)))

backendFailure :: Client.ClientFailure -> ReadFailure
backendFailure = BackendReadFailure . Text.pack . show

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
    HoldingAsset asset -> fetch (Client.assetUtxos client [asset]) >>= mergeOutputs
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
        produced <- mergeOutputs (concatMap Wire.txInfoOutputs infos)
        case lookup reference produced of
            Nothing -> throwError (MissingOutput reference)
            Just output -> do
                current <-
                    fetch (Client.addressUtxos client [output ^. addrTxOutL])
                        >>= mergeOutputs
                case lookup reference current of
                    Nothing -> throwError (MissingOutput reference)
                    Just actual | actual /= output -> throwError (ConflictingOutput reference)
                    Just _ -> pure [(reference, output)]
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
mergeOutputs = fmap Map.toAscList . foldl step (pure Map.empty)
  where
    step accumulated (reference, output) = do
        known <- accumulated
        case Map.lookup reference known of
            Just other | other /= output -> throwError (ConflictingOutput reference)
            _ -> pure (Map.insert reference output known)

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

{- | Several output references answered together, in batches of at most
'batchWidth' distinct references. Per batch, one @utxo_info@ call names
which references the service reports unspent, and one @tx_info@ call
carries the outputs of the transactions that produced them, decoded as the
exact read decodes them. A reference the service reports spent, or does not
know, is missing. A reference reported unspent whose transaction or output
the same service then does not give is the service contradicting itself: a
backend failure, not a missing reference. Outputs of one batch that name
one reference twice with different content refuse as 'ConflictingOutput',
as the exact read refuses them.
-}
referencedOutputsOf
    :: (Monad m)
    => Client.Koios m
    -> NonEmpty TxIn
    -> ExceptT ReadFailure m ReferencedOutputs
referencedOutputsOf client references = do
    answered <-
        traverse answerBatch (inBatchesOf (batchWidth client) distinct)
    pure
        ReferencedOutputs
            { liveOutputs = concatMap fst answered
            , missingReferences = concatMap snd answered
            }
  where
    distinct = Set.toAscList (Set.fromList (NE.toList references))
    fetch = ExceptT . fmap (first backendFailure)
    answerBatch asked = do
        rows <- fetch (Client.utxoInfo client asked)
        let unspent =
                Set.fromList
                    [ Wire.utxoInfoReference row
                    | row <- rows
                    , not (Wire.utxoInfoSpent row)
                    ]
            (candidates, missing) =
                partition (`Set.member` unspent) (NE.toList asked)
        case NE.nonEmpty (nubOrd [key | TxIn key _ <- candidates]) of
            Nothing -> pure ([], missing)
            Just producers -> do
                transactions <-
                    fetch (Client.txInfo client (NE.toList producers))
                produced <-
                    Map.fromList
                        <$> mergeOutputs (concatMap Wire.txInfoOutputs transactions)
                live <- traverse (outputOf produced) candidates
                pure (live, missing)
    outputOf produced candidate = case Map.lookup candidate produced of
        Just output -> pure (candidate, output)
        Nothing ->
            throwError
                ( BackendReadFailure
                    ( "utxo_info reports "
                        <> Text.pack (show candidate)
                        <> " unspent and tx_info gives no such output"
                    )
                )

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
