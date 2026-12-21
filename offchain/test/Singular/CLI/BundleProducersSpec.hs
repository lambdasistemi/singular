{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.CLI.BundleProducersSpec
Description : Which transactions a staged run's bundle carries as producers, and how they are read
License     : Apache-2.0

The producers of a run are the distinct transactions, other than the run's
own, that made an output one of its transactions spends, puts up as collateral
or reads as a reference input. The rows build runs of several transactions
that use outputs of several others in all three ways, with repeats, and compare
the answer with the ids written out from the construction, never from the code
under test. The read goes through a session that serves the given
transactions by id, so a transaction it does not hold, a failed read, a
transaction the chain lists as invalid and one served under another id are
each seen.
-}
module Singular.CLI.BundleProducersSpec (spec) where

import Cardano.Crypto.Hash (hashToBytes)
import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    , referenceInputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out (mkBasicTxOut)
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.Binary (serialize)
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core
    ( eraProtVerHigh
    , extractHash
    , mkBasicTx
    , mkBasicTxBody
    )
import Cardano.Ledger.Mary.Value (MaryValue (..))
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle (Producer (..))
import Cardano.Wallet.Tools.Ledger.Envelope
    ( TextEnvelope (..)
    , decodeTransactionEnvelope
    , hexText
    )
