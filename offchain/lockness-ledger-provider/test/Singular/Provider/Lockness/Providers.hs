{- |
Module      : Singular.Provider.Lockness.Providers
Description : Provider values over a recorded provider, for cases Koios cannot make
License     : Apache-2.0

haskell-lockness's Koios backend holds no named point, so the cases that need
one (a point session, a view that expires, a transaction the archive does not
supply) are provider values built over the recorded answers: they pass every
request to the recorded provider at the tip and change only what the case is
about.
-}
module Singular.Provider.Lockness.Providers
    ( tracing
    , holding
    , restating
    , refusing
    , withoutTransaction
    , answeringTransactions
    , holdingTransactions
    , archiveAnswer
    , materialOf
    , lockTxId
    , Asked (..)
    ) where

import Cardano.Crypto.Hash.Class (hashToBytes)
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx
    ( auxDataTxL
    , bodyTxL
    , isValidTxL
    , txIdTx
    , witsTxL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..))
import Cardano.Ledger.Binary (EncCBOR, serialize')
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Hashes (extractHash)
import Cardano.Ledger.TxIn qualified as Ledger
import Cardano.Tx.Ledger (ConwayTx)
import Data.ByteString (ByteString)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NE
import Lens.Micro ((^.))
import Lockness.Seam.Objects
import Lockness.Seam.Provider (Provider (..))

-- | One request a provider received: the point it named, when it can name one.
data Asked = Asked
    { askedOperation :: OperationName
    , askedAt :: Maybe ReadAt
    }
    deriving stock (Eq, Show)

-- | The provider with every request it receives recorded, oldest first.
tracing :: Provider -> IO (Provider, IO [Asked])
tracing p = do
    seen <- newIORef []
    let note operation at = modifyIORef' seen (Asked operation at :)
    pure (traced note p, reverse <$> readIORef seen)

traced
    :: (OperationName -> Maybe ReadAt -> IO ())
    -> Provider
    -> Provider
traced note p =
    Provider
        { providerOutputs = \r ->
            note OperationOutputs (Just (outputsAt r))
                >> providerOutputs p r
        , providerProtocolParameters = \r ->
            note
                OperationProtocolParameters
                (Just (protocolParametersAt r))
                >> providerProtocolParameters p r
        , providerNetworkTime = \r ->
            note OperationNetworkTime (Just (networkTimeAt r))
                >> providerNetworkTime p r
        , providerScriptRegistered = \r ->
            note
                OperationScriptRegistered
                (Just (scriptRegisteredAt r))
                >> providerScriptRegistered p r
        , providerMintRecord = \r ->
            note OperationMintRecord (Just (mintRecordAt r))
                >> providerMintRecord p r
        , providerHistory = \r ->
            note OperationHistory (Just (historyAt r))
                >> providerHistory p r
        , providerInclusion = \r ->
            note OperationInclusion (Just (inclusionAt r))
                >> providerInclusion p r
        , providerTransactions = \r ->
            note OperationTransactions Nothing
                >> providerTransactions p r
        , providerLineage = \r ->
            note OperationLineage Nothing >> providerLineage p r
        , providerTip = \r ->
            note OperationTip Nothing >> providerTip p r
        , providerServedNetwork = \r ->
            note OperationServedNetwork Nothing
                >> providerServedNetwork p r
        , providerProfile = \r ->
            note OperationProfile Nothing >> providerProfile p r
        , providerPoints = \r ->
            note OperationPoints Nothing >> providerPoints p r
        }

{- | A provider that binds points and holds the given one, while the
reference says so. A state read at it is answered by the provider at the tip
and says the point; a state read at any other point, or at it once it is no
longer held, is refused @unavailable-point@. A read at the tip is passed
through.
-}
holding :: ChainPoint -> IORef Bool -> Provider -> Provider
holding point held p =
    p
        { providerProfile =
            fmap
                ( fmap
                    ( \answer ->
                        answer
                            { answerValue =
                                (answerValue answer)
                                    { profileBindsPoints = True
                                    }
                            }
                    )
                )
                . providerProfile p
        , providerOutputs = \(OutputsRequest n at q) ->
            bound n at (\t -> providerOutputs p (OutputsRequest n t q))
        , providerProtocolParameters = \(ProtocolParametersRequest n at) ->
            bound n at $ \t ->
                providerProtocolParameters p (ProtocolParametersRequest n t)
        , providerScriptRegistered = \(ScriptRegisteredRequest n at s) ->
            bound n at $ \t ->
                providerScriptRegistered p (ScriptRegisteredRequest n t s)
        , providerMintRecord = \(MintRecordRequest n at a) ->
            bound n at $ \t ->
                providerMintRecord p (MintRecordRequest n t a)
        , providerInclusion = \(InclusionRequest n at ids) ->
            bound n at $ \t ->
                providerInclusion p (InclusionRequest n t ids)
        }
  where
    bound
        :: Network
        -> ReadAt
        -> ( ReadAt
             -> IO (Either Refusal (OperationAnswer value witness))
           )
        -> IO (Either Refusal (OperationAnswer value witness))
    bound network at run = case at of
        AtTip -> run AtTip
        AtPoint asked -> do
            current <- readIORef held
            if current && asked == point
                then
                    fmap
                        (fmap (\answer -> answer{answerAt = at}))
                        (run AtTip)
                else
                    pure . Left . RefuseUnavailablePoint $
                        UnavailablePointRefusal network asked

-- | Every operation but the profile is refused with the refusal.
refusing :: Refusal -> Provider -> Provider
refusing refusal p =
    p
        { providerOutputs = no
        , providerProtocolParameters = no
        , providerNetworkTime = no
        , providerScriptRegistered = no
        , providerMintRecord = no
        , providerHistory = no
        , providerInclusion = no
        , providerTransactions = no
        , providerLineage = no
        , providerTip = no
        , providerServedNetwork = no
        }
  where
    no :: request -> IO (Either Refusal answer)
    no _ = pure (Left refusal)

-- | The provider answers @not found@ for one transaction of the archive.
withoutTransaction :: TxId -> Provider -> Provider
withoutTransaction missing p =
    p
        { providerTransactions = \r@(TransactionsRequest _ ids) ->
            fmap (fmap (mask ids)) (providerTransactions p r)
        }
  where
    mask
        :: NonEmpty TxId
        -> TransactionsAnswer
        -> TransactionsAnswer
    mask ids answer =
        answer
            { answerValue =
                NE.zipWith
                    ( \asked found ->
                        if asked == missing
                            then TransactionNotFound
                            else found
                    )
                    ids
                    (answerValue answer)
            }

{- | The provider states the given point on every @outputs@ answer, whatever
point was asked.
-}
restating :: ReadAt -> Provider -> Provider
restating stated p =
    p
        { providerOutputs =
            fmap (fmap (\answer -> answer{answerAt = stated}))
                . providerOutputs p
        }

{- | The provider answers every transaction read with what the function makes
of the asked ids, whatever the archive holds: a stand-in for an answer the
service got wrong.
-}
answeringTransactions
    :: (NonEmpty TxId -> NonEmpty TransactionResult)
    -> Provider
    -> Provider
answeringTransactions answered p =
    p
        { providerTransactions = \(TransactionsRequest network ids) ->
            pure . Right $
                OperationAnswer
                    { answerNetwork = network
                    , answerAt = AtTip
                    , answerValue = answered ids
                    , answerWitness = ()
                    }
        }

-- | The four parts of a transaction as a block carries them.
materialOf :: ConwayTx -> TxMaterial
materialOf tx =
    TxMaterial
        (TransactionBody (bytes (tx ^. bodyTxL)))
        (WitnessSet (bytes (tx ^. witsTxL)))
        ( case tx ^. auxDataTxL of
            SNothing -> Nothing
            SJust auxiliary -> Just (AuxiliaryData (bytes auxiliary))
        )
        (tx ^. isValidTxL == IsValid True)
  where
    bytes :: (EncCBOR a) => a -> ByteString
    bytes = serialize' (eraProtVerHigh @ConwayEra)

-- | A transaction id as haskell-lockness names it.
lockTxId :: Ledger.TxId -> TxId
lockTxId (Ledger.TxId key) = TxId (hashToBytes (extractHash key))

-- | The archive holds exactly these transactions, and answers the rest not found.
holdingTransactions :: [ConwayTx] -> Provider -> Provider
holdingTransactions held =
    answeringTransactions (NE.map (archiveAnswer held))

-- | What an archive holding exactly these transactions answers for one id.
archiveAnswer :: [ConwayTx] -> TxId -> TransactionResult
archiveAnswer held key =
    maybe
        TransactionNotFound
        TransactionFound
        (lookup key [(lockTxId (txIdTx tx), materialOf tx) | tx <- held])
