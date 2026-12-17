{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE TupleSections #-}

{- |
Module      : Singular.Registry.ReaderSpec
Description : The neutral reader against the executable Lean reader's answers
License     : Apache-2.0

The corpus is exported by ReaderCorpusMain and replayed by both native Lean
readers in the model gate. Expected answers are read from that export. The
bridge gives abstract identities concrete ledger bytes, using the existing
preimage producer for the two hashed roles. It does not decide an answer.
These observations test classification, not a connected ledger lifecycle.
-}
module Singular.Registry.ReaderSpec (spec, readerRows) where

import Control.Monad (forM_, when, (>=>))
import Data.Aeson
    ( FromJSON
    , Object
    , Value (..)
    , eitherDecodeFileStrict'
    , encode
    , object
    , parseJSON
    , withObject
    , (.:)
    , (.:?)
    , (.=)
    )
import Data.Aeson.Key (Key)
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as BL
import Data.ByteString.Short qualified as SBS
import Data.Map.Strict qualified as Map
import Data.Maybe (catMaybes, fromMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Lens.Micro ((&), (.~), (^.))
import PlutusCore.Data qualified as PLC
import System.Environment (lookupEnv)
import Test.Hspec

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Api.Scripts.Data
    ( Datum (..)
    , binaryDataToData
    , getPlutusData
    )
import Cardano.Ledger.Api.Tx.Out (datumTxOutL, mkBasicTxOut)
import Cardano.Ledger.BaseTypes
    ( Network (Testnet)
    , TxIx (..)
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (ScriptHash (..), unsafeMakeSafeHash)
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))

import Singular.Reader qualified as R
import Singular.Registry.ContractTable
    ( ApplicationIdentity (..)
    , parseContractTable
    )
import Singular.Registry.Evidence (Evidenced (..))
import Singular.Registry.Ledger (ConwayEra, Root (..), TxOut)
import Singular.Registry.LedgerProvider qualified as LP
import Singular.Registry.StubSession (stubSession)
import Singular.Registry.TrieState qualified as Trie
import Singular.Registry.TxBuilder.Internal (mkInlineDatum)
import Singular.State.Lineage (registryAsset)
import Singular.State.Preimage
    ( activeTokenName
    , approvalName
    , configurationTokenName
    , locatorTokenName
    , stateTokenName
    , terminationPreimage
    )
import Singular.State.Records (locatorDatum, stateDatum)

spec :: Spec
spec = describe "reading a key from complete or unavailable evidence" $ do
    rows <- runIO readerRows
    it "has more than one independently exported observation" $
        length rows `shouldSatisfy` (> 1)
    forM_ rows $ \(name, request, observed, expected) ->
        it (T.unpack name) $
            R.readNeutralKey request observed `shouldBe` expected
    configurationRows rows
    locatorIndexRows rows
    describe "provider refusals" $ do
        let kinds cohort =
                Set.fromList
                    [ kind
                    | (_, _, _, answer) <- cohort
                    , Just kind <- [providerRefusalKind answer]
                    ]
            selected =
                filter
                    (\(_, _, observation, answer) -> sessionRefusal observation answer)
                    rows
        it "keeps every native refusal class that precedes trie replay" $
            kinds selected `shouldBe` kinds rows
        forM_ rows $ \(name, request, observed, expected) ->
            when (sessionRefusal observed expected) $
                it ("preserves " <> T.unpack name <> " through the session adapter") $ do
                    table <-
                        either (fail . T.unpack) pure $
                            parseContractTable $
                                BL.toStrict $
                                    encode $
                                        object
                                            [ "rows" .= ([] :: [Value])
                                            , "applications" .= maybe [] pure (R.observedRelease observed)
                                            ]
                    let session =
                            stubSession
                                { LP.servedNetwork = pure (providerAnswer (R.observedNetwork observed))
                                , LP.outputs = \query ->
                                    if precedesOutputs expected
                                        then
                                            fail "reader queried outputs before its network and release checks"
                                        else case query of
                                            LP.HoldingAsset asset ->
                                                pure (answerFor request observed asset)
                                            _ -> fail "reader scanned an address for a refusal"
                                , LP.tokenPath = \_ _ -> fail "reader read history for a custody refusal"
                                }
                    R.readNeutralKeyFromSession session table request
                        `shouldReturn` expected
        forM_ [R.NetworkRead, R.ActiveOutputsRead, R.LocatorRead] $ \readName ->
            it
                ("names a failed " <> show readName <> " without concluding absence")
                $ do
                    (_, request, observed, _) <- case rows of
                        first : _ -> pure first
                        [] -> fail "empty native corpus"
                    table <-
                        either (fail . T.unpack) pure $
                            parseContractTable $
                                BL.toStrict $
                                    encode $
                                        object
                                            [ "rows" .= ([] :: [Value])
                                            , "applications" .= maybe [] pure (R.observedRelease observed)
                                            ]
                    let failed = Left (LP.BackendReadFailure "read unavailable")
                        session =
                            stubSession
                                { LP.servedNetwork =
                                    pure $
                                        if readName == R.NetworkRead
                                            then failed
                                            else providerAnswer (R.observedNetwork observed)
                                , LP.outputs = \case
                                    LP.HoldingAsset asset
                                        | asset == activeAssetOf request ->
                                            pure
                                                ( if readName == R.ActiveOutputsRead
                                                    then failed
                                                    else Right (Evidenced [] Nothing)
                                                )
                                        | asset == locatorAssetOf request ->
                                            pure failed
                                    _ -> pure failed
                                }
                    R.readNeutralKeyFromSession session table request
                        `shouldReturn` R.Unavailable readName (R.Failed "read unavailable")

{- | The locator names the output it was created from by a ledger index of 16
bits: an index outside the range is no output, and is not read as the one it
would wrap to.
-}
locatorIndexRows
    :: [(Text, R.ReaderRequest, R.ReaderObservation, R.NeutralReaderAnswer)]
    -> Spec
locatorIndexRows rows = describe
    "the locator names its seed by an index in the ledger's range"
    $ do
        let widen by datum = case datum of
                PLC.Constr 1 [PLC.Constr 0 [hash, PLC.I index], application] ->
                    PLC.Constr 1 [PLC.Constr 0 [hash, PLC.I (index + by)], application]
                _ -> error "not a locator datum"
            locatorWith by (request, observed) = case R.observedLocator observed of
                R.Complete [(reference, output)] ->
                    case output ^. datumTxOutL of
                        Datum binary ->
                            R.readNeutralKey
                                request
                                observed
                                    { R.observedLocator =
                                        R.Complete
                                            [ withDatum
                                                (widen by (getPlutusData (binaryDataToData binary)))
                                                (reference, output)
                                            ]
                                    }
                        _ -> error "the locator has no inline datum"
                _ -> error "the active read has no one locator"
        it "reads the locator that names its seed in range (the control)" $ do
            (request, observed, concluded) <- activeRead rows
            locatorWith 0 (request, observed) `shouldBe` concluded
        forM_ [65536, 65537, 2 ^ (40 :: Int)] $ \by ->
            it
                ( "refuses an index "
                    <> show by
                    <> " beyond the genuine one, which would wrap to it"
                )
                $ do
                    (request, observed, _) <- activeRead rows
                    locatorWith by (request, observed)
                        `shouldBe` R.Unavailable R.LocatorRead R.LocatorNotRecognized

-- | The datum of a configuration: five integers in one record.
configurationRecord :: [Integer] -> PLC.Data
configurationRecord terms = PLC.Constr 0 [PLC.Constr 0 (map PLC.I terms)]

-- | The output with another inline datum.
withDatum
    :: PLC.Data -> (TxIn, TxOut ConwayEra) -> (TxIn, TxOut ConwayEra)
withDatum datum (reference, output) =
    (reference, output & datumTxOutL .~ mkInlineDatum datum)

{- | A complete read that reaches the configuration and concludes: the evidence the
rows below alter in one place.
-}
activeRead
    :: [(Text, R.ReaderRequest, R.ReaderObservation, R.NeutralReaderAnswer)]
    -> IO (R.ReaderRequest, R.ReaderObservation, R.NeutralReaderAnswer)
activeRead rows =
    case [ (request, observed, answer)
         | (_, request, observed, answer) <- rows
         , concluded answer
         , R.Complete [_] <- [R.observedConfiguration observed]
         , R.Complete [_] <- [R.observedLocator observed]
         ] of
        first : _ -> pure first
        [] ->
            fail
                "the corpus holds no read that reaches the configuration and concludes"
  where
    concluded = \case
        R.Terminal _ -> True
        R.NeverRegistered _ -> True
        _ -> False

configurationRows
    :: [(Text, R.ReaderRequest, R.ReaderObservation, R.NeutralReaderAnswer)]
    -> Spec
configurationRows rows = describe "the configuration is recognised by its record" $ do
    let alter request observed datum =
            case R.observedConfiguration observed of
                R.Complete [output] ->
                    R.readNeutralKey
                        request
                        observed
                            { R.observedConfiguration = R.Complete [withDatum datum output]
                            }
                _ -> error "the active read has no one configuration"
        valid = [13, 1, 20, 30, 1]
        negative = R.Unavailable R.ConfigurationRead R.ConfigurationNegativeTerm
        unrecognised = R.Unavailable R.ConfigurationRead R.ConfigurationNotRecognized
    it "reads the record of five natural terms" $ do
        (request, observed, concluded) <- activeRead rows
        alter request observed (configurationRecord valid)
            `shouldBe` concluded
    it "reads every term at zero (the boundary)" $ do
        (request, observed, concluded) <- activeRead rows
        alter request observed (configurationRecord (replicate 5 0))
            `shouldBe` concluded
    forM_
        ( zip
            [0 :: Int ..]
            [ "registration cost"
            , "minimum tip"
            , "process time"
            , "retract time"
            , "booking width"
            ]
        )
        $ \(index, name) ->
            forM_ [-1, -2000000, -(2 ^ (63 :: Int))] $ \value ->
                it
                    ( "refuses a "
                        <> name
                        <> " of "
                        <> show value
                        <> " in an otherwise valid record"
                    )
                    $ do
                        (request, observed, _) <- activeRead rows
                        alter
                            request
                            observed
                            ( configurationRecord
                                (take index valid <> [value] <> drop (index + 1) valid)
                            )
                            `shouldBe` negative
    it
        "refuses an inline datum that is no record, at the address, with the token, in the transaction of the locator"
        $ do
            (request, observed, _) <- activeRead rows
            forM_
                [ PLC.I 7
                , PLC.Constr 0 []
                , PLC.Constr 0 [PLC.Constr 0 (map PLC.I (take 4 valid))]
                , PLC.Constr 0 [PLC.Constr 0 (map PLC.I valid <> [PLC.I 1])]
                , PLC.Constr 0 [PLC.Constr 0 (PLC.B "x" : map PLC.I (drop 1 valid))]
                , PLC.Constr 1 [PLC.Constr 0 (map PLC.I valid)]
                ]
                $ \datum -> alter request observed datum `shouldBe` unrecognised

sessionRefusal :: R.ReaderObservation -> R.NeutralReaderAnswer -> Bool
sessionRefusal observed answer = case answer of
    R.Refused R.ForeignStatePolicy{} -> False
    R.Refused R.LocatorForeignApplication{} -> True
    R.Refused R.LocatorOpeningMismatch{} -> True
    R.Refused R.ConfigurationOtherTransaction{} -> True
    R.Refused _ ->
        precedesOutputs answer || case R.observedActiveOutputs observed of
            R.Complete (_ : _) -> True
            _ -> False
    R.Unavailable readName R.Failed{} -> readName /= R.TrieRead
    R.Unavailable R.StateRead R.StateNotFound -> True
    R.Unavailable R.StateRead R.StateAmbiguous -> True
    R.Unavailable R.StateRead R.StateNotRecognized -> True
    R.Unavailable _ R.Missing -> False
    R.Unavailable R.LocatorRead _ -> True
    R.Unavailable R.ConfigurationRead _ -> True
    _ -> False

providerRefusalKind :: R.NeutralReaderAnswer -> Maybe Text
providerRefusalKind = \case
    R.Refused R.WrongNetwork{} -> Just "wrong network"
    R.Refused R.UnknownStatePolicy{} -> Just "unknown state policy"
    R.Refused R.TokenOutsideApplicationCustody{} -> Just "token outside application custody"
    R.Refused R.ConflictingEvidence -> Just "conflicting evidence"
    R.Unavailable R.NetworkRead R.Failed{} -> Just "failed network read"
    R.Unavailable R.ActiveOutputsRead R.Failed{} -> Just "failed active read"
    R.Unavailable R.StateRead R.Failed{} -> Just "failed state read"
    R.Unavailable R.LocatorRead R.Failed{} -> Just "failed locator read"
    R.Unavailable R.LocatorRead R.LocatorNotFound -> Just "locator not found"
    R.Unavailable R.LocatorRead R.LocatorAmbiguous -> Just "locator ambiguous"
    R.Unavailable R.LocatorRead R.LocatorNotRecognized -> Just "locator not recognised"
    R.Refused R.LocatorForeignApplication{} -> Just "locator names another application"
    R.Refused R.LocatorOpeningMismatch{} -> Just "locator opening mismatch"
    R.Unavailable R.ConfigurationRead R.Failed{} -> Just "failed configuration read"
    R.Unavailable R.ConfigurationRead R.ConfigurationNotFound -> Just "configuration not found"
    R.Unavailable R.ConfigurationRead R.ConfigurationAmbiguous -> Just "configuration ambiguous"
    R.Unavailable R.ConfigurationRead R.ConfigurationNotRecognized -> Just "configuration not recognised"
    R.Unavailable R.ConfigurationRead R.ConfigurationNegativeTerm -> Just "configuration with a negative term"
    R.Refused R.ConfigurationOtherTransaction{} -> Just "configuration from another transaction"
    R.Unavailable R.StateRead R.StateAmbiguous -> Just "state ambiguous"
    R.Unavailable R.StateRead R.StateNotFound -> Just "state not found"
    R.Unavailable R.StateRead R.StateNotRecognized -> Just "unrecognised state"
    _ -> Nothing

precedesOutputs :: R.NeutralReaderAnswer -> Bool
precedesOutputs = \case
    R.Refused R.WrongNetwork{} -> True
    R.Refused R.UnknownStatePolicy{} -> True
    R.Unavailable R.NetworkRead _ -> True
    _ -> False

-- | A provider failure remains a failure; this fixture cannot manufacture a missing read.
providerAnswer
    :: R.ReaderRead a -> Either LP.ReadFailure (Evidenced w a)
providerAnswer (R.Complete value) = Right (Evidenced value Nothing)
providerAnswer (R.ReadFailed why) = Left (LP.BackendReadFailure why)
providerAnswer (R.ReadIncomplete why) = Left (LP.BackendReadFailure why)
providerAnswer R.ReadMissing = Left (LP.BackendReadFailure "fixture has no answer")

-- | Native Lean observations translated to ledger identities, with native answers.
readerRows
    :: IO
        [(Text, R.ReaderRequest, R.ReaderObservation, R.NeutralReaderAnswer)]
readerRows = do
    path <-
        fromMaybe "../models/singular-application-held/reader-corpus.json"
            <$> lookupEnv "SINGULAR_READER_CORPUS"
    decoded <- eitherDecodeFileStrict' path :: IO (Either String [Value])
    either fail pure (decoded >>= parseEither (traverse rowOf))

type ModelAsset = (Integer, Integer)
type Bridge = Map.Map ModelAsset LP.Asset

rowOf
    :: Value
    -> Parser
        (Text, R.ReaderRequest, R.ReaderObservation, R.NeutralReaderAnswer)
rowOf = withObject "exported reader story" $ \row -> do
    query <- row .: "query"
    withObject
        "reader query"
        ( \q -> do
            request <- q .: "request"
            bridge <- bridgeOf q
            asked <- requestOf bridge request
            observed <- q .: "observation" >>= observationOf bridge asked q
            expected <- row .: "neutralAnswer" >>= answerOf bridge asked q
            (,,,)
                <$> row .: "name"
                <*> pure asked
                <*> pure observed
                <*> pure expected
        )
        query

requestOf :: Bridge -> Value -> Parser R.ReaderRequest
requestOf bridge = withObject "reader request" $ \o ->
    R.ReaderRequest . LP.Network
        <$> o .: "network"
        <*> (o .: "registry" >>= registryWith bridge)
        <*> (bytes 8 <$> o .: "key")

-- | The registry as the bridge names its state token, else as raw bytes
registryWith :: Bridge -> Value -> Parser Trie.RegistryIdentity
registryWith bridge v = do
    (policy, name) <- modelAsset v
    raw <- registryOf v
    pure $ case Map.lookup (policy, name) bridge of
        Just (_, concrete) ->
            Trie.RegistryIdentity (Trie.StatePolicyId (bytes 28 policy)) concrete
        Nothing -> raw

registryOf :: Value -> Parser Trie.RegistryIdentity
registryOf = withObject "registry" $ \o ->
    Trie.RegistryIdentity . Trie.StatePolicyId . bytes 28
        <$> o .: "policy"
        <*> (AssetName . SBS.toShort . bytes 32 <$> o .: "name")

modelAsset :: Value -> Parser ModelAsset
modelAsset = withObject "model asset" $ \o -> (,) <$> o .: "policy" <*> o .: "name"

assetOf :: Bridge -> Value -> Parser LP.Asset
assetOf bridge v = do
    key@(p, n) <- modelAsset v
    case Map.lookup key bridge of
        Just asset -> pure asset
        Nothing -> (,) <$> policyOf p <*> pure (AssetName (SBS.toShort (bytes 32 n)))

bridgeOf :: Data.Aeson.Object -> Parser Bridge
bridgeOf q = do
    codes <- q .: "codes"
    hashes <- q .: "hashes"
    states <-
        Map.fromList . catMaybes
            <$> traverse (entry Map.empty True hashes) codes
    others <-
        Map.fromList . catMaybes
            <$> traverse (entry states False hashes) codes
    pure (Map.union states others)
  where
    -- the model policy number of the registry's state script
    requestPolicyNumber = q .: "request" >>= (.: "registry") >>= (.: "policy")
    -- the application the observation's release publishes, as the model's number
    releaseApplication :: Parser (Maybe Integer)
    releaseApplication = do
        obs <- q .: "observation"
        withObject
            "observation"
            ( \ob -> do
                release <- ob .: "release"
                case release of
                    Null -> pure Nothing
                    _ ->
                        withObject "release" (\r -> Just <$> r .: "applicationPolicy") release
            )
            obs
    entry bridge1 phase hashes = withObject "encoding entry" $ \o -> do
        encoded <- o .: "encoded"
        matches <- traverse (hashEntry encoded) hashes
        let name = case catMaybes matches of
                n : _ -> n
                [] -> 0
        preimage <- o .: "preimage"
        (role, fields) <- tagged preimage
        application <- releaseApplication
        statePolicyNumber <- requestPolicyNumber
        if (role == ("state" :: Text)) /= phase
            then pure Nothing
            else
                Just
                    <$> withObject
                        "preimage fields"
                        ( \p -> case role of
                            "state" -> do
                                seed <- p .: "seed" >>= referenceOf
                                applicationNumber <- p .: "application"
                                policy <- policyOf statePolicyNumber
                                pure
                                    ( (statePolicyNumber, name)
                                    , (policy, stateTokenName seed (bytes 28 applicationNumber))
                                    )
                            "locator" -> do
                                regValue <- p .: "registry"
                                reg <- registryWith bridge1 regValue
                                (modelPolicy, _) <- modelAsset regValue
                                policy <- policyOf modelPolicy
                                pure ((modelPolicy, name), (policy, locatorTokenName reg))
                            "applicationConfiguration" -> do
                                regValue <- p .: "registry"
                                reg <- registryWith bridge1 regValue
                                (modelPolicy, _) <- modelAsset regValue
                                let owner = fromMaybe modelPolicy application
                                policy <- policyOf owner
                                pure ((owner, name), (policy, configurationTokenName reg))
                            _ -> do
                                regValue <- p .: "registry"
                                reg <- registryWith bridge1 regValue
                                (modelPolicy, _) <- modelAsset regValue
                                key <- bytes 8 <$> p .: "key"
                                let owner = case role of
                                        "active" -> modelPolicy
                                        "terminationApproval" -> fromMaybe modelPolicy application
                                        _ -> modelPolicy
                                policy <- case role of
                                    "active" -> policyOf modelPolicy
                                    "terminationApproval" -> policyOf owner
                                    _ -> fail "the reader corpus contains an unsupported preimage role"
                                let concrete = case role of
                                        "active" -> activeTokenName reg key
                                        _ -> approvalName (terminationPreimage key reg)
                                pure ((owner, name), (policy, concrete))
                        )
                        fields
    hashEntry encoded = withObject "hash entry" $ \o -> do
        input <- o .: "input" :: Parser [Integer]
        n <- o .: "output"
        pure (if input == encoded then Just n else Nothing)

observationOf
    :: Bridge
    -> R.ReaderRequest
    -> Data.Aeson.Object
    -> Value
    -> Parser R.ReaderObservation
observationOf bridge request q = withObject "reader observation" $ \o ->
    R.ReaderObservation
        <$> (o .: "network" >>= readOf (fmap LP.Network . Data.Aeson.parseJSON))
        <*> (o .: "release" >>= optional releaseOf)
        <*> ( o .: "activeOutputs"
                >>= readOf (Data.Aeson.parseJSON >=> traverse (outputOf bridge))
            )
        <*> ( o .: "locator"
                >>= readOf (Data.Aeson.parseJSON >=> traverse (outputOf bridge))
            )
        <*> ( o .: "configuration"
                >>= readOf (Data.Aeson.parseJSON >=> traverse (outputOf bridge))
            )
        <*> ( o .: "state"
                >>= readOf (Data.Aeson.parseJSON >=> traverse (outputOf bridge))
            )
        <*> (o .: "trie" >>= readOf (trieOf request q))

releaseOf :: Value -> Parser ApplicationIdentity
releaseOf = withObject "published release" $ \o ->
    ApplicationIdentity . bytes 28
        <$> o .: "statePolicy"
        <*> (bytes 28 <$> o .: "applicationPolicy")
        <*> (bytes 28 <$> o .: "applicationCredential")
        <*> pure []
        <*> pure []

readOf :: (Value -> Parser a) -> Value -> Parser (R.ReaderRead a)
readOf parse v = do
    (kind, fields) <- tagged v
    case kind of
        "missing" -> pure R.ReadMissing
        "failed" -> R.ReadFailed <$> field "reason" fields
        "incomplete" -> R.ReadIncomplete <$> field "reason" fields
        "complete" -> R.Complete <$> (field "value" fields >>= parse)
        _ -> fail "unknown reader observation constructor"

trieOf
    :: R.ReaderRequest
    -> Data.Aeson.Object
    -> Value
    -> Parser (Root, Trie.Leaf)
trieOf request q trie = do
    roots <- q .: "roots"
    entries <-
        traverse
            ( withObject "root entry" $ \o -> (,) <$> o .: "trie" <*> o .: "commitment"
            )
            roots
    pairs <- Data.Aeson.parseJSON trie >>= traverse leafPair
    let root = fromMaybe 0 (Prelude.lookup trie entries)
        leaf = fromMaybe Trie.Unknown (Prelude.lookup (R.readerKey request) pairs)
    pure (Root (bytes 32 root), leaf)
  where
    leafPair :: Value -> Parser (ByteString, Trie.Leaf)
    leafPair v = do
        (key, raw) <- Data.Aeson.parseJSON v
        (tag, fields) <- tagged raw
        leaf <- case tag of
            "unknown" -> pure Trie.Unknown
            "known" ->
                field "s" fields >>= \case
                    ("active" :: Text) -> pure Trie.Active
                    "terminal" -> pure Trie.Terminal
                    "absent" -> pure Trie.Absent
                    _ -> fail "unknown leaf state"
            _ -> fail "unknown leaf constructor"
        pure (bytes 8 key, leaf)

outputOf :: Bridge -> Value -> Parser (TxIn, TxOut ConwayEra)
outputOf bridge = withObject "observed output" $ \o -> do
    reference <- o .: "reference" >>= referenceOf
    address <- do
        credentialNumber <- o .: "credential"
        stake <- o .:? "stakingCredential"
        addressWithStake credentialNumber (stake :: Maybe Integer)
    amount <- Coin <$> o .: "lovelace"
    assets <- o .: "assets" >>= traverse assetPair
    datum <- o .: "datum" >>= datumOf
    let value =
            MaryValue
                amount
                ( MultiAsset
                    ( Map.fromListWith
                        (Map.unionWith (+))
                        [(policy, Map.singleton name n) | ((policy, name), n) <- assets]
                    )
                )
        output = mkBasicTxOut address value
    pure
        ( reference
        , maybe output (\d -> output & datumTxOutL .~ mkInlineDatum d) datum
        )
  where
    assetPair v = do
        (raw, quantity) <- Data.Aeson.parseJSON v
        (,quantity) <$> assetOf bridge raw
    datumOf v = do
        (kind, fields) <- tagged v
        case kind of
            "empty" -> pure Nothing
            "root" -> Just . stateDatum . bytes 32 <$> field "commitment" fields
            "locator" -> do
                seed <- field "seed" fields >>= referenceOf
                application <- bytes 28 <$> field "application" fields
                pure (Just (locatorDatum seed application))
            "configuration" -> do
                -- the record of the five terms of the model, in the order the
                -- configuration datum carries them
                terms <- field "parameters" fields
                [cost, tip, process, retract, width] <-
                    traverse
                        (\name -> (terms :: Value) & field name)
                        [ "registrationCost"
                        , "minimumTip"
                        , "processTime"
                        , "retractTime"
                        , "bookingWidth"
                        ]
                pure (Just (configurationRecord [cost, tip, process, retract, width]))
            "application" -> Just . PLC.I <$> field "data" fields
            _ -> fail "unknown observed datum"

answerOf
    :: Bridge
    -> R.ReaderRequest
    -> Data.Aeson.Object
    -> Value
    -> Parser R.NeutralReaderAnswer
answerOf bridge request q v = do
    (kind, fields) <- tagged v
    case kind of
        "active" -> R.Active <$> (field "output" fields >>= outputOf bridge)
        "terminal" -> R.Terminal <$> (field "state" fields >>= stateOf)
        "neverRegistered" -> R.NeverRegistered <$> (field "state" fields >>= stateOf)
        "unavailable" ->
            R.Unavailable
                <$> (field "read" fields >>= readName)
                <*> (field "reason" fields >>= unavailableOf)
        "refused" -> R.Refused <$> (field "reason" fields >>= refusalOf)
        _ -> fail "unknown neutral answer constructor"
  where
    stateOf = withObject "reader state" $ \o -> do
        output <- o .: "output" >>= outputOf bridge
        (root, _) <- o .: "trie" >>= trieOf request q
        pure (R.ReaderState output root)
    readName :: Text -> Parser R.ReaderReadName
    readName = \case
        "network" -> pure R.NetworkRead
        "activeOutputs" -> pure R.ActiveOutputsRead
        "locator" -> pure R.LocatorRead
        "configuration" -> pure R.ConfigurationRead
        "state" -> pure R.StateRead
        "trie" -> pure R.TrieRead
        _ -> fail "unknown read name"
    unavailableOf raw = do
        (kind, fields) <- tagged raw
        case kind of
            "missing" -> pure R.Missing
            "failed" -> R.Failed <$> field "reason" fields
            "incomplete" -> R.Incomplete <$> field "reason" fields
            "locatorNotFound" -> pure R.LocatorNotFound
            "locatorAmbiguous" -> pure R.LocatorAmbiguous
            "locatorNotRecognized" -> pure R.LocatorNotRecognized
            "configurationNotFound" -> pure R.ConfigurationNotFound
            "configurationAmbiguous" -> pure R.ConfigurationAmbiguous
            "configurationNotRecognized" -> pure R.ConfigurationNotRecognized
            "stateNotFound" -> pure R.StateNotFound
            "stateAmbiguous" -> pure R.StateAmbiguous
            "stateNotRecognized" -> pure R.StateNotRecognized
            "trieRootMismatch" -> pure R.TrieRootMismatch
            _ -> fail "unknown unavailable constructor"
    refusalOf raw = do
        (kind, fields) <- tagged raw
        case kind of
            "wrongNetwork" ->
                R.WrongNetwork . LP.Network
                    <$> field "requested" fields
                    <*> (LP.Network <$> field "served" fields)
            "unknownStatePolicy" -> R.UnknownStatePolicy . bytes 28 <$> field "policy" fields
            "foreignStatePolicy" ->
                R.ForeignStatePolicy . bytes 28
                    <$> field "requested" fields
                    <*> (bytes 28 <$> field "published" fields)
            "tokenOutsideApplicationCustody" ->
                R.TokenOutsideApplicationCustody
                    <$> (field "reference" fields >>= referenceOf)
                    <*> (field "credential" fields >>= addressOf)
            "locatorForeignApplication" ->
                R.LocatorForeignApplication . bytes 28
                    <$> field "named" fields
                    <*> (bytes 28 <$> field "published" fields)
            "locatorOpeningMismatch" ->
                R.LocatorOpeningMismatch
                    <$> (field "registry" fields >>= registryWith bridge)
            "configurationOtherTransaction" ->
                R.ConfigurationOtherTransaction . txIdOf32
                    <$> field "locator" fields
                    <*> (txIdOf32 <$> field "configuration" fields)
            "conflictingEvidence" -> pure R.ConflictingEvidence
            _ -> fail "unknown refusal constructor"

referenceOf :: Value -> Parser TxIn
referenceOf = withObject "output reference" $ \o -> do
    tid <- o .: "tx"
    ix <- o .: "index"
    hashed <-
        maybe
            (fail "transaction hash bytes")
            pure
            (hashFromBytes (bytes 32 tid))
    pure (TxIn (TxId (unsafeMakeSafeHash hashed)) (TxIx ix))

txIdOf32 :: Integer -> TxId
txIdOf32 n =
    TxId
        ( unsafeMakeSafeHash
            ( fromMaybe
                (error "transaction hash bytes")
                (hashFromBytes (bytes 32 n))
            )
        )

policyOf :: Integer -> Parser PolicyID
policyOf n =
    PolicyID . ScriptHash
        <$> maybe (fail "policy hash bytes") pure (hashFromBytes (bytes 28 n))

addressWithStake :: Integer -> Maybe Integer -> Parser Addr
addressWithStake n stake = do
    PolicyID script <- policyOf n
    reference <- case stake of
        Nothing -> pure StakeRefNull
        Just s -> do
            PolicyID staking <- policyOf s
            pure (StakeRefBase (ScriptHashObj staking))
    pure (Addr Testnet (ScriptHashObj script) reference)

addressOf :: Integer -> Parser Addr
addressOf n = do
    PolicyID script <- policyOf n
    pure (Addr Testnet (ScriptHashObj script) StakeRefNull)

bytes :: Int -> Integer -> ByteString
bytes width n =
    BS.pack
        [fromInteger (n `div` (256 ^ i) `mod` 256) | i <- [0 .. width - 1]]

tagged :: Value -> Parser (Text, Value)
tagged (String name) = pure (name, Null)
tagged (Object fields) = case KM.toList fields of
    [(key, value)] -> pure (Key.toText key, value)
    _ -> fail "expected exactly one constructor"
tagged _ = fail "expected a constructor"

field :: (Data.Aeson.FromJSON a) => Key -> Value -> Parser a
field name = withObject "constructor fields" (.: name)

optional :: (Value -> Parser a) -> Value -> Parser (Maybe a)
optional _ Null = pure Nothing
optional parse v = Just <$> parse v

-- | The asset the active token of the request is.
activeAssetOf :: R.ReaderRequest -> LP.Asset
activeAssetOf request =
    case registryAsset registry of
        Just (policy, _) -> (policy, activeTokenName registry (R.readerKey request))
        Nothing -> error "the request names a registry without a policy"
  where
    registry = R.readerRegistry request

-- | The asset the locator of the registry is.
locatorAssetOf :: R.ReaderRequest -> LP.Asset
locatorAssetOf request =
    case registryAsset registry of
        Just (policy, _) -> (policy, locatorTokenName registry)
        Nothing -> error "the request names a registry without a policy"
  where
    registry = R.readerRegistry request

-- | The asset the configuration of the registry is, under the observed application.
configurationAssetOf
    :: R.ReaderRequest -> R.ReaderObservation -> Maybe LP.Asset
configurationAssetOf request observed = do
    release <- R.observedRelease observed
    hash <- hashFromBytes (applicationPolicy release)
    pure
        ( PolicyID (ScriptHash hash)
        , configurationTokenName (R.readerRegistry request)
        )

-- | The provider's complete answer for the asset a read asks about.
answerFor
    :: R.ReaderRequest
    -> R.ReaderObservation
    -> LP.Asset
    -> Either LP.ReadFailure (Evidenced w [(TxIn, TxOut ConwayEra)])
answerFor request observed asset
    | Just asset == registryAsset (R.readerRegistry request) =
        providerAnswer (R.observedState observed)
    | asset == locatorAssetOf request =
        providerAnswer (R.observedLocator observed)
    | Just asset == configurationAssetOf request observed =
        providerAnswer (R.observedConfiguration observed)
    | otherwise = providerAnswer (R.observedActiveOutputs observed)
