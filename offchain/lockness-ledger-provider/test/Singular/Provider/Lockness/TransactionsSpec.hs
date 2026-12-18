{- |
Module      : Singular.Provider.Lockness.TransactionsSpec
Description : Transactions read by their exact ids through the session
License     : Apache-2.0

The recorded preprod registry token moved four times: those transactions
are the transactions asked for. Their bytes, their decoding and their ids
are read from the recordings, never typed. The archive that serves them is
a provider value over the recorded provider, because a read of several ids
in a chosen order is not a recorded exchange.
-}
module Singular.Provider.Lockness.TransactionsSpec (spec) where

import Cardano.Crypto.Hash (Hash, castHash, hashWith)
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx (isValidTxL, mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body (feeTxBodyL, mkBasicTxBody)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Hashes (HASH, unsafeMakeSafeHash)
import Cardano.Ledger.TxIn (TxId (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (forM_, void)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.List.NonEmpty (NonEmpty (..))
import Data.List.NonEmpty qualified as NE
import Data.Text qualified as Text
import Lens.Micro ((&), (.~), (^.))
import Lockness.Seam.Objects qualified as O
import Singular.Provider.Lockness qualified as Adapter
import Singular.Provider.Lockness.Fixtures
import Singular.Provider.Lockness.Providers
import Singular.Provider.Lockness.Recorded
import Singular.Registry.LedgerProvider
import Test.Hspec
    ( Spec
    , describe
    , it
    , runIO
    , shouldBe
    , shouldNotBe
    , shouldSatisfy
    )

spec :: Spec
spec = do
    recordings <- runIO loadRecordings
    path <- runIO expectedPath
    let recorded = withRecordedProvider recordings
        ids = map (txIdHex . movedTx) path
        idAt = (ids !!)
        held = map (recordedTransaction recordings . movedTx) path
        reading session asked = transactions session (NE.fromList asked)
        served = holdingTransactions held
        identities = map lookedUp . NE.toList

    describe "a transaction the archive holds" $ do
        it "is served with its bytes, its decoding and its validity" $
            recorded $ \p -> withSession (served p) $ \session -> do
                length path `shouldSatisfy` (> 1)
                forM_ path $ \moved -> do
                    let asked = txIdHex (movedTx moved)
                    reading session [asked] >>= \case
                        Right (HeldByArchive got :| []) -> do
                            archivedId got `shouldBe` asked
                            archivedCbor got
                                `shouldBe` recordedTransactionBytes
                                    recordings
                                    (movedTx moved)
                            archivedTx got
                                `shouldBe` recordedTransaction
                                    recordings
                                    (movedTx moved)
                            txIdTx (archivedTx got) `shouldBe` asked
                            archivedScriptValid got `shouldBe` True
                        other -> fail (show other)
        it "carries the validity flag its bytes carry" $
            recorded $ \p -> do
                let succeeding = unitTransaction 1 & isValidTxL .~ IsValid True
                    failing = unitTransaction 2 & isValidTxL .~ IsValid False
                withSession (holdingTransactions [succeeding, failing] p) $
                    \session ->
                        reading session [txIdTx failing, txIdTx succeeding]
                            >>= \case
                                Right found ->
                                    [ ( archivedScriptValid got
                                      , archivedTx got ^. isValidTxL
                                      )
                                    | HeldByArchive got <- NE.toList found
                                    ]
                                        `shouldBe` [ (False, IsValid False)
                                                   , (True, IsValid True)
                                                   ]
                                other -> fail (show other)

    describe "several ids in one read" $ do
        it
            "are answered one per asked position, in the asked order, a repeated id at both"
            $ recorded
            $ \p -> withSession (served p) $ \session -> do
                length ids `shouldSatisfy` (> 3)
                let asked =
                        [idAt 3, idAt 0, idAt 2, idAt 0, idAt 1]
                reading session asked >>= \case
                    Right found -> do
                        identities found `shouldBe` asked
                        map isHeld (NE.toList found)
                            `shouldBe` replicate (length asked) True
                        found NE.!! 1 `shouldBe` found NE.!! 3
                    other -> fail (show other)
        it "are one read of the provider's archive" $
            recorded $ \p -> do
                (traced, asked) <- tracing (served p)
                withSession traced $ \session -> do
                    before <- length . filter transactionRead <$> asked
                    _ <- reading session (take 3 ids)
                    after <- length . filter transactionRead <$> asked
                    after - before `shouldBe` 1

    describe "an id the archive does not hold" $ do
        it "is an entry of its own and fails no other entry" $
            recorded $ \p -> do
                let unknown = txIdHex (Text.replicate 64 "a")
                    asked = [idAt 0, idAt 2, unknown, idAt 1]
                    without = [tx | (n, tx) <- zip [0 :: Int ..] held, n /= 2]
                withSession (holdingTransactions without p) $ \session ->
                    reading session asked >>= \case
                        Right found -> do
                            identities found `shouldBe` asked
                            map isHeld (NE.toList found)
                                `shouldBe` [True, False, False, True]
                            NE.toList found !! 1
                                `shouldBe` NotHeldByArchive (idAt 2)
                            NE.toList found !! 2
                                `shouldBe` NotHeldByArchive unknown
                        other -> fail (show other)
        it "is answered for each asked id when the archive holds none" $
            recorded $ \p ->
                withSession (holdingTransactions [] p) $ \session -> do
                    found <- reading session (take 2 ids)
                    fmap (map isHeld . NE.toList) found
                        `shouldBe` Right [False, False]

    describe "an answer that cannot be of the asked ids" $ do
        let asked = take 3 ids
            answering change =
                answeringTransactions
                    (change . NE.map (archiveAnswer held))
        forM_
            [ ("fewer entries than asked", NE.fromList . NE.init)
            , ("more entries than asked", (<> (O.TransactionNotFound :| [])))
            , ("a body at a position that is not the asked id's", swapFirstTwo)
            ]
            $ \(what, change) ->
                it ("with " <> what <> " refuses the whole read") $
                    recorded $ \p ->
                        withSession (answering change p) $ \session ->
                            reading session asked >>= \case
                                Left failure ->
                                    failure `shouldSatisfy` isReadFailure
                                other -> fail (show other)
        forM_
            [ ("bytes that are not a transaction", hostile "not a transaction")
            ,
                ( "well-formed bytes that are not a transaction"
                , hostile (BS.pack [0x80])
                )
            ]
            $ \(what, (named, material)) ->
                it ("with " <> what <> " refuses the whole read, naming the id") $
                    recorded $ \p ->
                        withSession
                            ( answeringTransactions
                                ( NE.map $ \key ->
                                    if key == lockTxId named
                                        then O.TransactionFound material
                                        else archiveAnswer held key
                                )
                                p
                            )
                            $ \session ->
                                reading session [idAt 0, named, idAt 1]
                                    >>= \case
                                        Left (HistoryMaterialMismatch got _) ->
                                            got `shouldBe` named
                                        other -> fail (show other)
        it
            "with a transaction of another id than the asked one refuses the whole read, naming the asked id"
            $ recorded
            $ \p -> case held of
                tx : _ -> do
                    let (named, material) = relabelled tx
                    -- the control: the supplied parts do decode, to another id
                    named `shouldNotBe` txIdTx tx
                    withSession
                        ( answeringTransactions
                            ( NE.map $ \key ->
                                if key == lockTxId named
                                    then O.TransactionFound material
                                    else archiveAnswer held key
                            )
                            p
                        )
                        $ \session ->
                            reading session [idAt 0, named, idAt 1]
                                >>= \case
                                    Left (HistoryMaterialMismatch got why) ->
                                        (got, why)
                                            `shouldBe` ( named
                                                       , "the transaction supplied is not the one named"
                                                       )
                                    other -> fail (show other)
                [] -> fail "no recorded transaction"

    describe "a read that cannot be made" $ do
        forM_
            [ O.RefuseUnavailable (O.UnavailableRefusal "rebuilding")
            , O.RefuseNotCovered (O.NotCoveredRefusal O.OperationTransactions)
            ]
            $ \refusal ->
                it ("is refused as the token-path read refuses " <> show refusal) $
                    recorded $ \p -> do
                        let refused = refusing refusal p
                        read' <-
                            withSession refused $ \session ->
                                reading session (take 2 ids)
                        walked <-
                            Adapter.tokenPath refused network registryToken []
                        case (read', walked) of
                            (Left one, Left other) -> do
                                one `shouldBe` other
                                one `shouldSatisfy` isReadFailure
                            _ -> fail (show (void read', void walked))
        it "is refused as released once the session is over" $
            recorded $ \p -> do
                session <- withSession (served p) pure
                result <- reading session (take 2 ids)
                result
                    `shouldBe` Left
                        ( HistoryReadFailure
                            (ReleasedSession (sessionId session))
                        )

lookedUp :: TransactionLookup -> TxId
lookedUp = \case
    HeldByArchive got -> archivedId got
    NotHeldByArchive asked -> asked

isHeld :: TransactionLookup -> Bool
isHeld = \case
    HeldByArchive _ -> True
    NotHeldByArchive _ -> False

isReadFailure :: HistoryFailure -> Bool
isReadFailure = \case
    HistoryReadFailure _ -> True
    _ -> False

transactionRead :: Asked -> Bool
transactionRead = (== O.OperationTransactions) . askedOperation

swapFirstTwo :: NonEmpty a -> NonEmpty a
swapFirstTwo = \case
    first :| second : rest -> second :| first : rest
    single -> single

-- | A transaction no recording holds, told apart from another by its fee.
unitTransaction :: Integer -> ConwayTx
unitTransaction fee = mkBasicTx (mkBasicTxBody & feeTxBodyL .~ Coin fee)

{- | Bytes that are not a transaction, with the id the reader accepts for
them (the hash of the body bytes) and the material that carries them.
-}
hostile :: ByteString -> (TxId, O.TxMaterial)
hostile body =
    ( hashOfBytes body
    , O.TxMaterial
        (O.TransactionBody body)
        (O.WitnessSet (BS.pack [0xa0]))
        Nothing
        True
    )

{- | A transaction supplied under the id of its body followed by its witnesses.
The reader accepts that id, because it hashes the body part supplied, but the
four parts rebuild the same complete transaction, whose id is that of its
body alone.
-}
relabelled :: ConwayTx -> (TxId, O.TxMaterial)
relabelled tx = case materialOf tx of
    O.TxMaterial
        (O.TransactionBody body)
        (O.WitnessSet witnesses)
        auxiliary
        valid ->
            ( hashOfBytes (body <> witnesses)
            , O.TxMaterial
                (O.TransactionBody (body <> witnesses))
                (O.WitnessSet BS.empty)
                auxiliary
                valid
            )

-- | The id the reader accepts for these body bytes: their blake2b-256 hash.
hashOfBytes :: ByteString -> TxId
hashOfBytes bytes = TxId (unsafeMakeSafeHash (castHash digest))
  where
    digest :: Hash HASH ByteString
    digest = hashWith id bytes
