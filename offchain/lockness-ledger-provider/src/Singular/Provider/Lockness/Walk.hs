{-# LANGUAGE DataKinds #-}
{-# LANGUAGE GADTs #-}

{- |
Module      : Singular.Provider.Lockness.Walk
Description : The path of a unique token, with every output a step names
License     : Apache-2.0

haskell-lockness walks the token's outputs back from the live one; this
module reads where that walk starts, rebuilds each transaction from the
material the provider supplies and resolves the outputs it spends and
references from their creating transactions. A transaction a transaction
read has answered is not asked for again in the same walk.
-}
module Singular.Provider.Lockness.Walk
    ( walkPath
    ) where

import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx (bodyTxL, isValidTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    , referenceInputsTxBodyL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.Binary (decCBOR, decodeFullAnnotator)
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (unless)
import Control.Monad.Except
    ( ExceptT (..)
    , liftEither
    , runExceptT
    , throwError
    )
import Control.Monad.IO.Class (liftIO)
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (toList)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Lens.Micro ((^.))
import Lockness.Seam.Capability (needNothing)
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Provider (Provider (..))
import Lockness.Seam.Reader
    ( At
    , ProfileRefusal
    , ReadRefusal
    , Reader
    , profileOf
    , withProvider
    )
import Lockness.Seam.Reader qualified as R
import Lockness.Seam.UniqueToken
    ( WalkAnswer (..)
    , WalkEnd (..)
    , WalkRefusal (..)
    , WalkStart (..)
    , WalkStep (..)
    , walkUniqueToken
    )
import Singular.Provider.Lockness.Convert
import Singular.Provider.Lockness.Stand (standing)
import Singular.Registry.LedgerProvider
    ( Asset
    , HistoricalTransaction (..)
    , HistoryFailure (..)
    , Outputs
    , PathEnd (..)
    , ReadFailure (..)
    , TokenPath (..)
    )

{- | The walk of the token from its live output at @at@ to the newest of the
checkpoints on its path, or to its mint.
-}
walkPath
    :: Provider
    -> O.Network
    -> O.ReadAt
    -> (ProfileRefusal -> ReadFailure)
    -> (ReadRefusal -> ReadFailure)
    -> Asset
    -> [TxIn]
    -> IO (Either HistoryFailure TokenPath)
walkPath provider network at unacquired failed asset checkpoints = do
    seen <- newIORef Map.empty
    made <-
        withProvider needNothing network (remembering seen provider) $
            \reader -> case standing (profileOf reader) at of
                Nothing ->
                    pure . Left . HistoryWalkRefused $
                        "the provider holds no named point"
                Just here ->
                    runExceptT (walk failed reader here asset checkpoints)
    pure $ case made of
        Left refusal -> Left (HistoryReadFailure (unacquired refusal))
        Right walked -> walked

walk
    :: (ReadRefusal -> ReadFailure)
    -> Reader p
    -> At p
    -> Asset
    -> [TxIn]
    -> ExceptT HistoryFailure IO TokenPath
walk failed reader here asset checkpoints = do
    live <-
        reading failed $
            R.outputs reader here (O.QueryAsset (toAsset asset))
    start <- case map O.entryInput (O.answerValue live) of
        [] -> refused "no live output holds the token"
        [one] -> pure one
        _ -> refused "several live outputs hold the token"
    walked <-
        ExceptT $
            first (walkFailure failed)
                <$> walkUniqueToken
                    reader
                    (toAsset asset)
                    (FromOutput start)
                    (map toInput checkpoints)
    end <- case walkEnd walked of
        Intersection input ->
            CheckpointMet <$> named (fromInput input)
        NoIntersection -> pure MintReached
    steps <- resolve failed reader (walkSteps walked)
    pure TokenPath{pathEnd = end, pathSteps = steps}
  where
    refused = throwError . HistoryWalkRefused
    named = liftEither . first HistoryWalkRefused

reading
    :: (ReadRefusal -> ReadFailure)
    -> IO (Either ReadRefusal answer)
    -> ExceptT HistoryFailure IO answer
reading failed =
    ExceptT . fmap (first (HistoryReadFailure . failed))

walkFailure
    :: (ReadRefusal -> ReadFailure) -> WalkRefusal -> HistoryFailure
walkFailure failed = \case
    TransactionNotSupplied key
        | Right identity <- fromTxId key ->
            HistoryTransactionUnavailable identity
    ReaderRefused refusal -> HistoryReadFailure (failed refusal)
    refusal ->
        HistoryWalkRefused
            ("the walk is refused: " <> Text.pack (show refusal))

-- | The steps with their transactions decoded and outputs resolved.
resolve
    :: (ReadRefusal -> ReadFailure)
    -> Reader p
    -> [WalkStep]
    -> ExceptT HistoryFailure IO [HistoricalTransaction]
resolve failed reader steps = do
    decoded <- liftEither (traverse decodeStep steps)
    let wanted =
            nubOrd
                [ key
                | (_, _, tx) <- decoded
                , TxIn key _ <- spentBy tx <> referencedBy tx
                ]
    created <- case NE.nonEmpty wanted of
        Nothing -> pure Map.empty
        Just keys -> do
            answer <-
                reading failed $
                    R.transactions reader (NE.map toTxId keys)
            liftEither $
                fmap (Map.fromList . concat) . traverse producedBy $
                    zip (toList keys) (toList (O.answerValue answer))
    liftEither (traverse (historical created) decoded)
  where
    decodeStep step = do
        key <- first HistoryWalkRefused (fromTxId (stepTransaction step))
        let material = stepMaterial step
        tx <- decodeMaterial key material
        pure (key, transactionBytes material, tx)
    producedBy (key, found) = case found of
        O.TransactionNotFound ->
            Left (HistoryTransactionUnavailable key)
        O.TransactionFound material ->
            createdBy <$> decodeMaterial key material
    historical created (key, bytes, tx) = do
        let resolved =
                traverse
                    ( \reference ->
                        maybe
                            ( Left
                                ( HistoryReadFailure
                                    (MissingOutput reference)
                                )
                            )
                            (Right . (,) reference)
                            (Map.lookup reference created)
                    )
        spent <- resolved (spentBy tx)
        references <- resolved (referencedBy tx)
        pure
            HistoricalTransaction
                { historicalId = key
                , historicalCbor = bytes
                , historicalTx = tx
                , spentOutputs = spent
                , referenceOutputs = references
                , createdOutputs = createdBy tx
                , scriptValid = valid tx
                }

{- | The inputs a transaction spent: its inputs, or its collateral when its
scripts failed.
-}
spentBy, referencedBy :: ConwayTx -> [TxIn]
spentBy tx
    | valid tx = Set.toAscList (tx ^. bodyTxL . inputsTxBodyL)
    | otherwise =
        Set.toAscList (tx ^. bodyTxL . collateralInputsTxBodyL)
referencedBy tx =
    Set.toAscList (tx ^. bodyTxL . referenceInputsTxBodyL)

valid :: ConwayTx -> Bool
valid tx = tx ^. isValidTxL == IsValid True

{- | The outputs a transaction created: its outputs, or its collateral
return when its scripts failed.
-}
createdBy :: ConwayTx -> Outputs
createdBy tx
    | valid tx = zipWith at [0 ..] regular
    | otherwise = case tx ^. bodyTxL . collateralReturnTxBodyL of
        SNothing -> []
        SJust output ->
            [at (fromIntegral (length regular)) output]
  where
    regular = toList (tx ^. bodyTxL . outputsTxBodyL)
    at index output = (TxIn (txIdTx tx) (TxIx index), output)

-- | The bytes of a transaction as a block's four parts make it.
transactionBytes :: O.TxMaterial -> ByteString
transactionBytes
    ( O.TxMaterial
            (O.TransactionBody body)
            (O.WitnessSet witnesses)
            auxiliary
            isValid
        ) =
        BS.concat
            [ BS.singleton 0x84
            , body
            , witnesses
            , BS.singleton (if isValid then 0xf5 else 0xf4)
            , maybe
                (BS.singleton 0xf6)
                (\(O.AuxiliaryData bytes) -> bytes)
                auxiliary
            ]

-- | The transaction of the material, which must be the one named.
decodeMaterial
    :: TxId -> O.TxMaterial -> Either HistoryFailure ConwayTx
decodeMaterial key material = do
    tx <-
        first (mismatch . Text.pack . show) $
            decodeFullAnnotator
                (eraProtVerHigh @ConwayEra)
                "ConwayTx"
                decCBOR
                (LBS.fromStrict (transactionBytes material))
    unless (txIdTx tx == key) $
        Left (mismatch "the transaction supplied is not the one named")
    pure tx
  where
    mismatch :: Text -> HistoryFailure
    mismatch = HistoryMaterialMismatch key

{- | The provider, answering a transaction it has already given from what it
gave: the walk and the resolution of outputs ask for no transaction twice.
-}
remembering
    :: IORef (Map O.TxId O.TransactionResult) -> Provider -> Provider
remembering seen provider =
    provider
        { providerTransactions = \request@(O.TransactionsRequest network ids) -> do
            known <- readIORef seen
            let answer at found =
                    O.OperationAnswer
                        { O.answerNetwork = network
                        , O.answerAt = at
                        , O.answerValue =
                            NE.map
                                ( \key ->
                                    Map.findWithDefault
                                        O.TransactionNotFound
                                        key
                                        found
                                )
                                ids
                        , O.answerWitness = ()
                        }
            case NE.nonEmpty (NE.filter (`Map.notMember` known) ids) of
                Nothing -> pure (Right (answer O.AtTip known))
                Just unknown
                    | length unknown == length ids -> do
                        answered <- providerTransactions provider request
                        liftIO (mapM_ (remember ids) answered)
                        pure answered
                    | otherwise -> do
                        answered <-
                            providerTransactions
                                provider
                                (O.TransactionsRequest network unknown)
                        case answered of
                            Right given
                                | O.answerNetwork given == network
                                , length (O.answerValue given)
                                    == length unknown -> do
                                    remember unknown given
                                    Right . answer (O.answerAt given)
                                        <$> readIORef seen
                            other -> pure other
        }
  where
    remember keys given =
        modifyIORef' seen . Map.union . Map.fromList $
            zip (toList keys) (toList (O.answerValue given))
