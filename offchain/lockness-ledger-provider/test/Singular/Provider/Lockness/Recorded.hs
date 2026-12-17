{-# LANGUAGE RecordWildCards #-}

{- |
Module      : Singular.Provider.Lockness.Recorded
Description : Recorded Koios answers served to haskell-lockness over HTTP
License     : Apache-2.0

A local HTTP server answers each request with the recording whose method,
path, query and body it equals; a request with no recording is answered 404
and kept, so no test ever reaches Koios or receives an answer nobody
recorded. A @tx_cbor@ request naming several transactions is answered with
the rows of the recordings of each. The expected values the specs compare
with come from the recordings themselves: the ledger's own decoder reads the
recorded transactions.
-}
module Singular.Provider.Lockness.Recorded
    ( fixtureDirectory
    , Recording (..)
    , loadRecordings
    , withRecordedService
    , withRecordedProvider
    , preprod
    , recordedTransaction
    , recordedTransactionBytes
    , recordedOutput
    , recordedOutputs
    , expectedJson
    , Moved (..)
    , expectedPath
    , Step
    , stepFields
    , recordedStep
    , txIn
    , textAt
    , txIdHex
    , unhex
    ) where

import Cardano.Crypto.Hash (hashFromBytes, hashToBytes)
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( inputsTxBodyL
    , outputsTxBodyL
    , referenceInputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out (TxOut)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Binary (decCBOR, decodeFullAnnotator)
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Hashes (extractHash, unsafeMakeSafeHash)
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Exception (throwIO)
import Data.Aeson (Value (..), eitherDecodeStrict')
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types
    ( Parser
    , parseEither
    , withArray
    , withObject
    , (.:)
    )
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Lazy qualified as LBS
import Data.CaseInsensitive qualified as CI
import Data.Foldable (toList)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List (isSuffixOf, sort)
import Data.Maybe (fromMaybe)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Data.Vector qualified as V
import Lens.Micro ((^.))
import Lockness.Koios
    ( Config (..)
    , defaultConfig
    , koiosProvider
    )
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Provider (Provider)
import Network.HTTP.Types (status200, status404)
import Network.HTTP.Types.Status (mkStatus)
import Network.Wai
    ( Application
    , rawPathInfo
    , requestHeaders
    , requestMethod
    , responseLBS
    , strictRequestBody
    )
import Network.Wai qualified as Wai
import Network.Wai.Handler.Warp qualified as Warp
import Singular.Registry.LedgerProvider (HistoricalTransaction (..))
import System.Directory (listDirectory)
import System.FilePath ((</>))

-- | The recordings of the preprod network, relative to the package.
fixtureDirectory :: FilePath
fixtureDirectory = "test/fixtures/exchanges/preprod"

-- | The preprod network magic.
preprod :: O.Network
preprod = O.Network 1

-- | One recorded exchange.
data Recording = Recording
    { recMethod :: Text
    , recPath :: Text
    , recQuery :: [(Text, Text)]
    , recBody :: Maybe Value
    , recCbor :: Maybe ByteString
    , recStatus :: Int
    , recHeaders :: [(Text, Text)]
    , recAnswer :: ByteString
    }

-- | Every @.json@ recording of the directory.
loadRecordings :: IO [Recording]
loadRecordings = do
    names <-
        sort . filter (".json" `isSuffixOf`)
            <$> listDirectory fixtureDirectory
    mapM load names
  where
    load name = do
        bytes <- BS.readFile (fixtureDirectory </> name)
        case eitherDecodeStrict' bytes >>= parseEither parser of
            Right recording -> pure recording
            Left why -> fail (name <> ": " <> why)
    parser = withObject "recording" $ \o -> do
        request <- o .: "request"
        answer <- o .: "answer"
        (method, path, query, body) <-
            withObject
                "request"
                ( \r ->
                    (,,,)
                        <$> r .: "method"
                        <*> r .: "path"
                        <*> (sort <$> (r .: "query" >>= pairs))
                        <*> r .: "body"
                )
                request
        (json, cbor) <- bodyOf body
        withObject
            "answer"
            ( \a ->
                Recording method path query json cbor
                    <$> a .: "status"
                    <*> (a .: "headers" >>= pairs)
                    <*> (TE.encodeUtf8 <$> a .: "body")
            )
            answer
    pairs = withArray "pairs" $ mapM pair . V.toList
    pair = withArray "pair" $ \v -> case V.toList v of
        [String k, String x] -> pure (k, x)
        _ -> fail "pair"
    bodyOf :: Value -> Parser (Maybe Value, Maybe ByteString)
    bodyOf = \case
        Null -> pure (Nothing, Nothing)
        Object o
            | Just (String hex) <- KM.lookup "cbor" o ->
                either fail (\b -> pure (Nothing, Just b)) $
                    B16.decode (TE.encodeUtf8 hex)
            | Just json <- KM.lookup "json" o ->
                pure (Just json, Nothing)
        _ -> fail "body"

{- | Serve the recordings on a free local port for the action, with the
base URL; afterwards, fail if any request had no recording.
-}
withRecordedService :: [Recording] -> (Text -> IO a) -> IO a
withRecordedService recordings action = do
    unrecorded <- newIORef []
    Warp.testWithApplication
        (pure (application recordings unrecorded))
        $ \port -> do
            result <-
                action
                    ("http://127.0.0.1:" <> Text.pack (show port))
            missed <- readIORef unrecorded
            if null missed
                then pure result
                else
                    throwIO
                        . userError
                        $ "unrecorded requests: " <> show missed

{- | haskell-lockness's own Koios provider over the recordings, with the
page size they were recorded with.
-}
withRecordedProvider :: [Recording] -> (Provider -> IO a) -> IO a
withRecordedProvider recordings action =
    withRecordedService recordings $ \url -> do
        provider <-
            koiosProvider
                (defaultConfig preprod url){configPageSize = 20}
                >>= either (fail . Text.unpack) pure
        action provider

application
    :: [Recording] -> IORef [(Text, Text)] -> Application
application recordings unrecorded request respond = do
    body <- LBS.toStrict <$> strictRequestBody request
    let method = TE.decodeUtf8 (requestMethod request)
        path = TE.decodeUtf8 (rawPathInfo request)
        query =
            sort
                [ (TE.decodeUtf8 k, maybe "" TE.decodeUtf8 v)
                | (k, v) <- Wai.queryString request
                ]
        isCbor =
            lookup "content-type" (requestHeaders request)
                == Just "application/cbor"
        json
            | BS.null body || isCbor = Nothing
            | otherwise = Aeson.decodeStrict' body
        cbor = if isCbor then Just body else Nothing
        same r =
            recMethod r == method
                && recPath r == path
                && recQuery r == query
                && recBody r == json
                && recCbor r == cbor
    case filter same recordings of
        r : _ ->
            respond $
                responseLBS
                    (mkStatus (recStatus r) "recorded")
                    [ (CI.mk (TE.encodeUtf8 k), TE.encodeUtf8 v)
                    | (k, v) <- recHeaders r
                    , CI.mk k /= CI.mk ("content-length" :: Text)
                    , CI.mk k /= CI.mk ("transfer-encoding" :: Text)
                    , CI.mk k /= CI.mk ("content-encoding" :: Text)
                    ]
                    (LBS.fromStrict (recAnswer r))
        [] -> case severalTransactions method path query json of
            Just rows ->
                respond $
                    responseLBS
                        status200
                        [
                            ( "content-range"
                            , TE.encodeUtf8
                                ( "0-"
                                    <> Text.pack (show (length rows - 1))
                                    <> "/*"
                                )
                            )
                        ]
                        (Aeson.encode (Array (V.fromList rows)))
            Nothing -> do
                modifyIORef' unrecorded ((method, path) :)
                respond $ responseLBS status404 [] "unrecorded"
  where
    severalTransactions method path query = \case
        Just (Object o)
            | method == "POST"
            , path == "/tx_cbor"
            , null query
            , Just (Array ids) <- KM.lookup "_tx_hashes" o ->
                concat . reverse
                    <$> mapM
                        (\case String i -> rowsOf i; _ -> Nothing)
                        (V.toList ids)
        _ -> Nothing
    rowsOf txid =
        case [ recAnswer r
             | r <- recordings
             , recPath r == "/tx_cbor"
             , recBody r == Just (asking txid)
             ] of
            body : _ -> case eitherDecodeStrict' body of
                Right (Array rows) -> Just (V.toList rows)
                _ -> Nothing
            [] -> Nothing
    asking txid =
        Object $
            KM.singleton "_tx_hashes" (Array (V.singleton (String txid)))

-- | Bytes from hex, failing on malformed text.
unhex :: Text -> ByteString
unhex text =
    either error id (B16.decode (TE.encodeUtf8 text))

-- | A transaction id from its hex form.
txIdHex :: Text -> TxId
txIdHex text =
    TxId . unsafeMakeSafeHash $
        fromMaybe
            (error ("not a transaction id: " <> Text.unpack text))
            (hashFromBytes (unhex text))

-- | A reference written as @txid#index@.
txIn :: Text -> TxIn
txIn text = case Text.splitOn "#" text of
    [key, index] ->
        TxIn (txIdHex key) (TxIx (read (Text.unpack index)))
    _ -> error ("not a reference: " <> Text.unpack text)

-- | The bytes of a recorded transaction, from its @tx_cbor@ recording.
recordedTransactionBytes :: [Recording] -> Text -> ByteString
recordedTransactionBytes recordings txid =
    case [ cbor
         | r <- recordings
         , recPath r == "/tx_cbor"
         , Right (Array rows) <- [eitherDecodeStrict' (recAnswer r)]
         , Object row <- toList rows
         , Just (String key) <- [KM.lookup "tx_hash" row]
         , key == txid
         , Just (String cbor) <- [KM.lookup "cbor" row]
         ] of
        cbor : _ -> unhex cbor
        [] -> error ("no recorded transaction " <> Text.unpack txid)

-- | A recorded transaction as the ledger decodes it.
recordedTransaction :: [Recording] -> Text -> ConwayTx
recordedTransaction recordings txid =
    either (error . show) id $
        decodeFullAnnotator
            (eraProtVerHigh @ConwayEra)
            "ConwayTx"
            decCBOR
            (LBS.fromStrict (recordedTransactionBytes recordings txid))

-- | The outputs a recorded transaction creates, by reference.
recordedOutputs
    :: [Recording] -> Text -> [(TxIn, TxOut ConwayEra)]
recordedOutputs recordings txid =
    let tx = recordedTransaction recordings txid
    in  zipWith
            (\index output -> (TxIn (txIdTx tx) (TxIx index), output))
            [0 ..]
            (toList (tx ^. bodyTxL . outputsTxBodyL))

-- | The recorded output of a reference.
recordedOutput :: [Recording] -> TxIn -> TxOut ConwayEra
recordedOutput recordings reference@(TxIn (TxId key) _) =
    case lookup reference (recordedOutputs recordings (idText key)) of
        Just output -> output
        Nothing -> error ("no recorded output " <> show reference)
  where
    idText =
        TE.decodeUtf8 . B16.encode . hashToBytes . extractHash

-- | A file of @expected/@.
expectedJson :: FilePath -> IO Value
expectedJson name =
    either fail pure
        . eitherDecodeStrict'
        =<< BS.readFile (fixtureDirectory </> "expected" </> name)

-- | One transaction of the expected path.
data Moved = Moved
    { movedTx :: Text
    , movedSpent :: Maybe TxIn
    , movedCreated :: TxIn
    }

expectedPath :: IO [Moved]
expectedPath =
    expectedJson "unique-token-walk.json" >>= \case
        Array rows -> pure (map moved (V.toList rows))
        _ -> fail "the expected path is not a list"
  where
    moved row =
        Moved
            { movedTx = textAt "tx" row
            , movedSpent = case row of
                Object o
                    | Just (String s) <- KM.lookup "spent" o ->
                        Just (txIn s)
                _ -> Nothing
            , movedCreated = txIn (textAt "created" row)
            }

-- | Every field of one step of a token's path.
type Step =
    ( TxId
    , ByteString
    , ConwayTx
    , [(TxIn, TxOut ConwayEra)]
    , [(TxIn, TxOut ConwayEra)]
    , [(TxIn, TxOut ConwayEra)]
    , Bool
    )

-- | The fields of a step a provider answered.
stepFields :: HistoricalTransaction -> Step
stepFields HistoricalTransaction{..} =
    ( historicalId
    , historicalCbor
    , historicalTx
    , spentOutputs
    , referenceOutputs
    , createdOutputs
    , scriptValid
    )

{- | The fields of an expected step, read from the recorded transactions: the
transaction and its bytes, the outputs its inputs and reference inputs name,
and the outputs it creates.
-}
recordedStep :: [Recording] -> Moved -> Step
recordedStep recordings moved =
    ( txIdTx tx
    , recordedTransactionBytes recordings (movedTx moved)
    , tx
    , named (tx ^. bodyTxL . inputsTxBodyL)
    , named (tx ^. bodyTxL . referenceInputsTxBodyL)
    , recordedOutputs recordings (movedTx moved)
    , True
    )
  where
    tx = recordedTransaction recordings (movedTx moved)
    named set =
        [ (reference, recordedOutput recordings reference)
        | reference <- Set.toAscList set
        ]

-- | A text field of a JSON object.
textAt :: Text -> Value -> Text
textAt key = \case
    Object o
        | Just (String s) <- KM.lookup (Key.fromText key) o -> s
    other -> error (Text.unpack key <> " missing in " <> show other)