import Control.Monad (forM_)
import Data.ByteString (ByteString)
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as BL
import Data.IORef (modifyIORef', newIORef, readIORef)
import Data.List (isInfixOf)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict (Map)
import Data.Map.Strict qualified as Map
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Lens.Micro ((&), (.~))
import Singular.CLI.BundleProducers
    ( ProducerRefusal (..)
    , producerIdsOf
    , readProducers
    , renderProducerRefusal
    )
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider
    ( ArchivedTransaction (..)
    , HistoryFailure (..)
    , ReadFailure (..)
    , Session (..)
    , TransactionLookup (..)
    )
import Singular.Registry.StubSession (stubSession)
import Singular.Registry.Wallet
    ( Wallet (walletAddr)
    , parseSignKey
    , walletFromSignKey
    )
import Test.Hspec
    ( Spec
    , describe
    , expectationFailure
    , it
    , shouldBe
    , shouldNotSatisfy
    , shouldReturn
    , shouldSatisfy
    )

spec :: Spec
spec =
    describe
        "Singular.CLI.BundleProducers: the producers a run's bundle carries"
        $ do
            selection
            reading

-- ---------------------------------------------------------
-- The transactions the rows are made of
-- ---------------------------------------------------------

-- | A transaction that made two outputs, distinct from the others by its tag.
made :: Integer -> ConwayTx
made tag =
    mkBasicTx
        ( mkBasicTxBody
            & outputsTxBodyL
                .~ StrictSeq.fromList
                    [ mkBasicTxOut
                        walletAddress
                        (MaryValue (Coin (tag * 1_000_000 + n)) mempty)
                    | n <- [1, 2]
                    ]
        )

-- | A transaction using these outputs: spent, put up as collateral, read.
using :: [TxIn] -> [TxIn] -> [TxIn] -> ConwayTx
using spent collateral referenced =
    mkBasicTx
        ( mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList spent
            & collateralInputsTxBodyL .~ Set.fromList collateral
            & referenceInputsTxBodyL .~ Set.fromList referenced
            & outputsTxBodyL
                .~ StrictSeq.singleton
                    (mkBasicTxOut walletAddress (MaryValue (Coin 1_000_000) mempty))
        )

walletAddress :: Addr
walletAddress =
    either
        (error . ("walletAddress: " <>))
        (walletAddr . walletFromSignKey 42)
        (parseSignKey (B16.encode (BC.replicate 32 'p')))

-- | The output of a transaction at an index.
at :: ConwayTx -> Integer -> TxIn
at tx index = TxIn (txIdTx tx) (TxIx (fromIntegral index))

identityOf :: ConwayTx -> ByteString
identityOf tx = let TxId h = txIdTx tx in hashToBytes (extractHash h)

-- ---------------------------------------------------------
-- Which transactions
-- ---------------------------------------------------------

selection :: Spec
selection = describe "which transactions" $ do
    let a = made 1
        b = made 2
        c = made 3
        d = made 4
        first' =
            using [at a 0, at a 1] [at b 0] [at c 0]
        second' =
            using [at first' 0, at d 0] [at b 1] [at c 1, at a 0]
        run = [first', second']

    it
        "names the producers of the spent, collateral and reference inputs, once each, in build order, without the run's own transactions"
        $ producerIdsOf run
            `shouldBe` map txIdTx [a, b, c, d]

    it
        "names the same producers whatever the order a transaction's inputs were given in"
        $ producerIdsOf
            [ using [at a 1, at a 0] [at b 0] [at c 0]
            , using [at d 0] [] []
            ]
            `shouldBe` map txIdTx [a, b, c, d]

    it "names no producer for a run that uses only what it made itself" $
        producerIdsOf [first', using [at first' 0] [] []]
            `shouldNotSatisfy` (txIdTx first' `elem`)

    it
        "names exactly the producers that the run's inputs name, nothing else"
        $ producerIdsOf [using [at a 0] [] []] `shouldBe` [txIdTx a]

-- ---------------------------------------------------------
-- The read
-- ---------------------------------------------------------

-- | A session that serves these transactions by id and records what it is asked.
serving
    :: Map TxId ConwayTx
    -> IO (Session NoWitness IO, IO [[TxId]])
serving held = do
    asked <- newIORef []
    let answer ids = do
            modifyIORef' asked (<> [NE.toList ids])
            pure . Right $ NE.map look ids
        look identity = case Map.lookup identity held of
            Nothing -> NotHeldByArchive identity
            Just tx -> HeldByArchive (archived identity tx)
    pure (stubSession{transactions = answer}, readIORef asked)

archived :: TxId -> ConwayTx -> ArchivedTransaction
archived identity tx =
    ArchivedTransaction
        { archivedId = identity
        , archivedCbor = BL.toStrict (serialize (eraProtVerHigh @ConwayEra) tx)
        , archivedTx = tx
        , archivedScriptValid = True
        }

reading :: Spec
reading = describe "the read" $ do
    let a = made 1
        b = made 2
        c = made 3
        everything = Map.fromList [(txIdTx t, t) | t <- [a, b, c]]
        ids = map txIdTx [a, b, c]

    it
        "reads the producers by id in one read, in order, each recorded under its body's hash with the transaction as served"
        $ do
            (session, asked) <- serving everything
            result <- readProducers session ids
            asked `shouldReturn` [ids]
            case result of
                Left refusal -> expectationFailure (renderProducerRefusal refusal)
                Right producers -> do
                    map producerIdentity producers `shouldBe` map identityOf [a, b, c]
                    map
                        (fmap txIdTx . decodeTransactionEnvelope . producerEnvelope)
                        producers
                        `shouldBe` map (Right . txIdTx) [a, b, c]
                    map (envelopeType . producerEnvelope) producers
                        `shouldBe` replicate 3 "Tx ConwayEra"

    it "reads nothing for a run that needs no producer" $ do
        (session, asked) <- serving everything
        readProducers session [] `shouldReturn` Right []
        asked `shouldReturn` []

    it
        "names the transaction the archive does not hold, and no bundle is made without it"
        $ do
            (session, _) <- serving (Map.delete (txIdTx b) everything)
            result <- readProducers session ids
            result `shouldBe` Left (ProducerNotHeld (txIdTx b))
            either renderProducerRefusal (const "") result
                `shouldSatisfy` (hexText (identityOf b) `isInfixOf`)

    it "names a failed read and every transaction it was asked for" $ do
        let failure = HistoryReadFailure (BackendReadFailure "the provider is gone")
            session = stubSession{transactions = \_ -> pure (Left failure)}
        result <- readProducers session ids
        result `shouldBe` Left (ProducerReadFailed ids failure)
        let said = either renderProducerRefusal (const "") result
        forM_ [a, b, c] $ \tx ->
            said `shouldSatisfy` (hexText (identityOf tx) `isInfixOf`)

    it "refuses a transaction the chain lists as invalid, naming it" $ do
        said <- refusedAsInvalid b
        said `shouldSatisfy` (hexText (identityOf b) `isInfixOf`)
        said `shouldSatisfy` ("made no output" `isInfixOf`)

    it
        "says an invalid transaction with a collateral return made only that return" $ do
        let withReturn =
                b
                    & bodyTxL . collateralReturnTxBodyL
                        .~ SJust (mkBasicTxOut walletAddress (MaryValue (Coin 7) mempty))
        said <- refusedAsInvalid withReturn
        said `shouldSatisfy` (hexText (identityOf withReturn) `isInfixOf`)
        said `shouldSatisfy` ("only its collateral return" `isInfixOf`)
        said `shouldNotSatisfy` ("made no output" `isInfixOf`)

    it
        "refuses a transaction whose body is not the asked id's, naming the asked id"
        $ do
            let wrong = (archived (txIdTx a) b)
                session =
                    stubSession
                        { transactions = \asked ->
                            pure (Right (NE.map (const (HeldByArchive wrong)) asked))
                        }
            readProducers session [txIdTx a] >>= \case
                Left (ProducerUnusable named _) -> named `shouldBe` txIdTx a
                other -> expectationFailure ("not refused as unusable: " <> show other)

-- | The words of the refusal when the chain lists this transaction as invalid.
refusedAsInvalid :: ConwayTx -> IO String
refusedAsInvalid tx = do
    let identity = txIdTx tx
        invalid = (archived identity tx){archivedScriptValid = False}
        session =
            stubSession
                { transactions = \asked ->
                    pure . Right $ NE.map (const (HeldByArchive invalid)) asked
                }
    readProducers session [identity] >>= \case
        Left refusal@(ProducerUnusable named _) -> do
            named `shouldBe` identity
            pure (renderProducerRefusal refusal)
        other -> do
            expectationFailure ("not refused as unusable: " <> show other)
            pure ""
