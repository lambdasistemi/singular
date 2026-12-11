{-# LANGUAGE DataKinds #-}
{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Provider.Koios.ClientSpec
Description : Koios client: paging refusals, unpaged answers, failure names
License     : Apache-2.0

The client over a scripted transport that hands it raw answers, as a
live or recorded transport would. Paged answers are generated at more
than one page, and each way a page can fail to belong to a whole answer
is introduced on one page after the first: every one ends in its named
refusal and never in a shorter answer.
-}
module Singular.Provider.Koios.ClientSpec (spec) where

import Control.Exception (SomeException, evaluate, try)
import Control.Monad (forM, forM_, void)
import Data.Aeson (Value (..), decodeStrict', encode, object, (.=))
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Lazy qualified as BSL
import Data.Foldable (toList)
import Data.List (sort)
import Data.List.NonEmpty (NonEmpty)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word8)
import Lens.Micro ((&), (.~), (^.))
import Test.Hspec
import Test.QuickCheck

import Cardano.Ledger.Address (AccountAddress (..), AccountId (..))
import Cardano.Ledger.Api.Tx (txIdTx)
import Cardano.Ledger.Api.Tx.Body (feeTxBodyL)
import Cardano.Ledger.Api.Tx.Out (valueTxOutL)
import Cardano.Ledger.BaseTypes
    ( EpochNo (..)
    , Network (..)
    , TxIx (..)
    )
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh, mkBasicTx, mkBasicTxBody)
import Cardano.Ledger.Credential (Credential (..))
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)

import Singular.Provider.Koios.Client
import Singular.Provider.Koios.Scripted
import Singular.Provider.Koios.Wire
    ( AssetTx (..)
    , Body (..)
    , Call (..)
    , DecodeFailure (..)
    , TxCbor (..)
    , TxInfo (..)
    , TxStatus (..)
    , UtxoInfo (..)
    , assetNameHex
    , policyHex
    , renderRewardAccount
    , txIdHex
    )

spec :: Spec
spec = describe "Koios client" $ do
    pagingSpec
    unpagedSpec
    batchSpec
    failureSpec
    amountSpec
    unknownSpec
    submitSpec

-- ---------------------------------------------------------------------------
-- Paging
-- ---------------------------------------------------------------------------

-- | A paged call's rows, its page size, and a page after the first.
data Paged = Paged
    { pagedRows :: [Value]
    , pagedSize :: Int
    , pagedPage :: Int
    }

instance Show Paged where
    show p =
        "rows="
            <> show (length (pagedRows p))
            <> " size="
            <> show (pagedSize p)
            <> " page="
            <> show (pagedPage p)

-- | At least three pages, and a chosen page after the first.
genPaged :: Gen Paged
genPaged = do
    size <- chooseInt (1, 6)
    n <- chooseInt (2 * size + 1, 6 * size)
    let rows =
            [ assetTxRow (hexOf i) 300 (fromIntegral i)
            | i <- [1 .. n]
            ]
        pages = (n + size - 1) `div` size
    page <- chooseInt (1, pages - 1)
    pure Paged{pagedRows = rows, pagedSize = size, pagedPage = page}

hexOf :: Int -> Text
hexOf i = T.justifyRight 64 '0' (T.pack (show i))

pagesOf :: Paged -> Int
pagesOf p = (length (pagedRows p) + pagedSize p - 1) `div` pagedSize p

offsetOf :: RawRequest -> Int
offsetOf = maybe 0 (read . T.unpack) . queryParam "offset"

limitOf :: RawRequest -> Int
limitOf = maybe 0 (read . T.unpack) . queryParam "limit"

{- | Serve the rows honestly, except that the answer at the chosen page
is replaced by the tamper.
-}
serve
    :: Paged
    -> (Int -> Int -> Exchange -> Exchange)
    -> IO (Koios IO, IO [RawRequest])
serve p tamper = do
    (transport, seen) <- scriptedTransport $ \raw _ -> do
        let off = offsetOf raw
            lim = limitOf raw
            honest = pageAnswer (pagedRows p) off lim
        pure $
            if off == pagedPage p * pagedSize p
                then tamper off lim honest
                else honest
    pure (koiosWith (pagedSize p) 100 transport, seen)

runAssetTxs :: Koios IO -> IO (Either ClientFailure [AssetTx])
runAssetTxs k = assetTxs k somePolicy someName

somePolicy :: PolicyID
somePolicy = PolicyID (scriptHashOfByte 1)

someName :: AssetName
someName = AssetName "name"

withBody :: BS.ByteString -> Exchange -> Exchange
withBody body ex =
    ex
        { exchangeResult = fmap (\a -> a{answerBody = body}) (exchangeResult ex)
        }

withRange :: Text -> Exchange -> Exchange
withRange range ex =
    ex
        { exchangeResult =
            fmap
                ( \a ->
                    a
                        { answerHeaders =
                            ("content-range", range)
                                : filter ((/= "content-range") . fst) (answerHeaders a)
                        }
                )
                (exchangeResult ex)
        }

rangeOf :: Exchange -> Text
rangeOf ex = case exchangeResult ex of
    Right a -> fromMaybe "" (lookup "content-range" (answerHeaders a))
    Left _ -> ""

isRefusal :: (PageRefusal -> Bool) -> Either ClientFailure a -> Bool
isRefusal match = \case
    Left ClientFailure{failureReason = IncompletePage r} -> match r
    _ -> False

