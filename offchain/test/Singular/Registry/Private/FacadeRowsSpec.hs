module Singular.Registry.Private.FacadeRowsSpec (spec) where

import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx
    ( collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , feeTxBodyL
    , inputsTxBodyL
    , isValidTxL
    , mkBasicTx
    , mkBasicTxBody
    , outputsTxBodyL
    , referenceInputsTxBodyL
    , txIdTx
    )
import Cardano.Ledger.Api.Tx.Out (TxOut, mkBasicTxOut)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Mary.Value (MaryValue (..), MultiAsset (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Node.Client.N2C.ChainSync (HeaderPoint)
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Exception (IOException, try)
import Control.Monad (forM_)
import Data.Aeson
    ( Key
    , Object
    , Value (..)
    , eitherDecode
    , eitherDecodeStrict'
    , encode
    , object
    , (.=)
    )
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Lazy qualified as LBS
import Data.ByteString.Short qualified as SBS
import Data.Foldable (toList)
import Data.List (sort)
import Data.Map.Strict qualified as Map
import Data.Maybe.Strict (StrictMaybe (..))
import Data.Sequence.Strict qualified as Seq
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8, encodeUtf8)
import Data.Word (Word64, Word8)
import Lens.Micro ((&), (.~))
import Network.HTTP.Types (HeaderName, Status, status200)
import Network.Wai (Request (..), defaultRequest)
import Ouroboros.Consensus.HardFork.Combinator.AcrossEras
    ( OneEraHash (..)
    )
import Ouroboros.Network.Block qualified as Chain
import Singular.Registry.NetworkTime (validateNetworkTime)
import Singular.Registry.NetworkTimeSpec (loadNetworkFixture)
import Singular.Registry.Private.Archive
import Singular.Registry.Private.Codec qualified as Codec
import Singular.Registry.Private.Facade
    ( SlotLocator
    , archiveAnswer
    , networkLocator
    )
import Singular.Registry.TxBuilder.BookingFixture (payer)
import Singular.Testing.Transactions (txIdOfByte)
import Test.Hspec

{- | The rows the development network's Koios facade answers for the
transactions of its archive, against the keys the public service's recorded
answer carries.
-}
spec :: Spec
spec = describe "Devnet Koios facade transaction rows" $ do
    it "answers a tx_cbor row with every key the recorded public row has" $ do
        recorded <- recordedKeys
        rows <- rowsOf cbor everyone
        Set.size recorded `shouldSatisfy` (> 1)
        length rows `shouldBe` length everyone
        forM_ rows $ \row -> missingKeys recorded row `shouldBe` []
    it "notices a recorded key the row does not carry" $ do
        recorded <- recordedKeys
        rows <- rowsOf cbor [firstOne]
        forM_ rows $ \row ->
            missingKeys (Set.insert "no_such_key" recorded) row
                `shouldBe` ["no_such_key"]
    forM_ [(cbor, "tx_cbor"), (info, "tx_info")] $ \(route, name) -> do
        it ("answers one " <> name <> " row for each asked transaction") $ do
            rows <- rowsOf route (reverse everyone)
            sort (map (KeyMap.lookup "tx_hash") rows)
                `shouldBe` sort [Just (String (hashOf t)) | t <- everyone]
        it
            ( "gives each "
                <> name
                <> " row the location and time of its own block"
            )
            $ do
                rows <- rowsOf route (reverse everyone)
                forM_ everyone $ \expected -> do
                    row <- rowFor expected rows
                    forM_ (locationKeys expected) $ \(key, value) ->
                        (hashOf expected, key, KeyMap.lookup key row)
                            `shouldBe` (hashOf expected, key, Just value)
        it
            ( "keeps the validity of each transaction in its "
                <> name
                <> " row"
            )
            $ do
                rows <- rowsOf route everyone
                forM_ everyone $ \expected -> do
                    row <- rowFor expected rows
                    (hashOf expected, KeyMap.lookup "valid_contract" row)
                        `shouldBe` (hashOf expected, Just (Bool (valid expected)))
    it "keeps the transaction bytes of each tx_cbor row" $ do
        rows <- rowsOf cbor everyone
        forM_ everyone $ \expected -> do
            row <- rowFor expected rows
            KeyMap.lookup "cbor" row
                `shouldBe` Just (String (hex (archivedCBOR (recordOf expected))))
    it "keeps each tx_info row's keys, with the epoch and the time added" $ do
        rows <- rowsOf info everyone
        forM_ rows $ \row ->
            keysOf row
                `shouldBe` sort
                    [ "tx_hash"
                    , "block_height"
                    , "block_hash"
                    , "absolute_slot"
                    , "epoch_no"
                    , "tx_timestamp"
                    , "inputs"
                    , "reference_inputs"
                    , "outputs"
                    , "valid_contract"
                    ]
    it "keeps each input, reference input and output of a tx_info row" $ do
        rows <- rowsOf info everyone
        forM_ everyone $ \expected -> do
            row <- rowFor expected rows
            (hashOf expected, sort (outputsOf "inputs" row))
                `shouldBe` (hashOf expected, sort (inputsOf expected))
            (hashOf expected, sort (outputsOf "reference_inputs" row))
                `shouldBe` (hashOf expected, sort (referencesOf expected))
            (hashOf expected, outputsOf "outputs" row)
                `shouldBe` (hashOf expected, producedOf expected)
    it "answers the asked transactions only" $ do
        locator <- devnetLocator
        one <- rowsWith locator cbor [hashOf secondOne]
        map (KeyMap.lookup "tx_hash") one
            `shouldBe` [Just (String (hashOf secondOne))]
        none <- rowsWith locator cbor [Codec.txIdHex (txIdOfByte 99)]
        none `shouldBe` []
    forM_ [(cbor, "tx_cbor"), (info, "tx_info")] $ \(route, name) ->
        it
            ( "answers an unknown transaction with no row for the "
                <> name
                <> " route even when no time can be acquired"
            )
            $ do
                (answerStatus, _, body, _) <-
                    answerWith
                        (fail "the time facts cannot be acquired")
                        route
                        [Codec.txIdHex (txIdOfByte 99)]
                answerStatus `shouldBe` status200
                (eitherDecode body :: Either String [Object])
                    `shouldBe` Right []
    forM_ [(cbor, "tx_cbor"), (info, "tx_info")] $ \(route, name) -> do
        it ("fails the " <> name <> " answer when no block can be placed") $ do
            failing <-
                try (answerWith unplaceable route (map hashOf everyone))
            refusalOf failing `shouldBe` Just (refusal 1234)
        it
            ( "fails the whole "
                <> name
                <> " answer when one of the blocks cannot be placed"
            )
            $ do
                locator <- devnetLocator
                failing <-
                    try
                        ( answerWith
                            (pure (unplaceableAt (SlotNo 2510) locator))
                            route
                            (map hashOf everyone)
                        )
                refusalOf failing `shouldBe` Just (refusal 2510)
    it "does not ask where blocks are for a status answer" $ do
        (_, _, body, _) <-
            answerWith
                (fail "the status answer asked for the time")
                "/api/v1/tx_status"
                [hashOf firstOne]
        decoded <- either fail pure (eitherDecode body)
        decoded
            `shouldBe` [ object
                            [ "tx_hash" .= hashOf firstOne
                            , "num_confirmations" .= (3 :: Int)
                            ]
                       ]
    it "leaves the document of a followed block as it was" $ do
        locator <- devnetLocator
        (_, _, _, origin) <-
            answerWith (pure locator) cbor [hashOf firstOne]
        material <- case origin of
            Object fields
                | Just (Array blocks) <- KeyMap.lookup "blocks" fields
                , [Object block] <- toList blocks
                , Just (Array transactions) <-
                    KeyMap.lookup "transactions" block
                , [Object followed] <- toList transactions
                , Just (Object inner) <- KeyMap.lookup "material" followed ->
                    pure inner
            _ -> fail "the origin document has an unexpected shape"
        keysOf material
            `shouldBe` sort
                [ "tx_hash"
                , "block_height"
                , "block_hash"
                , "absolute_slot"
                , "inputs"
                , "reference_inputs"
                , "outputs"
                , "valid_contract"
                ]

-- | The rows of an answer to the given transactions.
rowsOf :: Text -> [Expected] -> IO [Object]
rowsOf route asked = do
    locator <- devnetLocator
    rowsWith locator route (map hashOf asked)

rowsWith :: SlotLocator -> Text -> [Text] -> IO [Object]
rowsWith locator route hashes = do
    (answerStatus, _, body, _) <- answerWith (pure locator) route hashes
    answerStatus `shouldBe` status200
    either fail pure (eitherDecode body)

-- | The row an answer holds for one transaction: exactly one.
rowFor :: Expected -> [Object] -> IO Object
rowFor expected rows =
    case [ row
         | row <- rows
         , KeyMap.lookup "tx_hash" row == Just (String (hashOf expected))
         ] of
        [row] -> pure row
        other ->
            fail
                ( "expected one row of "
                    <> Text.unpack (hashOf expected)
                    <> ", got "
                    <> show (length other)
                )

-- | The facade's answer for the archive below, as the server gives it.
answerWith
    :: IO SlotLocator
    -> Text
    -> [Text]
    -> IO (Status, [(HeaderName, ByteString)], LBS.ByteString, Value)
answerWith locator route hashes =
    archiveAnswer
        locator
        archive
        defaultRequest
            { requestMethod = "POST"
            , rawPathInfo = encodeUtf8 route
            }
        (LBS.toStrict (encode (object ["_tx_hashes" .= hashes])))

cbor, info :: Text
cbor = "/api/v1/tx_cbor"
info = "/api/v1/tx_info"

-- | Keys of the first row of the recorded public service's tx_cbor answer.
recordedKeys :: IO (Set Text)
recordedKeys = do
    bytes <-
        BS.readFile
            "test/fixtures/exchanges/preprod/tx_cbor-08b0dfdcc4b1e901.json"
    recording <- either fail pure (eitherDecodeStrict' bytes)
    body <- case recording of
        Object fields
            | Just (Object answer) <- KeyMap.lookup "answer" fields
            , Just (String text) <- KeyMap.lookup "body" answer ->
                pure text
        _ -> fail "the recorded answer has an unexpected shape"
    rows <-
        either fail pure (eitherDecodeStrict' (encodeUtf8 body))
            :: IO [Object]
    case rows of
        row : _ -> pure (Set.fromList (Key.toText <$> KeyMap.keys row))
        [] -> fail "the recorded answer has no row"

missingKeys :: Set Text -> Object -> [Text]
missingKeys required row =
    [ key
    | key <- Set.toList required
    , not (KeyMap.member (Key.fromText key) row)
    ]

keysOf :: Object -> [Text]
keysOf = sort . map Key.toText . KeyMap.keys

-- | An output as a row lists it: transaction hash, index, amount, address.
type Listed = (Text, Integer, Integer, Text)

-- | The outputs a row lists under a key, read from the row alone.
outputsOf :: Key -> Object -> [Listed]
outputsOf key row = case KeyMap.lookup key row of
    Just (Array values) -> map listed (toList values)
    _ -> []
  where
    listed (Object entry) =
        ( text "tx_hash" entry
        , integer "tx_index" entry
        , integer "value" entry
        , case KeyMap.lookup "payment_addr" entry of
            Just (Object address) -> text "bech32" address
            _ -> "no payment address"
        )
    listed _ = ("not an output", 0, 0, "")
    text field entry = case KeyMap.lookup field entry of
        Just (String value) -> value
        _ -> "no " <> Key.toText field
    integer field entry = case KeyMap.lookup field entry of
        Just (Number value) -> truncate value
        _ -> -1

-- | The failure of a locator that cannot place a slot.
refusal :: Word64 -> String
refusal slot =
    "user error (the network cannot place slot " <> show slot <> ")"

refusalOf :: Either IOException a -> Maybe String
refusalOf = either (Just . show) (const Nothing)

number :: Word64 -> Value
number = Number . fromIntegral

-- * The chain the facade is asked about

{- | What a transaction of the archive below must be answered with. The block
values are worked out by hand from the development network's genesis: it
starts at 1791137600 s with 0.1 s slots and 500-slot epochs, so slot 1234
starts 123.4 s later, in epoch 2.
-}
data Expected = Expected
    { transaction :: ConwayTx
    , valid :: Bool
    , blockByte :: Word8
    , blockSlot :: Word64
    , blockHeight :: Word64
    , blockEpoch :: Word64
    , blockSeconds :: Word64
    , inputsOf :: [Listed]
    , referencesOf :: [Listed]
    , producedOf :: [Listed]
    }

hashOf :: Expected -> Text
hashOf = Codec.txIdHex . txIdTx . transaction

-- | The keys both kinds of row carry for the block of their transaction.
locationKeys :: Expected -> [(Key, Value)]
locationKeys expected =
    [ ("block_hash", String (Text.replicate 32 byteHex))
    , ("block_height", number (blockHeight expected))
    , ("epoch_no", number (blockEpoch expected))
    , ("absolute_slot", number (blockSlot expected))
    , ("tx_timestamp", number (blockSeconds expected))
    ]
  where
    byteHex = decodeUtf8 (B16.encode (BS.singleton (blockByte expected)))

everyone :: [Expected]
everyone = [firstOne, secondOne, thirdOne]

firstOne, secondOne, thirdOne :: Expected
firstOne =
    Expected
        { transaction = firstTx
        , valid = True
        , blockByte = 0xab
        , blockSlot = 1234
        , blockHeight = 7
        , blockEpoch = 2
        , blockSeconds = 1_791_137_723
        , inputsOf = [seen firstInput 10_000_000, seen otherInput 3_000_000]
        , referencesOf = []
        , producedOf = produced firstTx [4_000_000, 8_500_000]
        }
secondOne =
    Expected
        { transaction = secondTx
        , valid = True
        , blockByte = 0xcd
        , blockSlot = 2510
        , blockHeight = 8
        , blockEpoch = 5
        , -- 251.0 s after the system start
          blockSeconds = 1_791_137_851
        , inputsOf = [seen secondInput 6_000_000]
        , referencesOf = [seen referenced 2_000_000]
        , producedOf = produced secondTx [5_500_000]
        }
thirdOne =
    Expected
        { transaction = failedTx
        , valid = False
        , blockByte = 0xef
        , blockSlot = 3001
        , blockHeight = 9
        , blockEpoch = 6
        , -- 300.1 s after the system start, in whole seconds
          blockSeconds = 1_791_137_900
        , inputsOf = [seen failedInput 4_000_000]
        , referencesOf = []
        , producedOf = produced failedTx [3_000_000]
        }

firstInput
    , otherInput
    , secondInput
    , referenced
    , failedInput
    , collateral
        :: TxIn
firstInput = TxIn (txIdOfByte 10) (TxIx 0)
otherInput = TxIn (txIdOfByte 12) (TxIx 3)
secondInput = TxIn (txIdOfByte 11) (TxIx 0)
referenced = TxIn (txIdOfByte 13) (TxIx 1)
failedInput = TxIn (txIdOfByte 14) (TxIx 0)
collateral = TxIn (txIdOfByte 15) (TxIx 0)

firstTx, secondTx, failedTx :: ConwayTx
firstTx = spend [firstInput, otherInput] [] 170_000 [4_000_000, 8_500_000]
secondTx = spend [secondInput] [referenced] 180_000 [5_500_000]
failedTx =
    mkBasicTx
        ( mkBasicTxBody
            & inputsTxBodyL .~ Set.singleton failedInput
            & collateralInputsTxBodyL .~ Set.singleton collateral
            & collateralReturnTxBodyL .~ SJust (output 900_000)
            & outputsTxBodyL .~ Seq.fromList [output 3_000_000]
            & feeTxBodyL .~ Coin 190_000
        )
        & isValidTxL .~ IsValid False

spend :: [TxIn] -> [TxIn] -> Integer -> [Integer] -> ConwayTx
spend inputs references fee amounts =
    mkBasicTx
        ( mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList inputs
            & referenceInputsTxBodyL .~ Set.fromList references
            & outputsTxBodyL .~ Seq.fromList (map output amounts)
            & feeTxBodyL .~ Coin fee
        )

-- | A spendable output as the rows list it.
seen :: TxIn -> Integer -> Listed
seen (TxIn identity (TxIx index)) amount =
    ( Codec.txIdHex identity
    , fromIntegral index
    , amount
    , Codec.renderAddress payer
    )

-- | The outputs a transaction creates, as the rows list them.
produced :: ConwayTx -> [Integer] -> [Listed]
produced tx amounts =
    [ (Codec.txIdHex (txIdTx tx), index, amount, Codec.renderAddress payer)
    | (index, amount) <- zip [0 ..] amounts
    ]

output :: Integer -> TxOut ConwayEra
output amount =
    mkBasicTxOut payer (MaryValue (Coin amount) (MultiAsset Map.empty))

-- | Three blocks, at slots 1234, 2510 and 3001, each holding one transaction.
archive :: Archive
archive =
    either (error . show) id $
        appendBlock (pointAt 0xab 1234) (SlotNo 1234) 7 [firstTx] genesis
            >>= appendBlock (pointAt 0xcd 2510) (SlotNo 2510) 8 [secondTx]
            >>= appendBlock (pointAt 0xef 3001) (SlotNo 3001) 9 [failedTx]
  where
    genesis =
        emptyArchive
            ( Map.fromList
                [ (firstInput, output 10_000_000)
                , (otherInput, output 3_000_000)
                , (secondInput, output 6_000_000)
                , (referenced, output 2_000_000)
                , (failedInput, output 4_000_000)
                , (collateral, output 1_000_000)
                ]
            )

pointAt :: Word8 -> Word64 -> HeaderPoint
pointAt byte slot =
    Chain.BlockPoint
        (SlotNo slot)
        (OneEraHash (SBS.toShort (BS.replicate 32 byte)))

recordOf :: Expected -> ArchivedTransaction
recordOf expected =
    case [ tx
         | block <- archiveBlocks archive
         , tx <- archivedTransactions block
         , archivedId tx == txIdTx (transaction expected)
         ] of
        tx : _ -> tx
        [] -> error "the archive does not hold the transaction"

hex :: ByteString -> Text
hex = decodeUtf8 . B16.encode

-- * What places a block in time

-- | The development network's own recorded time and epoch data.
devnetLocator :: IO SlotLocator
devnetLocator = do
    (manifest, genesis, history, _) <- loadNetworkFixture "devnet"
    networkLocator
        <$> either
            (fail . show)
            pure
            (validateNetworkTime 42 manifest genesis history)

-- | A network that cannot place any slot.
unplaceable :: IO SlotLocator
unplaceable = pure cannotPlace

-- | A locator that fails for one slot and places the others as given.
unplaceableAt :: SlotNo -> SlotLocator -> SlotLocator
unplaceableAt bad placed slot
    | slot == bad = cannotPlace slot
    | otherwise = placed slot

cannotPlace :: SlotNo -> IO a
cannotPlace (SlotNo slot) =
    fail ("the network cannot place slot " <> show slot)
