{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Testing.ResumeService
Description : A loopback chain service that answers for the recorded deployment
License     : Apache-2.0

The bundle of a deployment whose bodies spend the funding transaction's
outputs, served as @test/fixtures/submit-resume@ recorded it: which bodies are
on the chain, which funding outputs are spent, and what a submission is
answered. See that directory's README for what is recorded and what is written.
-}
module Singular.Testing.ResumeService
    ( Deployment (..)
    , loadDeployment
    , Chain (..)
    , Answering (..)
    , withDeploymentService
    , bundlePath
    , witnessPath
    ) where

import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , decodeBundle
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( TextEnvelope (..)
    , hexText
    )
import Data.Aeson
    ( Value (..)
    , decodeStrict'
    , eitherDecodeStrict'
    , encode
    , object
    , (.=)
    )
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (toList)
import Data.IORef (atomicModifyIORef', newIORef, readIORef)
import Data.Maybe (fromMaybe, mapMaybe)
import Data.Scientific (toBoundedInteger)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Network.Wai (Response)
import Singular.Testing.FakeService
    ( Seen (..)
    , respond
    , withFakeService
    )
import System.FilePath ((</>))

fixtureDir :: FilePath
fixtureDir = "test/fixtures/submit-resume"

bundlePath, witnessPath :: FilePath
bundlePath = fixtureDir </> "bundle.json"
witnessPath = fixtureDir </> "witness"

-- | The recorded deployment.
data Deployment = Deployment
    { deploymentBundle :: Bundle
    , deploymentBytes :: ByteString
    , bodyIds :: [Text]
    -- ^ the ids of the bundle's transactions, in order
    , fundingId :: Text
    , fundingCbor :: Text
    , fundingUnspent :: [Int]
    -- ^ the outputs of the funding transaction recorded unspent
    , statusConfirmations :: [(Text, Int)]
    -- ^ the landed bodies of the recorded status read
    , blocks :: [(Text, (Text, Value))]
    -- ^ the block hash and slot of each recorded transaction
    }

loadDeployment :: IO Deployment
loadDeployment = do
    bytes <- BS.readFile bundlePath
    bundle <- either (fail . show) pure (decodeBundle bytes)
    funding <- BS.readFile (fixtureDir </> "funding-tx.hex")
    info <- rowsOf "tx_info.json"
    status <- rowsOf "tx_status.json"
    unspent <- rowsOf "address_utxos.json"
    pure
        Deployment
            { deploymentBundle = bundle
            , deploymentBytes = bytes
            , bodyIds =
                [ T.pack (hexText (bundleTxIdentity t))
                | t <- toList (bundleTransactions bundle)
                ]
            , fundingId =
                "f527ad3434253bb34055b7755126543b011a31beb3ce5d4d932219edbdabaa65"
            , fundingCbor = TE.decodeUtf8 (BC.takeWhile (/= '\n') funding)
            , fundingUnspent = mapMaybe (numberAt "tx_index") unspent
            , statusConfirmations =
                [ (identity, confirmations)
                | row <- status
                , Just identity <- [textAt "tx_hash" row]
                , Just confirmations <- [numberAt "num_confirmations" row]
                ]
            , blocks =
                [ (identity, (hash, slot))
                | row <- info
                , Just identity <- [textAt "tx_hash" row]
                , Just hash <- [textAt "block_hash" row]
                , Just slot <- [at "absolute_slot" row]
                ]
            }
  where
    rowsOf name =
        either fail pure . eitherDecodeStrict'
            =<< BS.readFile (fixtureDir </> name)

-- | What the chain shows at the time of a run.
data Chain = Chain
    { onChain :: [Int]
    -- ^ the bodies, counted from one, the chain holds
    , spentOutputs :: [Int]
    -- ^ the outputs of the funding transaction that are spent
    , submissionAnswer :: Answering
    }

-- | What the service says to a submission.
data Answering
    = -- | accepts it, naming this body (counted from one)
      Accepts Int
    | Says Int ByteString

{- | Serve the deployment on a loopback port: the action gets the base URL and
the request log.
-}
withDeploymentService
    :: Deployment -> Chain -> (Text -> IO [Seen] -> IO a) -> IO a
withDeploymentService deployment chain use = do
    sent <- newIORef False
    withFakeService (scene sent) use
  where
    scene sent seen _ = case seenPath seen of
        "/genesis" -> ok (Array (pure (object ["networkmagic" .= (1 :: Int)])))
        "/tip" ->
            ok . Array . pure $
                object
                    [ "hash" .= T.replicate 64 "1"
                    , "abs_slot" .= (140748200 :: Int)
                    , "block_height" .= (5491200 :: Int)
                    , "block_time" .= (1796431400 :: Int)
                    ]
        "/tx_status" -> do
            accepted <- readIORef sent
            ok . toValue $ map (statusRow accepted) (askedFor "_tx_hashes" seen)
        "/tx_cbor" ->
            ok . toValue $ mapMaybe cborRow (askedFor "_tx_hashes" seen)
        "/utxo_info" ->
            ok . toValue $ mapMaybe utxoRow (askedFor "_utxo_refs" seen)
        "/submittx" -> case submissionAnswer chain of
            Accepts n -> do
                atomicModifyIORef' sent (const (True, ()))
                respond
                    202
                    [("content-type", "application/json")]
                    (LBS.toStrict (encode (bodyId n)))
            Says status body ->
                respond status [("content-type", "application/json")] body
        _ -> respond 404 [] "not served"

    toValue = Array . foldMap pure

    bodyId n = bodyIds deployment !! (n - 1)

    -- a body the chain holds by the recorded status read, or one accepted now
    statusRow accepted identity =
        object
            [ "tx_hash" .= identity
            , "num_confirmations"
                .= confirmationsOf accepted identity
            ]
    confirmationsOf accepted identity
        | identity `elem` map bodyId (onChain chain) =
            Just (fromMaybe 1 (lookup identity (statusConfirmations deployment)))
        | Accepts n <- submissionAnswer chain
        , accepted
        , identity == bodyId n =
            Just 1
        | otherwise = Nothing

    cborRow identity
        | identity == fundingId deployment =
            Just (row identity (fundingCbor deployment))
        | otherwise = do
            envelope <-
                lookup
                    identity
                    ( zip
                        (bodyIds deployment)
                        ( map
                            (envelopeCborHex . bundleTxEnvelope)
                            (toList (bundleTransactions (deploymentBundle deployment)))
                        )
                    )
            pure (row identity envelope)
      where
        row txid cbor =
            let (hash, slot) =
                    fromMaybe
                        (T.replicate 64 "2", Number 140748300)
                        (lookup txid (blocks deployment))
            in  object
                    [ "tx_hash" .= txid
                    , "block_hash" .= hash
                    , "absolute_slot" .= slot
                    , "cbor" .= cbor
                    ]

    utxoRow reference = do
        let (identity, rest) = T.breakOn "#" reference
        index <- readIndex (T.drop 1 rest)
        pure $
            object
                [ "tx_hash" .= identity
                , "tx_index" .= index
                , "is_spent"
                    .= ( identity /= fundingId deployment
                            || index `elem` spentOutputs chain
                       )
                ]
    readIndex t = case reads (T.unpack t) of
        [(n, "")] -> Just (n :: Int)
        _ -> Nothing

ok :: Value -> IO Response
ok =
    respond 200 [("content-type", "application/json")]
        . LBS.toStrict
        . encode

askedFor :: Text -> Seen -> [Text]
askedFor name seen = fromMaybe [] $ do
    body <- decodeStrict' (seenBody seen)
    Array values <- at name body
    pure [value | String value <- toList values]

at :: Text -> Value -> Maybe Value
at name = \case
    Object o -> KeyMap.lookup (Key.fromText name) o
    _ -> Nothing

textAt :: Text -> Value -> Maybe Text
textAt name value = case at name value of
    Just (String t) -> Just t
    _ -> Nothing

numberAt :: Text -> Value -> Maybe Int
numberAt name value = case at name value of
    Just (Number n) -> toBoundedInteger n
    _ -> Nothing
