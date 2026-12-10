{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Reader
Description : Application-neutral conclusions from a registry reader's observations
License     : Apache-2.0

The classification and its order implement
@SingularApplicationHeld.readNeutralKey@. Active custody does not interpret
the application's datum. Terminal and never-registered conclusions require
a recognised state and a leaf read against that state's root.

Observations are explicit inputs. Their producer owns completeness and the
authentication of the trie root; constructing an observation asserts neither.
No network, file, clock or mutable resource is accessed by classification.
The trie library's proofs are assumed sound.
-}
module Singular.Reader
    ( ReaderRequest (..)
    , ReaderRead (..)
    , ReaderReadName (..)
    , ReaderUnavailable (..)
    , ReaderRefusal (..)
    , ReaderObservation (..)
    , ReaderState (..)
    , NeutralReaderAnswer (..)
    , readNeutralKey
    , readNeutralKeyFromSession
    , recognizeReaderState
    ) where

import Cardano.Crypto.Hash (hashFromBytes, hashToBytes)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Api.Scripts.Data
    ( Datum (..)
    , binaryDataToData
    , getPlutusData
    )
import Cardano.Ledger.Api.Tx.Out
    ( addrTxOutL
    , datumTxOutL
    , valueTxOutL
    )
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value
    ( MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Data.ByteString (ByteString)
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Lens.Micro ((^.))

import Singular.Registry.ContractTable
    ( ApplicationIdentity (..)
    , ContractTable
    , applicationOf
    )
import Singular.Registry.Evidence (Evidenced (..))
import Singular.Registry.Ledger (ConwayEra, Root (..), TxOut)
import Singular.Registry.LedgerProvider
    ( Network
    , OutputQuery (..)
    , ReadFailure (..)
    , Session (..)
    )
import Singular.Registry.TrieState qualified as Trie
import Singular.State.Lineage (registryAsset, registryTrieState)
import Singular.State.Preimage
    ( activeTokenName
    , configurationTokenName
    , locatorTokenName
    , stateTokenName
    )
import Singular.State.Records
    ( configurationTerms
    , decodeLocatorDatum
    , decodeStateDatum
    )

-- | The address's network and registry identity, and the caller's key.
data ReaderRequest = ReaderRequest
    { requestedNetwork :: Network
    , readerRegistry :: Trie.RegistryIdentity
    , readerKey :: ByteString
    }
    deriving stock (Eq, Show)

-- | A complete empty answer is distinct from an unavailable observation.
data ReaderRead a
    = ReadMissing
    | ReadFailed Text
    | ReadIncomplete Text
    | Complete a
    deriving stock (Eq, Show)

-- | The observation an unavailable answer names.
data ReaderReadName
    = NetworkRead
    | ActiveOutputsRead
    | LocatorRead
    | ConfigurationRead
    | StateRead
    | TrieRead
    deriving stock (Eq, Show)

-- | The model's unavailable reasons, preserving the provider's explanation.
data ReaderUnavailable
    = Missing
    | Failed Text
    | Incomplete Text
    | LocatorNotFound
    | LocatorAmbiguous
    | LocatorNotRecognized
    | ConfigurationNotFound
    | ConfigurationAmbiguous
    | ConfigurationNotRecognized
    | -- | A record of the configuration with a negative term: no configuration
      ConfigurationNegativeTerm
    | StateNotFound
    | StateAmbiguous
    | StateNotRecognized
    | TrieRootMismatch
    deriving stock (Eq, Show)

-- | Refused evidence never becomes a conclusion about absence.
data ReaderRefusal
    = WrongNetwork Network Network
    | UnknownStatePolicy ByteString
    | ForeignStatePolicy ByteString ByteString
    | LocatorForeignApplication ByteString ByteString
    | LocatorOpeningMismatch Trie.RegistryIdentity
    | ConfigurationOtherTransaction TxId TxId
    | TokenOutsideApplicationCustody TxIn Addr
    | ConflictingEvidence
    deriving stock (Eq, Show)

{- | The model's observations in ledger representations. Complete asset answers
list every output that holds the asked token: the active token of the request,
the registry's locator, the application's configuration token and the registry's
state token. The trie observation contains its authenticated root and the result
of looking up this request's key. It is supplied only after the selected state's
history has been replayed.
-}
data ReaderObservation = ReaderObservation
    { observedNetwork :: ReaderRead Network
    , observedRelease :: Maybe ApplicationIdentity
    , observedActiveOutputs :: ReaderRead [(TxIn, TxOut ConwayEra)]
    , observedLocator :: ReaderRead [(TxIn, TxOut ConwayEra)]
    , observedConfiguration :: ReaderRead [(TxIn, TxOut ConwayEra)]
    , observedState :: ReaderRead [(TxIn, TxOut ConwayEra)]
    , observedTrie :: ReaderRead (Root, Trie.Leaf)
    }
    deriving stock (Eq, Show)

-- | The selected state output and the root the key was read against.
data ReaderState = ReaderState
    { readerStateOutput :: (TxIn, TxOut ConwayEra)
    , readerStateRoot :: Root
    }
    deriving stock (Eq, Show)

-- | Singular's conclusions, before the application interprets active custody.
data NeutralReaderAnswer
    = Active (TxIn, TxOut ConwayEra)
    | Terminal ReaderState
    | NeverRegistered ReaderState
    | Unavailable ReaderReadName ReaderUnavailable
    | Refused ReaderRefusal
    deriving stock (Eq, Show)

{- | Classify in the frozen model's order: network, release, active token,
then, only when the complete asset answer is empty, the registry's locator, its
configuration, its state and the trie. The active name is derived from the
registry identity and key, never accepted as input; an active answer needs only
the holding.
-}
readNeutralKey
    :: ReaderRequest -> ReaderObservation -> NeutralReaderAnswer
readNeutralKey request observed =
    withRead NetworkRead (observedNetwork observed) $ \served ->
        if served /= requestedNetwork request
            then Refused (WrongNetwork (requestedNetwork request) served)
            else case observedRelease observed of
                Nothing -> Refused (UnknownStatePolicy policyBytes)
                Just release
                    | policyBytes /= appliedStatePolicy release ->
                        Refused (ForeignStatePolicy policyBytes (appliedStatePolicy release))
                    | otherwise ->
                        withRead ActiveOutputsRead (observedActiveOutputs observed) $ \case
                            [pair@(reference, output)]
                                | activeQuantity output /= 1 -> Refused ConflictingEvidence
                                | credential output /= Just (applicationScript release)
                                    || credential output == Just policyBytes ->
                                    Refused
                                        (TokenOutsideApplicationCustody reference (output ^. addrTxOutL))
                                | otherwise -> Active pair
                            [] -> readLocator release
                            _ -> Refused ConflictingEvidence
  where
    registry@(Trie.RegistryIdentity (Trie.StatePolicyId policyBytes) stateName) = readerRegistry request
    activeQuantity output = case registryAsset registry of
        Nothing -> 0
        Just (policy, _) ->
            let MaryValue _ (MultiAsset assets) = output ^. valueTxOutL
            in  Map.findWithDefault
                    0
                    (activeTokenName registry (readerKey request))
                    (Map.findWithDefault Map.empty policy assets)
    readLocator release = withRead LocatorRead (observedLocator observed) $ \case
        [] -> Unavailable LocatorRead LocatorNotFound
        _ : _ : _ -> Unavailable LocatorRead LocatorAmbiguous
        [(reference, output)] -> case recognizeReaderLocator release registry output of
            Nothing -> Unavailable LocatorRead LocatorNotRecognized
            Just (seed, application)
                | application /= applicationPolicy release ->
                    Refused
                        (LocatorForeignApplication application (applicationPolicy release))
                | stateName /= stateTokenName seed application ->
                    Refused (LocatorOpeningMismatch registry)
                | otherwise -> readConfiguration release reference
    readConfiguration release locatorReference =
        withRead ConfigurationRead (observedConfiguration observed) $ \case
            [] -> Unavailable ConfigurationRead ConfigurationNotFound
            _ : _ : _ -> Unavailable ConfigurationRead ConfigurationAmbiguous
            [(reference, output)]
                | ConfigurationNegative <-
                    classifyReaderConfiguration release registry output ->
                    Unavailable ConfigurationRead ConfigurationNegativeTerm
                | not (recognizeReaderConfiguration release registry output) ->
                    Unavailable ConfigurationRead ConfigurationNotRecognized
                | txIdOf reference /= txIdOf locatorReference ->
                    Refused
                        ( ConfigurationOtherTransaction
                            (txIdOf locatorReference)
                            (txIdOf reference)
                        )
                | otherwise -> readState release
    readState release = withRead StateRead (observedState observed) $ \case
        [] -> Unavailable StateRead StateNotFound
        _ : _ : _ -> Unavailable StateRead StateAmbiguous
        [pair] -> case recognizeReaderState release registry pair of
            Nothing -> Unavailable StateRead StateNotRecognized
            Just root -> withRead TrieRead (observedTrie observed) $ \(actualRoot, leaf) ->
                if root /= actualRoot
                    then Unavailable TrieRead TrieRootMismatch
                    else
                        let state = ReaderState pair root
                        in  case leaf of
                                Trie.Unknown -> NeverRegistered state
                                Trie.Terminal -> Terminal state
                                _ -> Refused ConflictingEvidence

txIdOf :: TxIn -> TxId
txIdOf (TxIn txid _) = txid

{- | Recognise the state's exact script credential, no stake credential, policy,
single unit asset and inline root datum, as @recognizeReaderState@ in the Lean
model does.
-}
recognizeReaderState
    :: ApplicationIdentity
    -> Trie.RegistryIdentity
    -> (TxIn, TxOut ConwayEra)
    -> Maybe Root
recognizeReaderState release registry@(Trie.RegistryIdentity (Trie.StatePolicyId policy) _) (_, output)
    | policy /= appliedStatePolicy release
        || credential output /= Just policy
        || not (stakeless output) =
        Nothing
    | otherwise = do
        (pid, name) <- registryAsset registry
        let MaryValue _ assets = output ^. valueTxOutL
        if assets /= MultiAsset (Map.singleton pid (Map.singleton name 1))
            then Nothing
            else case output ^. datumTxOutL of
                Datum binary ->
                    Root <$> decodeStateDatum (getPlutusData (binaryDataToData binary))
                _ -> Nothing

{- | Recognise the locator of a registry: the state script's address with no
stake credential, only the locator token, and an inline locator datum, whose
seed and application are returned.
-}
recognizeReaderLocator
    :: ApplicationIdentity
    -> Trie.RegistryIdentity
    -> TxOut ConwayEra
    -> Maybe (TxIn, ByteString)
recognizeReaderLocator release registry output = do
    (pid, _) <- registryAsset registry
    let MaryValue _ assets = output ^. valueTxOutL
        locator = locatorTokenName registry
    if credential output == Just (appliedStatePolicy release)
        && stakeless output
        && assets == MultiAsset (Map.singleton pid (Map.singleton locator 1))
        then case output ^. datumTxOutL of
            Datum binary -> decodeLocatorDatum (getPlutusData (binaryDataToData binary))
            _ -> Nothing
        else Nothing

-- | What the reader makes of the one output that may be the configuration.
data ConfigurationVerdict
    = -- | The record of the configuration: five natural terms.
      ConfigurationRecognized
    | {- | The record, at the application's address with its token, with a
      negative term: no configuration, and the terms are natural numbers
      -}
      ConfigurationNegative
    | -- | Anything else
      ConfigurationForeign
    deriving stock (Eq, Show)

{- | Classify the configuration of a registry under the published application:
the application's own address with no stake credential, only the configuration
token and an inline datum that is the record of the five terms, each a natural
number.
-}
classifyReaderConfiguration
    :: ApplicationIdentity
    -> Trie.RegistryIdentity
    -> TxOut ConwayEra
    -> ConfigurationVerdict
classifyReaderConfiguration release registry output =
    case policyIdOf (applicationPolicy release) of
        Nothing -> ConfigurationForeign
        Just pid ->
            let MaryValue _ assets = output ^. valueTxOutL
                token = configurationTokenName registry
                placed =
                    credential output == Just (applicationPolicy release)
                        && stakeless output
                        && assets == MultiAsset (Map.singleton pid (Map.singleton token 1))
            in  case output ^. datumTxOutL of
                    Datum binary
                        | placed
                        , Just terms <-
                            configurationTerms (getPlutusData (binaryDataToData binary)) ->
                            if any (< 0) terms
                                then ConfigurationNegative
                                else ConfigurationRecognized
                    _ -> ConfigurationForeign

-- | The output is the configuration of the registry.
recognizeReaderConfiguration
    :: ApplicationIdentity
    -> Trie.RegistryIdentity
    -> TxOut ConwayEra
    -> Bool
recognizeReaderConfiguration release registry output =
    classifyReaderConfiguration release registry output
        == ConfigurationRecognized

policyIdOf :: ByteString -> Maybe PolicyID
policyIdOf bytes = PolicyID . ScriptHash <$> hashFromBytes bytes

credential :: TxOut ConwayEra -> Maybe ByteString
credential output = case output ^. addrTxOutL of
    Addr _ (ScriptHashObj (ScriptHash h)) _ -> Just (hashToBytes h)
    _ -> Nothing

-- | The output's address has no stake credential.
stakeless :: TxOut ConwayEra -> Bool
stakeless output = case output ^. addrTxOutL of
    Addr _ _ StakeRefNull -> True
    _ -> False

withRead
    :: ReaderReadName
    -> ReaderRead a
    -> (a -> NeutralReaderAnswer)
    -> NeutralReaderAnswer
withRead name observed use = case observed of
    ReadMissing -> Unavailable name Missing
    ReadFailed why -> Unavailable name (Failed why)
    ReadIncomplete why -> Unavailable name (Incomplete why)
    Complete value -> use value

-- | Collect neutral reader evidence serially within the caller's session.
readNeutralKeyFromSession
    :: (Monad m)
    => Session w m
    -> ContractTable
    -> ReaderRequest
    -> m NeutralReaderAnswer
readNeutralKeyFromSession session table request = do
    network <- providerRead <$> servedNetwork session
    let observed =
            ReaderObservation
                network
                release
                ReadMissing
                ReadMissing
                ReadMissing
                ReadMissing
                ReadMissing
    advance observed
  where
    registry@(Trie.RegistryIdentity (Trie.StatePolicyId policyBytes) _) = readerRegistry request
    release = applicationOf table policyBytes
    -- classify, and when the next read is the one missing, make it and classify again
    advance observed = case readNeutralKey request observed of
        Unavailable ActiveOutputsRead Missing -> case registryAsset registry of
            Nothing -> pure (Refused ConflictingEvidence)
            Just (policy, _) -> do
                active <-
                    providerRead
                        <$> outputs
                            session
                            (HoldingAsset (policy, activeTokenName registry (readerKey request)))
                advance observed{observedActiveOutputs = active}
        Unavailable LocatorRead Missing -> case registryAsset registry of
            Nothing -> pure (Refused ConflictingEvidence)
            Just (policy, _) -> do
                found <-
                    providerRead
                        <$> outputs session (HoldingAsset (policy, locatorTokenName registry))
                advance observed{observedLocator = found}
        Unavailable ConfigurationRead Missing -> case release >>= policyIdOf . applicationPolicy of
            Nothing -> pure (Refused ConflictingEvidence)
            Just policy -> do
                found <-
                    providerRead
                        <$> outputs
                            session
                            (HoldingAsset (policy, configurationTokenName registry))
                advance observed{observedConfiguration = found}
        Unavailable StateRead Missing -> case registryAsset registry of
            Nothing -> pure (Refused ConflictingEvidence)
            Just asset -> do
                found <- providerRead <$> outputs session (HoldingAsset asset)
                advance observed{observedState = found}
        Unavailable TrieRead Missing -> case (release, observedState observed) of
            (Just published, Complete [pair]) ->
                case recognizeReaderState published registry pair of
                    Nothing -> pure (Unavailable StateRead StateNotRecognized)
                    Just root -> do
                        let selection =
                                Trie.TrieSelection
                                    registry
                                    ( Trie.StatePoint
                                        (sessionId session)
                                        (sessionBinding session)
                                        (fst pair)
                                    )
                                    root
                        replayed <- Trie.withTrieState (registryTrieState session) selection $ \snapshot -> do
                            leaf <- Trie.leafAt snapshot (readerKey request)
                            pure ((Trie.trieRoot snapshot,) <$> leaf)
                        pure $ case replayed of
                            Left failure -> Unavailable TrieRead (Failed (T.pack (show failure)))
                            Right (Left failure) -> Unavailable TrieRead (Failed (T.pack (show failure)))
                            Right (Right evidence) -> readNeutralKey request observed{observedTrie = Complete evidence}
            _ -> pure (Unavailable StateRead StateNotRecognized)
        answer -> pure answer

providerRead :: Either ReadFailure (Evidenced w a) -> ReaderRead a
providerRead = either (ReadFailed . reason) (Complete . value)
  where
    reason (BackendReadFailure why) = why
    reason failure = T.pack (show failure)
