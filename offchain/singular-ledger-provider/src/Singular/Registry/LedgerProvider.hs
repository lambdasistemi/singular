{-# LANGUAGE RankNTypes #-}

{- |
Module      : Singular.Registry.LedgerProvider
Description : Generic ledger capabilities over the consumer's effect
License     : Apache-2.0

Capabilities supply raw Conway facts and generic reconstruction material.
They neither interpret registry commands nor assert verification or snapshot
binding. One acquisition identifies all reads used to prepare a transaction.
-}
module Singular.Registry.LedgerProvider
    ( LedgerProvider (..)
    , Session (..)
    , Network (..)
    , ChainPoint (..)
    , Acquisition (..)
    , AcquireFailure (..)
    , ReadFailure (..)
    , WithheldText (..)
    , SubmitResult (..)
    , OutputQuery (..)
    , MintRecord (..)
    , Outputs
    , ReferencedOutputs (..)
    , Asset
    , TipObservation (..)
    , HistoryFailure (..)
    , HistoricalTransaction (..)
    , ArchivedTransaction (..)
    , TransactionLookup (..)
    , spentInputsOf
    , createdOutputsOf
    , PathEnd (..)
    , TokenPath (..)
    , InclusionStatus (..)
    ) where

import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx (bodyTxL, isValidTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out (TxOut)
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (PParams)
import Cardano.Ledger.Hashes (ScriptHash)
import Cardano.Ledger.Mary.Value (AssetName, PolicyID)
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Slotting.Slot (SlotNo)
import Cardano.Tx.Ledger (ConwayTx)
import Control.Exception (Exception)
import Control.Tracer (Tracer)
import Data.ByteString (ByteString)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Word (Word32, Word64)
import GHC.Generics (Generic)
import Lens.Micro ((^.))
import Singular.Registry.Evidence
    ( Evidenced
    , SessionBinding
    , SessionId
    )
import Singular.Registry.Ledger (Addr)
import Singular.Registry.NetworkTime (NetworkTime, NetworkTimeFailure)
import Singular.Registry.Signing (SignedTx)
import Singular.Registry.Trace (Evaluation, ReadEvent)

-- | Explicit network magic; no process-global network choice.
newtype Network = Network Word32 deriving stock (Eq, Ord, Show)

-- | A requested chain point. It does not establish a binding by observation.
data ChainPoint = Genesis | At SlotNo ByteString
    deriving stock (Eq, Show)

-- | Acquisition always names its network.
data Acquisition = Latest Network | AtPoint Network ChainPoint
    deriving stock (Eq, Show)

-- | Named acquisition refusal, distinct from an empty query result.
data AcquireFailure
    = WrongNetwork Network Network
    | PointNotSupported ChainPoint
    | AcquisitionReadFailure ReadFailure
    deriving stock (Eq, Show)

instance Exception AcquireFailure

{- | Words that may hold text the chain service sent or a local path. A caller
reads them; 'show' never writes them, so no receipt or trace made from a
failure can carry them.
-}
newtype WithheldText = WithheldText
    { withheldText :: Text
    }
    deriving stock (Eq)

instance Show WithheldText where
    show _ = "<not published>"

-- | Read refusals retain the missing/conflicting identity or backend reason.
data ReadFailure
    = ReleasedSession SessionId
    | MissingOutput TxIn
    | ConflictingOutput TxIn
    | BackendReadFailure Text
    | -- | the provider refused this read as unavailable, in its own words
      ProviderUnavailable WithheldText
    | NetworkTimeRefusal NetworkTimeFailure
    deriving stock (Eq, Show, Generic)

instance Exception ReadFailure

-- | Signed submission's actual backend outcome.
data SubmitResult
    = SubmitAccepted TxId
    | {- | The ledger refused the transaction at the first answer: it is
      not on chain through this submission.
      -}
      SubmitRefused Text
    | SubmitFailed Text
    | SubmitWrongNetwork Network Network
    | {- | The outcome is not known: the transaction may or may not be on
      chain, as when an attempt got no answer and a later attempt was
      refused. The reason is in words. Never a refusal.
      -}
      SubmitUncertain Text
    deriving stock (Eq, Show)

-- | Exact output references and full ledger outputs.
type Outputs = [(TxIn, TxOut ConwayEra)]

{- | The answer to asking for several output references at once: each
distinct asked reference is either live, with its full ledger output, or
missing. Together the two fields name every distinct asked reference exactly
once. A missing reference is a fact about the chain, never a read failure.
-}
data ReferencedOutputs = ReferencedOutputs
    { liveOutputs :: Outputs
    -- ^ Unspent asked references with their outputs, ascending by reference
    , missingReferences :: [TxIn]
    {- ^ Asked references with no live output (spent, or of a transaction or
    index the provider does not know), ascending
    -}
    }
    deriving stock (Eq, Show)

-- | A ledger asset, independent of registry interpretation.
type Asset = (PolicyID, AssetName)

-- | Nonempty composed queries; an absent exact reference refuses by name.
data OutputQuery
    = AtAddress Addr
    | HoldingAsset Asset
    | -- | Every live output holding any asset under this policy, once.
      HoldingPolicy PolicyID
    | AtTxIn TxIn
    | {- | Live outputs carrying this reference script. An empty answer
      means not found by this provider, never not on chain; a consumer
      checks each candidate's script itself.
      -}
      CarryingReferenceScript ScriptHash
    | AnyOf (NonEmpty OutputQuery)
    | AllOf (NonEmpty OutputQuery)
    deriving stock (Eq, Show)

{- | How an asset came to be: the transaction that minted it, every input
that transaction spent, and the asset's current total supply.
-}
data MintRecord = MintRecord
    { mintTransaction :: TxId
    , mintSpentInputs :: [TxIn]
    , mintSupply :: Integer
    }
    deriving stock (Eq, Show)

-- | Latest observed block facts, with raw POSIX seconds independent of slots.
data TipObservation = TipObservation
    { observedSlot :: SlotNo
    , observedHash :: ByteString
    , observedHeight :: Word64
    , observedBlockTime :: Word64
    }
    deriving stock (Eq, Show)

-- | A walk refuses incomplete or inconsistent reconstruction material.
data HistoryFailure
    = HistoryReadFailure ReadFailure
    | HistoryMaterialMismatch TxId Text
    | {- | A transaction on the token's path, or one that created an output a
      step spends or references, that the provider does not supply.
      -}
      HistoryTransactionUnavailable TxId
    | -- | The walk of the token has no answer, with the reason in words.
      HistoryWalkRefused Text
    deriving stock (Eq, Show)

instance Exception HistoryFailure

{- | A transaction the provider's archive holds, read by its exact id: the
complete bytes as served, those bytes decoded, and the script-validity flag
the bytes carry. The decoded transaction's id is the asked id. Its spent and
referenced outputs are not resolved; that is the token-path read.
-}
data ArchivedTransaction = ArchivedTransaction
    { archivedId :: TxId
    , archivedCbor :: ByteString
    , archivedTx :: ConwayTx
    , archivedScriptValid :: Bool
    }
    deriving stock (Eq, Show)

{- | What the provider's archive answers for one asked id. Not holding an id
says only that this archive does not hold it; it never proves that the
transaction does not exist, and it is an entry, not a refusal.
-}
data TransactionLookup
    = HeldByArchive ArchivedTransaction
    | -- | the archive holds no transaction under this id
      NotHeldByArchive TxId
    deriving stock (Eq, Show)

{- | Complete CBOR plus resolved inputs, references and outputs, with validity.
These are reconstruction material, without an evidence verdict.
-}
data HistoricalTransaction = HistoricalTransaction
    { historicalId :: TxId
    , historicalCbor :: ByteString
    , historicalTx :: ConwayTx
    , spentOutputs :: Outputs
    , referenceOutputs :: Outputs
    , createdOutputs :: Outputs
    , scriptValid :: Bool
    }

{- | The inputs a transaction spent, in ledger order: its inputs, or its
collateral when its scripts failed.
-}
spentInputsOf :: ConwayTx -> [TxIn]
spentInputsOf tx
    | tx ^. isValidTxL == IsValid True =
        Set.toAscList (tx ^. bodyTxL . inputsTxBodyL)
    | otherwise =
        Set.toAscList (tx ^. bodyTxL . collateralInputsTxBodyL)

{- | The outputs a transaction created: its outputs, or, when its scripts
failed, its collateral return at the index after them.
-}
createdOutputsOf :: ConwayTx -> [(TxIn, TxOut ConwayEra)]
createdOutputsOf tx
    | tx ^. isValidTxL == IsValid True = zipWith at [0 ..] regular
    | otherwise = case tx ^. bodyTxL . collateralReturnTxBodyL of
        SNothing -> []
        SJust output ->
            [at (fromIntegral (length regular)) output]
  where
    regular = toList (tx ^. bodyTxL . outputsTxBodyL)
    at index output = (TxIn (txIdTx tx) (TxIx index), output)

-- | Where the walk of a token's path ended.
data PathEnd
    = {- | The newest of the caller's checkpoints that is on the path: the
      first step spends it, and there is no step when it holds the token now.
      -}
      CheckpointMet TxIn
    | -- | No checkpoint was on the path: the first step mints the token.
      MintReached
    deriving stock (Eq, Show)

{- | The path of a token that exists once: the transactions after the end,
oldest first. Each step after the first spends the output holding the token
that the step before it created, and every output a step names is the chain's.
-}
data TokenPath = TokenPath
    { pathEnd :: PathEnd
    , pathSteps :: [HistoricalTransaction]
    }

{- | Where a transaction sits on the provider's chain: found, with the
chain point of the block that carries it and a confirmation count, or
not found. Nothing else: no inference from outputs.
-}
data InclusionStatus
    = -- | the chain point of the block carrying it, and its confirmations
      IncludedAt ChainPoint Word64
    | -- | this provider does not know the transaction
      NotOnChain
    deriving stock (Eq, Show)

-- | Facts consumed within one acquired scope and its named network.
data Session w m = Session
    { sessionNetwork :: Network
    , sessionId :: SessionId
    , sessionBinding :: SessionBinding
    , sessionTracer :: Tracer m ReadEvent
    {- ^ Where the local services report what they do under this session:
    the tracer of the scope that acquired it
    -}
    , sessionEvaluated :: Evaluation -> m ()
    {- ^ Where the local evaluator records the outcome of each evaluation under
    this session, typed: the build that owns the session reads it to say
    whether its scripts failed. Not a tracer: nothing renders it.
    -}
    , servedNetwork :: m (Either ReadFailure (Evidenced w Network))
    -- ^ Read the network the provider serves, independently of acquisition settings.
    , outputs :: OutputQuery -> m (Either ReadFailure (Evidenced w Outputs))
    , protocolParameters
        :: m (Either ReadFailure (Evidenced w (PParams ConwayEra)))
    , tipObservation :: m (Either ReadFailure (Evidenced w TipObservation))
    , networkTime :: m (Either ReadFailure (Evidenced w NetworkTime))
    , scriptRegistered
        :: ScriptHash -> m (Either ReadFailure (Evidenced w Bool))
    {- ^ Whether the stake credential of the script is registered. A stake
    address the service has never seen is answered @False@, the answer of
    haskell-lockness's provider; it is not a failure.
    -}
    , mintRecord
        :: Asset -> m (Either ReadFailure (Evidenced w (Maybe MintRecord)))
    -- ^ No record for an asset the provider does not know
    , tokenPath :: Asset -> [TxIn] -> m (Either HistoryFailure TokenPath)
    {- ^ The path of a token that exists once, from the newest of the
    given references on it, or from its mint, to the output holding it
    -}
    , inclusion
        :: [TxId] -> m (Either ReadFailure (Evidenced w [InclusionStatus]))
    {- ^ Where each named transaction sits on this provider's chain, in
    the order asked: found with the chain point of its block and a
    confirmation count, or not found. A failure is a named read failure.
    -}
    , transactions
        :: NonEmpty TxId
        -> m (Either HistoryFailure (NonEmpty TransactionLookup))
    {- ^ The transactions of the asked ids, each by its exact id, in this
    session: one lookup per asked position, in the asked order; an id asked
    twice is answered at both positions. An id the provider's archive does
    not hold is a 'NotHeldByArchive' entry and never fails the other
    entries; it is not a proof that the transaction does not exist. A
    provider refusal, an unavailable provider and a released session refuse
    the whole read as 'HistoryReadFailure'; an answer of the wrong length or
    with a body that is not the asked id's refuses the whole read the same
    way, and bytes that do not decode as a Conway transaction of the asked
    id refuse it as 'HistoryMaterialMismatch'. No entry is returned with a
    refusal.
    -}
    , referencedOutputs
        :: NonEmpty TxIn
        -> m (Either ReadFailure (Evidenced w ReferencedOutputs))
    {- ^ Every distinct asked reference answered once, in this session:
    live with its output exactly when @outputs (AtTxIn r)@ answers it, missing
    exactly when that read refuses @MissingOutput r@. A missing reference
    never refuses the read; any other refusal (released session, backend
    failure, conflicting output) refuses the whole read by its name.
    -}
    }

-- | Reading and signed submission in the caller's monad and witness domain.
data LedgerProvider w m = LedgerProvider
    { acquire
        :: forall a
         . Acquisition -> (Session w m -> m a) -> m (Either AcquireFailure a)
    , submitTx :: Network -> SignedTx -> m SubmitResult
    }
