{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.BrowserProof
Description : Prepare, sign and submit a registry creation from recorded inputs
License     : Apache-2.0

The operations of the experiment, each a call to the library the commands
use. Creating a registry is up to three transactions: one for each validator
that no live output carries yet, then the creation. @prepare@ plans the next
one as the creation command does: the publication of the next missing
validator, or the genesis with the open-datum configuration record.

An answer is one of @missing@ (a request to send and record), @refused@ (why
there is no result) or the fields of the result.
-}
module Singular.BrowserProof
    ( answer
    ) where

import Control.Exception (SomeException, displayException, try)
import Control.Monad.IO.Class (liftIO)
import Control.Monad.Trans.Except
    ( ExceptT (..)
    , runExceptT
    , withExceptT
    )
import Data.Aeson
    ( FromJSON (..)
    , KeyValue
    , Object
    , Value
    , eitherDecode
    , eitherDecodeStrict'
    , encode
    , object
    , withObject
    , (.:)
    , (.=)
    )
import Data.Aeson.Key (fromText)
import Data.Aeson.Types (Parser, parseEither)
import Data.Bifunctor (first)
import Data.ByteString (ByteString)
import Data.ByteString.Lazy qualified as BL
import Data.IORef (newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Map.Strict qualified as Map
import Data.Text (Text)
import Data.Text qualified as T
import Data.Word (Word32)
import Lens.Micro ((^.))

import Cardano.Ledger.Address (Addr, decodeAddrEither)
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..))
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx, witsTxL)
import Cardano.Ledger.Api.Tx.Body (feeTxBodyL)
import Cardano.Ledger.Api.Tx.Wits (rdmrsTxWitsL)
import Cardano.Ledger.BaseTypes (Network (Testnet))
import Cardano.Ledger.Binary
    ( decCBOR
    , decodeFullAnnotator
    , serialize'
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (Script, eraProtVerHigh, hashScript)
import Cardano.Ledger.Hashes (ScriptHash)
import Cardano.Ledger.Mary.Value (PolicyID (..))
import Cardano.Ledger.Plutus.ExUnits (ExUnits (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Codec.Binary.Bech32 qualified as Bech32

import Lockness.Koios.Config (defaultConfig)
import Lockness.Koios.Provider (koiosProviderVia)
import Lockness.Koios.Submit (koiosSubmitterVia)
import Lockness.Seam.Objects qualified as Seam
import Singular.Application.OpenDatum.Requests.Configuration
    ( configurationCreate
    )
import Singular.Application.OpenDatum.Requests.Records
    ( RequestParameters (..)
    )
import Singular.Application.OpenDatum.Requests.Script
    ( RequestScript (..)
    , requestPolicy
    , requestScriptFromBlueprint
    )
import Singular.BrowserProof.Exchange
import Singular.Provider.Lockness (locknessLedgerProvider)
import Singular.Registry.Blueprint (Blueprint)
import Singular.Registry.Deployment (renderOutRef)
import Singular.Registry.Evidence (Evidenced (..), NoWitness)
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider qualified as P
import Singular.Registry.Signing (SignedTx, signTx, signedTx)
import Singular.Registry.StateToken
    ( parseStateToken
    , renderStateToken
    )
import Singular.Registry.TimeSource (TimeSource (..))
import Singular.Registry.TrieState (RegistryIdentity (..))
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , parseSignKey
    , walletFromSignKey
    )
import Singular.State.Assemble
    ( Payer (..)
    , inlineDatumOf
    , resolvePayer
    )
import Singular.State.Genesis (buildGenesis)
import Singular.State.Publication
    ( Publication (..)
    , References (..)
    , planNextReference
    )
import Singular.State.Records (decodeStateDatum)
import Singular.State.Script
    ( ScriptSource (..)
    , StateScript (..)
    , referenceOutputs
    , stateScriptFromBlueprint
    )

-- ---------------------------------------------------------
-- The document
-- ---------------------------------------------------------

-- | What a native command would have read from its files and the network.
data Context = Context
    { contextMagic :: Word32
    , contextTime :: TimeSource
    , contextExchanges :: [Exchange]
    }

instance FromJSON Context where
    parseJSON = withObject "context" $ \o -> do
        magic <- o .: "networkMagic"
        manifest <- hexField o "timeManifestHex" >>= decoded
        genesis <- hexField o "genesisHex"
        eras <- hexField o "eraHistoryHex"
        Context magic (TimeSource manifest genesis eras)
            <$> o .: "exchanges"

hexField :: Object -> Text -> Parser ByteString
hexField o name = o .: fromText name >>= fromHex

decoded :: (FromJSON a) => ByteString -> Parser a
decoded = either fail pure . eitherDecodeStrict'

walletField :: Object -> Parser Wallet
walletField o =
    walletFromSignKey
        <$> o .: "networkMagic"
        <*> (hexField o "signingKeyHex" >>= either fail pure . parseSignKey)

transactionField :: Object -> Parser ConwayTx
transactionField o =
    hexField o "transactionHex"
        >>= either (fail . show) pure
            . decodeFullAnnotator (eraProtVerHigh @ConwayEra) "transaction" decCBOR
            . BL.fromStrict

payerField :: Object -> Parser Addr
payerField o = do
    word <- o .: "payer"
    (_, part) <- either (fail . show) pure (Bech32.decodeLenient word)
    bytes <-
        maybe (fail "not an address") pure (Bech32.dataPartToBytes part)
    either fail pure (decodeAddrEither bytes)

parametersField :: Object -> Parser RequestParameters
parametersField o =
    o .: "parameters" >>= withObject "parameters" fields
  where
    fields p =
        RequestParameters
            <$> p .: "registrationCost"
            <*> p .: "minimumTip"
            <*> p .: "processTime"
            <*> p .: "retractTime"
            <*> p .: "bookingWidth"

{- | Answer one document. A document that cannot be read, a refusal of a
builder and a failed read are answers too.
-}
answer
    :: AskCaller
    -- ^ ask the caller to send a request that is not recorded
    -> BL.ByteString
    -> IO BL.ByteString
answer askCaller input =
    encode <$> either (pure . refused . T.pack) id operation
  where
    operation = eitherDecode input >>= parseEither (withObject "document" run)
    run o =
        o .: "operation" >>= \case
            "address" -> pure . addressOf <$> walletField o
            "sign" ->
                (\wallet -> pure . signedFields . signTx wallet)
                    <$> walletField o
                    <*> transactionField o
            "prepare" ->
                prepare askCaller
                    <$> o .: "context"
                    <*> payerField o
                    <*> (hexField o "blueprintHex" >>= decoded)
                    <*> parametersField o
            "submit" ->
                submit askCaller
                    <$> o .: "context"
                    <*> walletField o
                    <*> transactionField o
            "inclusion" -> inclusion askCaller <$> o .: "context" <*> transactionField o
            "registry" -> registry askCaller <$> o .: "context" <*> o .: "registry"
            other -> fail ("unknown operation " <> T.unpack other)

refused :: Text -> Value
refused reason = object ["refused" .= reason]

addressOf :: Wallet -> Value
addressOf wallet =
    object ["address" .= bech32Address (walletAddr wallet)]

signedFields :: SignedTx -> Value
signedFields signed = object (transactionFields (signedTx signed))

-- ---------------------------------------------------------
-- Over the chain provider
-- ---------------------------------------------------------

type Step = ExceptT Text IO

type AskCaller = Value -> IO (Maybe Value)

{- | Run over Singular's provider with the recorded exchanges as its
transport. A request without a recorded answer comes back as the answer of
the run, whatever the run made of its absence.
-}
withProvider
    :: AskCaller
    -> Context
    -> (P.LedgerProvider NoWitness IO -> Step Value)
    -> IO Value
withProvider askCaller Context{..} action = do
    answers <- newIORef (recordedAnswers contextExchanges)
    let transport = answeringTransport askCaller answers
        config =
            -- the caller owns the address; the transport never reads it
            defaultConfig (Seam.Network (fromIntegral contextMagic)) ""
    outcome <- try . runExceptT $ do
        provider <- ExceptT (koiosProviderVia transport config)
        submitter <- ExceptT (koiosSubmitterVia transport config)
        action
            ( locknessLedgerProvider
                (P.Network contextMagic)
                (pure (Right contextTime))
                provider
                submitter
            )
    unanswered <- answersMissing <$> readIORef answers
    pure $ case (unanswered, outcome) of
        (Just request, _) -> object ["missing" .= request]
        (Nothing, Left failure) ->
            refused (T.pack (displayException (failure :: SomeException)))
        (Nothing, Right (Left reason)) -> refused reason
        (Nothing, Right (Right value)) -> value

withSession
    :: AskCaller
    -> Context
    -> (P.Session NoWitness IO -> Step Value)
    -> IO Value
withSession askCaller context action =
    withProvider askCaller context $ \provider ->
        ExceptT $
            either (Left . shown) id
                <$> P.acquire
                    provider
                    (P.Latest (P.Network (contextMagic context)))
                    (runExceptT . action)

shown :: (Show a) => a -> Text
shown = T.pack . show

refusing :: (Show e) => IO (Either e a) -> Step a
refusing = withExceptT shown . ExceptT

-- | The next transaction of the creation, unsigned.
prepare
    :: AskCaller
    -> Context
    -> Addr
    -> Blueprint
    -> RequestParameters
    -> IO Value
prepare askCaller context payer blueprint parameters =
    withSession askCaller context $ \session -> do
        state <- named "state" (stateScriptFromBlueprint blueprint)
        request <-
            named
                "request"
                (requestScriptFromBlueprint blueprint (hashScript state))
        references <-
            refusing (planNextReference [] session payer [state, request])
        case referencesPublication references of
            Just publication ->
                pure . object $
                    ("step" .= publicationStep state publication)
                        : transactionFields (publicationTx publication)
            Nothing ->
                create session (referencesLive references) state request
  where
    named label =
        ExceptT . pure . first (\e -> label <> " validator: " <> T.pack e)
    publicationStep :: Script ConwayEra -> Publication -> Text
    publicationStep state publication
        | map fst (publicationOutputs publication) == [hashScript state] =
            "publish the state validator"
        | otherwise = "publish the request validator"
    create
        :: P.Session NoWitness IO
        -> [(ScriptHash, (TxIn, a))]
        -> Script ConwayEra
        -> Script ConwayEra
        -> Step Value
    create session live state request = do
        let source script =
                maybe Attached (Referenced . fst) (lookup (hashScript script) live)
            application = RequestScript request (source request)
        funded <- refusing (resolvePayer session payer)
        let seed = fst (payerFunding funded)
        carriers <-
            concat
                <$> traverse
                    (\script -> refusing (referenceOutputs session script (source script)))
                    [request]
        (tx, RegistryIdentity _ name) <-
            refusing $
                buildGenesis
                    session
                    (StateScript state (source state))
                    seed
                    (requestPolicy application)
                    payer
                    carriers
                    ( \created ->
                        configurationCreate application Testnet created seed parameters
                    )
        pure . object $
            [ "step" .= ("create the registry" :: Text)
            , "registry" .= renderStateToken (PolicyID (hashScript state), name)
            , "seed" .= renderOutRef seed
            ]
                <> transactionFields tx

-- | Sign and send once; the answer is the provider's classification.
submit :: AskCaller -> Context -> Wallet -> ConwayTx -> IO Value
submit askCaller context wallet tx =
    withProvider askCaller context $ \provider -> do
        result <-
            liftIO $
                P.submitTx
                    provider
                    (P.Network (contextMagic context))
                    (signTx wallet tx)
        pure $ case result of
            P.SubmitAccepted named ->
                object ["accepted" .= shown named]
            other -> refused (shown other)

-- | Whether the chain holds the transaction, and with how many confirmations.
inclusion :: AskCaller -> Context -> ConwayTx -> IO Value
inclusion askCaller context tx =
    withSession askCaller context $ \session -> do
        found <- refusing (P.inclusion session [txIdTx tx])
        pure $ case value found of
            [P.IncludedAt _ confirmations] ->
                object ["included" .= True, "confirmations" .= confirmations]
            _ -> object ["included" .= False]

-- | The state output of a registry and the root it carries.
registry :: AskCaller -> Context -> Text -> IO Value
registry askCaller context word =
    withSession askCaller context $ \session -> do
        token <- ExceptT (pure (parseStateToken word))
        found <-
            refusing (P.outputs session (P.AllOf (P.HoldingAsset token :| [])))
        case value found of
            [(reference, output)] ->
                pure . object $
                    [ "stateOutput" .= renderOutRef reference
                    , "root"
                        .= fmap toHex (inlineDatumOf output >>= decodeStateDatum)
                    ]
            others ->
                ExceptT . pure . Left $
                    shown (length others) <> " outputs hold the state token"

-- ---------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------

{- | A transaction: its bytes, its identity, its fee and the execution units
the local evaluation of each script found.
-}
transactionFields :: (KeyValue e kv) => ConwayTx -> [kv]
transactionFields tx =
    [ "transactionHex" .= toHex (serialize' (eraProtVerHigh @ConwayEra) tx)
    , "transactionId" .= transactionId tx
    , "fee" .= fee
    , "executionUnits"
        .= [ object
                [ "purpose" .= shown purpose
                , "memory" .= toInteger memory
                , "steps" .= toInteger steps
                ]
           | (purpose, (_, ExUnits memory steps)) <- Map.toList redeemers
           ]
    ]
  where
    Coin fee = tx ^. bodyTxL . feeTxBodyL
    Redeemers redeemers = tx ^. witsTxL . rdmrsTxWitsL

transactionId :: ConwayTx -> Text
transactionId tx =
    T.takeWhile (/= '#') (renderOutRef (TxIn (txIdTx tx) minBound))