pagingSpec :: Spec
pagingSpec = describe "paging" $ do
    it
        "reads every page in order, with offset, limit, order and an exact count"
        $ forAll genPaged
        $ \p -> ioProperty $ do
            (k, seen) <- serve p (\_ _ ex -> ex)
            result <- runAssetTxs k
            requests <- seen
            let heights = map assetTxBlockHeight <$> result
            pure $
                conjoin
                    [ heights
                        === Right (map fromIntegral [1 .. length (pagedRows p)])
                    , length requests === pagesOf p
                    , map offsetOf requests
                        === [0, pagedSize p .. (pagesOf p - 1) * pagedSize p]
                    , all
                        ((== Just (T.pack (show (pagedSize p)))) . queryParam "limit")
                        requests
                        === True
                    , all ((/= Nothing) . queryParam "order") requests === True
                    , all ((== Just "true") . queryParam "_history") requests
                        === True
                    , all
                        (elem ("prefer", "count=exact") . lowerHeaders)
                        requests
                        === True
                    ]

    it "refuses a page cut off mid-array" $
        forAll genPaged $ \p -> ioProperty $ do
            (k, _) <- serve p $ \_ _ ex ->
                case exchangeResult ex of
                    Right a ->
                        withBody
                            (BS.take (BS.length (answerBody a) `div` 2) (answerBody a))
                            ex
                    Left _ -> ex
            result <- runAssetTxs k
            pure $
                counterexample (show result) $
                    isRefusal
                        (\case PageCutOff o _ -> o == pagedPage p * pagedSize p; _ -> False)
                        result

    it "refuses a page with more rows than the limit" $
        forAll genPaged $ \p -> ioProperty $ do
            (k, _) <- serve p $ \off lim _ ->
                let rows = take (lim + 1) (drop off (pagedRows p) <> pagedRows p)
                in  okJson
                        [
                            ( "content-range"
                            , T.pack (show off)
                                <> "-"
                                <> T.pack (show (off + lim))
                                <> "/"
                                <> T.pack (show (length (pagedRows p)))
                            )
                        ]
                        (BSL.toStrict (encode rows))
            result <- runAssetTxs k
            pure $
                counterexample (show result) $
                    isRefusal (\case PageOverLimit{} -> True; _ -> False) result

    it "refuses a total that changes between pages" $
        forAll genPaged $ \p -> ioProperty $ do
            (k, _) <- serve p $ \_ _ ex ->
                let range = rangeOf ex
                    (span', _) = T.breakOn "/" range
                in  withRange
                        (span' <> "/" <> T.pack (show (length (pagedRows p) + 1)))
                        ex
            result <- runAssetTxs k
            pure $
                counterexample (show result) $
                    isRefusal (\case TotalChanged{} -> True; _ -> False) result

    it "refuses a missing middle page answered as empty" $
        forAll genPaged $ \p -> ioProperty $ do
            (k, _) <- serve p $ \_ _ _ ->
                okJson
                    [("content-range", "*/" <> T.pack (show (length (pagedRows p))))]
                    "[]"
            result <- runAssetTxs k
            pure $
                counterexample (show result) $
                    isRefusal (\case RowsMissing{} -> True; _ -> False) result

    it "refuses a page that repeats another page's rows" $
        forAll genPaged $ \p -> ioProperty $ do
            (k, _) <- serve p $ \off lim _ ->
                pageAnswer (pagedRows p) (off - lim) lim
            result <- runAssetTxs k
            pure $
                counterexample (show result) $
                    isRefusal (\case RangeMismatch{} -> True; _ -> False) result

    it "refuses an answer with no exact total" $
        forAll genPaged $ \p -> ioProperty $ do
            (k, _) <- serve p $ \_ _ ex ->
                let (span', _) = T.breakOn "/" (rangeOf ex)
                in  withRange (span' <> "/*") ex
            result <- runAssetTxs k
            pure $
                counterexample (show result) $
                    isRefusal (\case TotalMissing{} -> True; _ -> False) result

    it "refuses at the page ceiling instead of answering with fewer rows" $
        forAll genPaged $ \p -> ioProperty $ do
            (transport, seen) <- scriptedTransport $ \raw _ ->
                pure (pageAnswer (pagedRows p) (offsetOf raw) (limitOf raw))
            let ceiling' = pagesOf p - 1
            result <- runAssetTxs (koiosWith (pagedSize p) ceiling' transport)
            requests <- seen
            pure $
                counterexample (show result) $
                    isRefusal (== PageCeilingReached ceiling') result
                        .&&. length requests === ceiling'

    it "answers an honestly empty history with an empty success" $ do
        (transport, _) <- scriptedTransport $ \raw _ ->
            pure (pageAnswer [] (offsetOf raw) (limitOf raw))
        runAssetTxs (koiosWith 5 3 transport) `shouldReturn` Right []
  where
    lowerHeaders raw = [(T.toLower h, v) | (h, v) <- rawHeaders raw]

-- ---------------------------------------------------------------------------
-- Unpaged answers
-- ---------------------------------------------------------------------------

{- | An unpaged call, run for a number of references, and the rows an
honest service answers it with.
-}
data Unpaged = Unpaged
    { unpagedCall :: Call
    , unpagedCounts :: Gen Int
    -- ^ The numbers of references a case asks for
    , unpagedRows :: Int -> [Value]
    -- ^ The rows an honest answer to that many references holds
    , unpagedRun :: Int -> Koios IO -> IO (Either ClientFailure ())
    }

instance Show Unpaged where
    show = show . unpagedCall

-- | Calls that read several rows ask for more than one; the others read one.
unpagedCalls :: [Unpaged]
unpagedCalls =
    [ Unpaged
        CallTxStatus
        (chooseInt (2, 6))
        (map (statusRow . txIdHex) . idsOf)
        (\n k -> void <$> txStatus k (idsOf n))
    , Unpaged
        CallUtxoInfo
        (chooseInt (2, 6))
        (map (infoRow . txIdHex) . idsOf)
        (\n k -> void <$> utxoInfo k (referencesOf n))
    , Unpaged
        CallTip
        (pure 1)
        (const [tipRow])
        (\_ k -> void <$> tip k)
    , Unpaged
        CallGenesis
        (pure 1)
        (const [object ["networkmagic" .= (764824073 :: Int)]])
        (\_ k -> void <$> networkMagic k)
    ]

bytesOf :: Int -> [Word8]
bytesOf n = map fromIntegral [1 .. n]

idsOf :: Int -> [TxId]
idsOf = map txIdOfByte . bytesOf

referencesOf :: Int -> NonEmpty TxIn
referencesOf n = NE.fromList [TxIn i (TxIx 0) | i <- idsOf n]

statusRow :: Text -> Value
statusRow hash =
    object ["tx_hash" .= hash, "num_confirmations" .= (3 :: Int)]

infoRow :: Text -> Value
infoRow hash =
    object
        ["tx_hash" .= hash, "tx_index" .= (0 :: Int), "is_spent" .= False]

tipRow :: Value
tipRow =
    object
        [ "hash" .= T.replicate 64 "a"
        , "epoch_no" .= (317 :: Int)
        , "abs_slot" .= (135445500 :: Int)
        , "block_height" .= (5253272 :: Int)
        , "block_time" .= (1791128700 :: Int)
        ]

shown :: (Show a) => a -> Text
shown = T.pack . show

-- | The range an honest service states for rows from the first on.
rangeOfRows :: Int -> Text
rangeOfRows 0 = "*/*"
rangeOfRows n = "0-" <> shown (n - 1) <> "/*"

-- | The honest answer holding these rows, with the range Koios sends unpaged.
honestAnswer :: [Value] -> Exchange
honestAnswer rows =
    okJson
        [("content-range", rangeOfRows (length rows))]
        (BSL.toStrict (encode rows))

withStatus :: Int -> Exchange -> Exchange
withStatus status ex =
    ex
        { exchangeResult =
            fmap (\a -> a{answerStatus = status}) (exchangeResult ex)
        }

-- | The same answer with its rows in the opposite order, its range unchanged.
reversedRows :: Exchange -> Exchange
reversedRows ex = case exchangeResult ex of
    Right a
        | Just (Array rows) <- decodeStrict' (answerBody a) ->
            withBody (BSL.toStrict (encode (reverse (toList rows)))) ex
    _ -> ex

withoutRange :: Exchange -> Exchange
withoutRange ex =
    ex
        { exchangeResult =
            fmap
                ( \a ->
                    a
                        { answerHeaders =
                            filter ((/= "content-range") . fst) (answerHeaders a)
                        }
                )
                (exchangeResult ex)
        }

-- | One call, asked for this many references, over a transport giving this answer.
runOver
    :: Int -> Unpaged -> Int -> Exchange -> IO (Either ClientFailure ())
runOver size c n ex = do
    (transport, _) <- scriptedTransport (\_ _ -> pure ex)
    unpagedRun c n (koiosWith size 10 transport)

-- | The refusal of an unpaged answer: the call, one attempt, an incomplete page.
refusedAs :: Unpaged -> Either ClientFailure () -> Bool
refusedAs c = \case
    Left
        ClientFailure
            { failureCall = call
            , failureAttempts = 1
            , failureReason = IncompletePage _
            } -> call == unpagedCall c
    _ -> False

{- | Every unpaged call, at generated sizes, over its honest answer altered
in each of the ways listed: every altered answer ends in the verdict.
-}
alteredAnswers
    :: (Unpaged -> Either ClientFailure () -> Bool)
    -> (Int -> [(String, Exchange -> Exchange)])
    -> Property
alteredAnswers verdict alterations =
    forAll (traverse (\c -> (,) c <$> unpagedCounts c) unpagedCalls) $
        \askedFor ->
            ioProperty . fmap conjoin . sequence $
                [ do
                    result <- runOver 1000 c n (alter (honestAnswer (unpagedRows c n)))
                    pure
                        . counterexample
                            ( show (unpagedCall c)
                                <> " asked for "
                                <> show n
                                <> ", "
                                <> what
                                <> ": "
                                <> show result
                            )
                        $ verdict c result
                | (c, n) <- askedFor
                , (what, alter) <- alterations n
                ]

unpagedSpec :: Spec
unpagedSpec = describe "an unpaged answer is whole or refused" $ do
    it "is refused when the service answers 206, partial content" $
        alteredAnswers
            refusedAs
            (const [("status 206", withStatus 206)])
    it "is refused as partial content whatever body the 206 carries" $
        alteredAnswers
            refusedAs
            ( const
                [
                    ( "status 206 with a body cut off"
                    , withStatus 206 . withBody "[{\"tx_hash\":"
                    )
                ,
                    ( "status 206 with an empty body"
                    , withStatus 206 . withBody ""
                    )
                ,
                    ( "status 206 with a body that is not JSON"
                    , withStatus 206 . withBody "partial"
                    )
                ]
            )
    it "is refused when its range starts after the first row" $
        alteredAnswers
            refusedAs
            ( \n ->
                [ ("from row 1", withRange ("1-" <> shown n <> "/*"))
                ,
                    ( "from row 1 with its total"
                    , withRange ("1-" <> shown n <> "/" <> shown (n + 1))
                    )
                ]
            )
    it "is refused when its range ends before the rows it holds" $
        alteredAnswers
            refusedAs
            ( \n ->
                ("naming no row", withRange "*/*")
                    : [ ("ending one row early", withRange ("0-" <> shown (n - 2) <> "/*"))
                      | n >= 2
                      ]
            )
    it "is refused when its range ends after the rows it holds" $
        alteredAnswers
            refusedAs
            (\n -> [("ending one row late", withRange ("0-" <> shown n <> "/*"))])
    it "is refused when it states a total it does not hold" $
        alteredAnswers
            refusedAs
            ( \n ->
                let span' = "0-" <> shown (n - 1)
                in  [ ("a total above its rows", withRange (span' <> "/" <> shown (n + 1)))
                    , ("a total below its rows", withRange (span' <> "/" <> shown (n - 1)))
                    ]
            )
    it "is refused when its range cannot be read" $
        alteredAnswers
            refusedAs
            ( const
                [ ("an unreadable span", withRange "0-x/*")
                , ("no range at all in the header", withRange "rows")
                ]
            )
    it "is whole when it states no range" $
        alteredAnswers
            (const (== Right ()))
            (const [("no range", withoutRange)])
    it "is whole when its range states no total" $
        alteredAnswers (const (== Right ())) (const [("as sent", id)])
    it "is whole when its range and total match its rows" $
        alteredAnswers
            (const (== Right ()))
            ( \n ->
                [
                    ( "a matching total"
                    , withRange ("0-" <> shown (n - 1) <> "/" <> shown n)
                    )
                ]
            )
    it "is whole when it is empty, whether its range is unknown or zero" $
        forM_ ["*/*", "*/0"] $ \range -> do
            (transport, _) <-
                scriptedTransport
                    (\_ _ -> pure (okJson [("content-range", range)] "[]"))
            txStatus (koiosWith 10 10 transport) [] `shouldReturn` Right []
    it "is refused with every attempt the transport made" $ do
        let partial =
                answered
                    4
                    206
                    [("content-range", "0-0/*")]
                    (BSL.toStrict (encode [tipRow]))
        tipWith partial
            >>= \case
                Left
                    ClientFailure
                        { failureCall = CallTip
                        , failureAttempts = 4
                        , failureReason = IncompletePage _
                        } ->
                        pure ()
                other -> expectationFailure (show other)
    it "is refused when it holds more rows than the page size" $
        forAll (traverse (\c -> (,) c <$> unpagedCounts c) unpagedCalls) $
            \askedFor -> ioProperty . fmap conjoin . forM askedFor $ \(c, n) -> do
                let rows = take (n + 1) (cycle (unpagedRows c n))
                result <- runOver n c n (honestAnswer rows)
                pure . counterexample (show (unpagedCall c, n, result)) $
                    result
                        === Left
                            ( ClientFailure
                                (unpagedCall c)
                                1
                                (IncompletePage (PageOverLimit 0 (n + 1) n))
                            )
    it "is whole when it holds exactly the page size" $
        forAll (traverse (\c -> (,) c <$> unpagedCounts c) unpagedCalls) $
            \askedFor -> ioProperty . fmap conjoin . forM askedFor $ \(c, n) -> do
                result <- runOver n c n (honestAnswer (unpagedRows c n))
                pure . counterexample (show (unpagedCall c, n, result)) $
                    result === Right ()

-- ---------------------------------------------------------------------------
-- Batches
-- ---------------------------------------------------------------------------

-- | One transaction a batch asks about, numbered from one.
data Entry = Entry
    { entryIndex :: Int
    , entryId :: TxId
    , entryTx :: ConwayTx
    }

-- | Distinct transactions, each under its own id.
entriesOf :: Int -> [Entry]
entriesOf n =
    [ Entry i (txIdTx tx) tx
    | i <- [1 .. n]
    , let tx = mkBasicTx (mkBasicTxBody & feeTxBodyL .~ Coin (toInteger i))
    ]

-- | The most rows the service puts in one answer.
rowCap :: Int
rowCap = 1000

{- | A call over a list of references: how a request names an entry, the row
an honest service answers for it, what reading that row back gives, and the
call itself, which reads back every row it was answered, in the order asked.
Each row carries what is particular to its entry, so a row dropped,
repeated or moved to another entry reads back differently.
-}
data Batched = Batched
    { batchedCall :: Call
    , batchedReference :: Entry -> Text
    , batchedRow :: Entry -> Value
    , batchedDigest :: Entry -> Text
    , batchedRun
        :: [Entry] -> Koios IO -> IO (Either ClientFailure [Text])
    }

idText :: Entry -> Text
idText = txIdHex . entryId

batchedCalls :: [Batched]
batchedCalls =
    [ Batched
        { batchedCall = CallTxInfo
        , batchedReference = idText
        , batchedRow = \e ->
            object
                [ "tx_hash" .= idText e
                , "block_height" .= entryIndex e
                , "inputs" .= ([] :: [Value])
                , "outputs" .= ([] :: [Value])
                ]
        , batchedDigest = \e -> idText e <> ":" <> shown (entryIndex e)
        , batchedRun = \es k ->
            fmap
                ( map
                    ( \i ->
                        txIdHex (txInfoId i) <> ":" <> shown (txInfoBlockHeight i)
                    )
                )
                <$> txInfo k (map entryId es)
        }
    , Batched
        { batchedCall = CallTxCbor
        , batchedReference = idText
        , batchedRow = \e ->
            object
                [ "tx_hash" .= idText e
                , "cbor" .= cborText e
                , "valid_contract" .= True
                ]
        , batchedDigest = \e -> idText e <> ":" <> cborText e
        , batchedRun = \es k ->
            fmap
                ( map
                    ( \c ->
                        txIdHex (txCborId c)
                            <> ":"
                            <> TE.decodeUtf8 (B16.encode (txCborBytes c))
                    )
                )
                <$> txCbor k (map entryId es)
        }
    , Batched
        { batchedCall = CallTxStatus
        , batchedReference = idText
        , batchedRow = \e ->
            object
                [ "tx_hash" .= idText e
                , "num_confirmations" .= entryIndex e
                ]
        , batchedDigest = \e -> idText e <> ":" <> shown (entryIndex e)
        , batchedRun = \es k ->
            fmap
                ( map
                    ( \s ->
                        txIdHex (txStatusId s)
                            <> ":"
                            <> maybe "none" shown (txStatusConfirmations s)
                    )
                )
                <$> txStatus k (map entryId es)
        }
    , Batched
        { batchedCall = CallUtxoInfo
        , batchedReference = (<> "#0") . idText
        , batchedRow = \e ->
            object
                [ "tx_hash" .= idText e
                , "tx_index" .= (0 :: Int)
                , "is_spent" .= even (entryIndex e)
                ]
        , batchedDigest = \e ->
            idText e <> "#0:" <> shown (even (entryIndex e))
        , batchedRun = \es k ->
            fmap
                ( map
                    ( \u ->
                        let TxIn i (TxIx ix) = utxoInfoReference u
                        in  txIdHex i
                                <> "#"
                                <> shown ix
                                <> ":"
                                <> shown (utxoInfoSpent u)
                    )
                )
                <$> utxoInfo k (NE.fromList [TxIn (entryId e) (TxIx 0) | e <- es])
        }
    ]
  where
    cborText =
        TE.decodeUtf8
            . B16.encode
            . serialize' (eraProtVerHigh @ConwayEra)
            . entryTx

-- | The references a request carries.
carried :: RawRequest -> [Text]
carried raw = case rawBody raw of
    JsonBody (Object fields) ->
        [ reference
        | key <- ["_tx_hashes", "_utxo_refs"]
        , Just (Array found) <- [KM.lookup key fields]
        , String reference <- toList found
        ]
    _ -> []

{- | The call over these entries, at this page size, against a service that
answers every request with the honest rows of the entries it names, the
answer to request number @i@ altered by the function. The requests it sent and
what it read back.
-}
runBatched
    :: Batched
    -> Int
    -> [Entry]
    -> (Int -> Exchange -> Exchange)
    -> IO ([RawRequest], Either ClientFailure [Text])
runBatched b size entries alter = do
    let table = Map.fromList [(batchedReference b e, e) | e <- entries]
        answerTo raw =
            honestAnswer
                [ batchedRow b e
                | reference <- carried raw
                , Just e <- [Map.lookup reference table]
                ]
    (transport, seen) <-
        scriptedTransport (\raw i -> pure (alter i (answerTo raw)))
    result <- batchedRun b entries (koiosWith size 10 transport)
    requests <- seen
    pure (requests, result)

{- | Page sizes below and above the service's cap, and a number of entries
whose first request is full: its limit is the smaller of the two.
-}
limitGrid :: [(Int, Int)]
limitGrid = [(3, 7), (rowCap + 500, rowCap + 1)]

-- | A page size and a number of entries that does not fit in one page of it.
batchGrid :: [(Int, Int)]
batchGrid = [(size, n) | size <- [1 .. 4], n <- [size + 1 .. 4 * size + 1]]

batchSpec :: Spec
batchSpec = describe "a batch of references" $ do
    it
        "is sent in requests of at most the page size, and every row comes back"
        $ once . ioProperty . fmap conjoin . forM batchGrid
        $ \(size, n) ->
            fmap conjoin . forM batchedCalls $ \b -> do
                let entries = take n universe
                (requests, result) <- runBatched b size entries (const id)
                pure
                    . counterexample
                        ( show (batchedCall b, size, n)
                            <> ": requests of "
                            <> show (map (length . carried) requests)
                            <> ", "
                            <> show result
                        )
                    $ conjoin
                        [ property (all ((<= size) . length . carried) requests)
                        , concatMap carried requests
                            === map (batchedReference b) entries
                        , result === Right (map (batchedDigest b) entries)
                        ]
    it "is sent in requests of at most the rows the service answers with"
        $ once
            . ioProperty
            . fmap conjoin
            . forM [(rowCap, rowCap + 1), (rowCap + 500, 2300), (5000, 2300)]
        $ \(size, n) -> fmap conjoin . forM batchedCalls $ \b -> do
            let entries = take n universe
            (requests, result) <- runBatched b size entries (const id)
            pure
                . counterexample
                    ( show (batchedCall b, size, n)
                        <> ": requests of "
                        <> show (map (length . carried) requests)
                    )
                $ conjoin
                    [ property (all ((<= rowCap) . length . carried) requests)
                    , concatMap carried requests
                        === map (batchedReference b) entries
                    , result === Right (map (batchedDigest b) entries)
                    ]
    it
        "is read by reference when the service answers each request out of order"
        $ once . ioProperty . fmap conjoin . forM batchGrid
        $ \(size, n) ->
            fmap conjoin . forM batchedCalls $ \b -> do
                let entries = take n universe
                    expected = map (batchedDigest b) entries
                (_, result) <- runBatched b size entries (const reversedRows)
                pure . counterexample (show (batchedCall b, size, n, result)) $
                    if batchedCall b == CallUtxoInfo
                        then fmap sort result === Right (sort expected)
                        else result === Right expected
    it "within the page size is one request"
        $ once
            . ioProperty
            . fmap conjoin
            . forM [(size, n) | size <- [1 .. 4], n <- [1 .. size]]
        $ \(size, n) -> fmap conjoin . forM batchedCalls $ \b -> do
            (requests, _) <- runBatched b size (take n universe) (const id)
            pure . counterexample (show (batchedCall b, size, n)) $
                length requests === 1
    it
        "is refused when a request's answer holds more rows than the request's limit"
        $ once . ioProperty . fmap conjoin . forM limitGrid
        $ \(size, n) ->
            fmap conjoin . forM batchedCalls $ \b -> do
                let limit = min rowCap size
                    tooMany =
                        honestAnswer (map (batchedRow b) (take (limit + 1) universe))
                (_, result) <-
                    runBatched
                        b
                        size
                        (take n universe)
                        (\i -> if i == 0 then const tooMany else id)
                pure . counterexample (show (batchedCall b, size, n, result)) $
                    result
                        === Left
                            ( ClientFailure
                                (batchedCall b)
                                1
                                (IncompletePage (PageOverLimit 0 (limit + 1) limit))
                            )
    it
        "is whole when a request's answer holds exactly the request's limit"
        $ once . ioProperty . fmap conjoin . forM limitGrid
        $ \(size, n) ->
            fmap conjoin . forM batchedCalls $ \b -> do
                let entries = take n universe
                (_, result) <- runBatched b size entries (const id)
                pure . counterexample (show (batchedCall b, size, n, result)) $
                    result === Right (map (batchedDigest b) entries)
    it "is refused whole when one of its requests is answered partially" $
        once . ioProperty . fmap conjoin . forM batchGrid $ \(size, n) ->
            fmap conjoin . forM batchedCalls $ \b -> do
                (_, result) <-
                    runBatched
                        b
                        size
                        (take n universe)
                        (\i -> if i == 1 then withStatus 206 else id)
                pure . counterexample (show (batchedCall b, size, n, result)) $
                    case result of
                        Left
                            ClientFailure
                                { failureCall = call
                                , failureReason = IncompletePage _
                                } -> call === batchedCall b
                        _ -> property False
  where
    universe = entriesOf 2300

-- ---------------------------------------------------------------------------
-- Failure names
-- ---------------------------------------------------------------------------

answered :: Int -> Int -> [(Text, Text)] -> BS.ByteString -> Exchange
answered attempts status headers body =
    Exchange
        { exchangeAttempts = attempts
        , exchangeWork = answerWork (Right (Answer status headers body))
        , exchangeResult =
            Right
                Answer
                    { answerStatus = status
                    , answerHeaders = headers
                    , answerBody = body
                    }
        }

unanswered :: Int -> NoAnswer -> Exchange
unanswered attempts reason =
    Exchange
        { exchangeAttempts = attempts
        , exchangeResult = Left reason
        , exchangeWork = answerWork (Left reason)
        }

tipWith :: Exchange -> IO (Either ClientFailure ())
tipWith ex = do
    (transport, _) <- scriptedTransport (\_ _ -> pure ex)
    void <$> tip (koiosWith 10 10 transport)

failureSpec :: Spec
failureSpec = describe "failure names carry the call, the attempts and the evidence" $ do
    let failsWith ex reason =
            tipWith ex
                `shouldReturn` Left
                    ClientFailure
                        { failureCall = CallTip
                        , failureAttempts = exchangeAttempts ex
                        , failureReason = reason
                        }
    it "a 429 is rate limited, with the wait asked" $
        failsWith
            (answered 5 429 [("retry-after", "7")] "slow down")
            (RateLimited (Just 7))
    it "a 5xx is server failing, with status and body" $
        failsWith (answered 5 503 [] "down") (ServerFailing 503 "down")
    it "a 401 is refused by the server" $
        failsWith
            (answered 1 401 [] "bad token")
            (RefusedByServer 401 "bad token")
    it "a 400 on a read is refused by the server" $
        failsWith
            (answered 1 400 [] "bad request")
            (RefusedByServer 400 "bad request")
    it "no connection is unreachable" $
        failsWith
            (unanswered 5 (NoConnection "refused"))
            (Unreachable "refused")
    it "no answer in time is timed out" $
        failsWith (unanswered 5 NoAnswerInTime) TimedOut
    it "a body cut off on the connection is an incomplete page" $
        failsWith
            (unanswered 5 (BodyCutOff "short"))
            (IncompletePage (PageCutOff 0 "short"))
    it "a request with no recording is not recorded" $
        failsWith (unanswered 1 (NoRecording "tip")) (NotRecorded "tip")
    it "a body that is not JSON is undecodable, at its position" $ do
        result <- tipWith (okJson [] "[{\"hash\": 12")
        case result of
            Left ClientFailure{failureReason = Undecodable _} -> pure ()
            other -> expectationFailure (show other)
    it "a row that does not decode is undecodable, at its path" $ do
        result <- tipWith (okJson [] "[{\"hash\": 12}]")
        case result of
            Left ClientFailure{failureReason = Undecodable f} ->
                T.unpack (decodePosition f) `shouldContain` "[0]"
            other -> expectationFailure (show other)

-- ---------------------------------------------------------------------------
-- Amounts on the wire
-- ---------------------------------------------------------------------------

{- | The amounts of an output row, held to what the ledger can hold as an
output value before any ledger value is built. A row whose amount is outside
that domain is refused as undecodable at its path, with the call and the
output reference, never an exception from the ledger's partial constructor.
The expectations are written from the ledger's domain: a coin and each asset
quantity are unsigned 64-bit, and a zero quantity holds nothing.
-}
amountSpec :: Spec
amountSpec =
    describe
        "wire amounts are held to the output-value domain before a ledger value is built"
        $ do
            forM_
                [
                    ( "a negative asset quantity"
                    , [goodRow, row "2000000" [String "-1"]]
                    , ["[1]", "asset_list[0]", "quantity"]
                    )
                ,
                    ( "an asset quantity of 2^64"
                    , [goodRow, row "2000000" [String (T.pack (show (word64Max + 1)))]]
                    , ["[1]", "asset_list[0]", "quantity"]
                    )
                ,
                    ( "a negative coin"
                    , [row "-1" [String "1"]]
                    , ["[0]", "value"]
                    )
                ,
                    ( "a coin of 2^64"
                    , [row (T.pack (show (word64Max + 1))) [String "1"]]
                    , ["[0]", "value"]
                    )
                ,
                    ( "one asset listed twice, each within the domain and the sum past it"
                    , [row "2000000" [String (T.pack (show (word64Max - 1))), String "2"]]
                    , ["[0]", "asset_list", "sum"]
                    )
                ,
                    ( "one asset listed at -1 and 2, whose sum is a valid 1"
                    , [row "2000000" [String "-1", String "2"]]
                    , ["[0]", "asset_list[0]", "quantity"]
                    )
                ,
                    ( "one asset listed at 2 and -1, whose sum is a valid 1"
                    , [row "2000000" [String "2", String "-1"]]
                    , ["[0]", "asset_list[1]", "quantity"]
                    )
                ,
                    ( "one asset listed at -1 and 1, whose sum is zero and holds nothing"
                    , [goodRow, row "2000000" [String "-1", String "1"]]
                    , ["[1]", "asset_list[0]", "quantity"]
                    )
                ,
                    ( "one asset listed at 2^64 and -1, whose sum is the largest valid quantity"
                    , [row "2000000" [String (T.pack (show (word64Max + 1))), String "-1"]]
                    , ["[0]", "asset_list[0]", "quantity"]
                    )
                ,
                    ( "one asset listed at 1, 2 and -1, whose sum is a valid 2"
                    , [row "2000000" [String "1", String "2", String "-1"]]
                    , ["[0]", "asset_list[2]", "quantity"]
                    )
                ]
                $ \(what, rows, fragments) ->
                    it
                        ( "refuses "
                            <> what
                            <> " at its row, naming the call and the output reference"
                        )
                        $ do
                            outcome <- decodedRows rows
                            case outcome of
                                Right
                                    (Left ClientFailure{failureCall = call, failureReason = Undecodable f}) -> do
                                        call `shouldBe` CallAssetUtxos
                                        forM_ fragments $ \fragment ->
                                            T.unpack (decodePosition f <> " " <> decodeReason f)
                                                `shouldContain` T.unpack fragment
                                        T.unpack (decodeReason f)
                                            `shouldContain` T.unpack (T.replicate 32 "ab" <> "#0")
                                Right other ->
                                    expectationFailure
                                        ("not refused as undecodable: " <> take 200 (show other))
                                Left escaped -> expectationFailure ("escaped as an exception: " <> escaped)
            forM_
                [ ("1", 1 :: Integer)
                , (T.pack (show word64Max), word64Max)
                ]
                $ \(quantity, expected) ->
                    it
                        ( "a quantity of "
                            <> T.unpack quantity
                            <> " and a coin at the top of the domain round-trip"
                        )
                        $ do
                            outcome <-
                                decodedRows [row (T.pack (show word64Max)) [String quantity]]
                            case outcome of
                                Right (Right [(_, output)]) -> do
                                    let MaryValue (Coin lovelace) (MultiAsset held) = output ^. valueTxOutL
                                    lovelace `shouldBe` word64Max
                                    (Map.lookup somePolicy held >>= Map.lookup someName)
                                        `shouldBe` Just expected
                                other ->
                                    expectationFailure
                                        ("did not decode: " <> either id (take 200 . show) other)
            forM_
                [
                    ( "one asset listed at 1 and 2"
                    , [String "1", String "2"]
                    , 3
                    )
                ,
                    ( "one asset listed at 0 and 2, the zero an entry the ledger value drops"
                    , [String "0", String "2"]
                    , 2
                    )
                ,
                    ( "one asset listed at the largest quantity less one, and 1"
                    , [String (T.pack (show (word64Max - 1))), String "1"]
                    , word64Max
                    )
                ]
                $ \(what, quantities, expected) ->
                    it
                        (what <> " is held as its sum, every entry within the domain")
                        $ do
                            outcome <- decodedRows [row "2000000" quantities]
                            case outcome of
                                Right (Right [(_, output)]) -> do
                                    let MaryValue _ (MultiAsset held) = output ^. valueTxOutL
                                    (Map.lookup somePolicy held >>= Map.lookup someName)
                                        `shouldBe` Just (expected :: Integer)
                                other ->
                                    expectationFailure
                                        ("did not decode: " <> either id (take 200 . show) other)
            it "a coin of zero decodes, the domain forbidding no zero on the wire" $ do
                outcome <- decodedRows [row "0" [String "1"]]
                case outcome of
                    Right (Right [(_, output)]) -> do
                        let MaryValue (Coin lovelace) _ = output ^. valueTxOutL
                        lovelace `shouldBe` 0
                    other ->
                        expectationFailure
                            ("did not decode: " <> either id (take 200 . show) other)
            it
                "a zero quantity on the wire decodes, and the output holds none of the asset"
                $ do
                    outcome <- decodedRows [row "2000000" [String "0"]]
                    case outcome of
                        Right (Right [(_, output)]) -> do
                            let MaryValue _ (MultiAsset held) = output ^. valueTxOutL
                            Map.findWithDefault
                                0
                                someName
                                (Map.findWithDefault Map.empty somePolicy held)
                                `shouldBe` 0
                        other ->
                            expectationFailure
                                ("did not decode: " <> either id (take 200 . show) other)
  where
    word64Max = 2 ^ (64 :: Int) - 1 :: Integer
    goodRow = row "2000000" [String "1"]
    row :: Text -> [Value] -> Value
    row lovelace quantities =
        object
            [ "tx_hash" .= T.replicate 32 "ab"
            , "tx_index" .= (0 :: Int)
            , "address"
                .= ( "addr_test1vp9nyjxd4pg6u5me3n379yu5kqy723uu5g5n96edt8m66ugf49x2v"
                        :: Text
                   )
            , "value" .= lovelace
            , "asset_list"
                .= [ object
                        [ "policy_id" .= policyHex somePolicy
                        , "asset_name" .= assetNameHex someName
                        , "quantity" .= quantity
                        ]
                   | quantity <- quantities
                   ]
            ]
    decodedRows rows = do
        let n = length rows
            range = "0-" <> T.pack (show (n - 1)) <> "/" <> T.pack (show n)
        (transport, _) <-
            scriptedTransport
                ( \_ _ ->
                    pure (okJson [("content-range", range)] (BSL.toStrict (encode rows)))
                )
        let k = koiosWith 10 10 transport
        outcome <-
            try
                ( assetUtxos k [(somePolicy, someName)] >>= \result -> evaluate (length (show result)) >> pure result
                )
        pure $ case outcome of
            Left e -> Left (takeWhile (/= '\n') (show (e :: SomeException)))
            Right result -> Right result

-- ---------------------------------------------------------------------------
-- Unknown facts
-- ---------------------------------------------------------------------------

once' :: BS.ByteString -> IO (Koios IO)
once' body = do
    (transport, _) <- scriptedTransport (\_ _ -> pure (okJson [] body))
    pure (koiosWith 10 10 transport)

reasonOf :: Either ClientFailure a -> Maybe FailureReason
reasonOf = either (Just . failureReason) (const Nothing)

stakeAccount :: AccountAddress
stakeAccount =
    AccountAddress
        Testnet
        (AccountId (ScriptHashObj (scriptHashOfByte 2)))

accountRow :: Text -> Value
accountRow status =
    object
        [ "stake_address" .= renderRewardAccount stakeAccount
        , "status" .= status
        ]

unknownSpec :: Spec
unknownSpec = describe "unknown is not false" $ do
    it "an empty tip answer is an unknown tip" $ do
        k <- once' "[]"
        reasonOf <$> tip k `shouldReturn` Just (UnknownFact UnknownTip)
    it "an empty epoch_params answer is an unknown epoch" $ do
        k <- once' "[]"
        reasonOf <$> epochParams k (EpochNo 9)
            `shouldReturn` Just (UnknownFact (UnknownEpoch (EpochNo 9)))
    it "a transaction absent from tx_info is an unknown transaction" $ do
        k <- once' "[]"
        let missing = someTxId
        reasonOf <$> txInfo k [missing]
            `shouldReturn` Just (UnknownFact (UnknownTransaction missing))
    it "a transaction absent from tx_cbor is an unknown transaction" $ do
        k <- once' "[]"
        reasonOf <$> txCbor k [someTxId]
            `shouldReturn` Just (UnknownFact (UnknownTransaction someTxId))
    it "a stake address with no row is an unknown registration" $ do
        k <- once' "[]"
        reasonOf <$> accountRegistered k stakeAccount
            `shouldReturn` Just
                ( UnknownFact
                    (UnknownRegistration (renderRewardAccount stakeAccount) Nothing)
                )
    it "a status other than registered or not registered is unknown" $ do
        k <- once' (BSL.toStrict (encode [accountRow "retired"]))
        reasonOf <$> accountRegistered k stakeAccount
            `shouldReturn` Just
                ( UnknownFact
                    ( UnknownRegistration
                        (renderRewardAccount stakeAccount)
                        (Just "retired")
                    )
                )
    it "registered is true and not registered is false" $ do
        yes <- once' (BSL.toStrict (encode [accountRow "registered"]))
        no <- once' (BSL.toStrict (encode [accountRow "not registered"]))
        accountRegistered yes stakeAccount `shouldReturn` Right True
        accountRegistered no stakeAccount `shouldReturn` Right False
    it "a transaction absent from tx_status is not yet seen" $ do
        k <- once' "[]"
        txStatus k [someTxId] `shouldReturn` Right [TxStatus someTxId Nothing]

someTxId :: TxId
someTxId = txIdOfByte 0xaa

-- ---------------------------------------------------------------------------
-- Submission
-- ---------------------------------------------------------------------------

submitSpec :: Spec
submitSpec = describe "submission" $ do
    it "a 400 is the server's refusal of the transaction, not a failure" $ do
        (transport, seen) <-
            scriptedTransport (\_ _ -> pure (answered 1 400 [] "BadInputsUTxO"))
        result <- submitTx (koiosWith 10 10 transport) signedTransaction
        result `shouldBe` Right (SubmitRefused "BadInputsUTxO")
        map rawRetry <$> seen `shouldReturn` [RetryUnanswered]
    it
        "a 400 that answers an attempt after the first is a refusal after an unanswered attempt"
        $ do
            (transport, _) <-
                scriptedTransport (\_ _ -> pure (answered 3 400 [] "BadInputsUTxO"))
            result <- submitTx (koiosWith 10 10 transport) signedTransaction
            result
                `shouldBe` Right (SubmitRefusedAfterUnanswered "BadInputsUTxO" 3)
    it "a 202 returns the accepted transaction id" $ do
        (transport, _) <-
            scriptedTransport
                ( \_ _ ->
                    pure (answered 1 202 [] (BSL.toStrict (encode (T.replicate 64 "a"))))
                )
        submitTx (koiosWith 10 10 transport) signedTransaction
            `shouldReturn` Right (SubmitAccepted someTxId)
    it "reads are retried as transient, submission only when unanswered" $ do
        (transport, seen) <- scriptedTransport (\_ _ -> pure (okJson [] "[]"))
        _ <- txStatus (koiosWith 10 10 transport) [someTxId]
        map rawRetry <$> seen `shouldReturn` [RetryTransient]
