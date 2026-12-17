{- |
Module      : Singular.Provider.Lockness.WalkSpec
Description : The path of the registry's state token, walked over recordings
License     : Apache-2.0

The preprod registry's state token was minted and moved four times. The
expected path comes from the recorded @tx_info@ answers
(@expected/unique-token-walk.json@); every output and transaction byte is
compared with what the ledger reads in the recorded @tx_cbor@ answers.
-}
module Singular.Provider.Lockness.WalkSpec (spec) where

import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Alonzo.Tx (IsValid (..))
import Cardano.Ledger.Api.Tx
    ( bodyTxL
    , isValidTxL
    , mkBasicTx
    , txIdTx
    , witsTxL
    )
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , collateralReturnTxBodyL
    , inputsTxBodyL
    , mintTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    , referenceInputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( TxOut
    , addrTxOutL
    , mkBasicTxOut
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (..))
import Cardano.Ledger.Binary (EncCBOR, serialize')
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Mary.Value
    ( MaryValue (..)
    , MultiAsset (..)
    )
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (forM, forM_, void)
import Data.Aeson (Value (..))
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString (ByteString)
import Data.Foldable (toList)
import Data.List (nub, (\\))
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Vector qualified as V
import GHC.Exts qualified as Exts
import Lens.Micro ((&), (.~), (^.))
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Provider (Provider (..))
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
    , shouldSatisfy
    )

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

spec :: Spec
spec = do
    recordings <- runIO loadRecordings
    path <- runIO expectedPath
    let created = map movedCreated path
        ids = map (txIdHex . movedTx) path
        walk checkpoints p =
            Adapter.tokenPath p network registryToken checkpoints
        walked checkpoints p =
            walk checkpoints p >>= either (fail . show) pure
        recorded = withRecordedProvider recordings
        summary found =
            ( pathEnd found
            , map historicalId (pathSteps found)
            )
        inputsOf set =
            [ (r, recordedOutput recordings r)
            | r <- Set.toAscList set
            ]

    describe "the recorded preprod registry token" $ do
        it "moved at least three times after its mint" $
            length path `shouldSatisfy` (>= 4)
        it "is walked whole, oldest first, from its mint" $
            recorded $ \p -> do
                found <- walked [] p
                summary found `shouldBe` (MintReached, ids)
        it "carries each transaction and output as the chain holds it" $
            recorded $ \p -> do
                found <- walked [] p
                forM_ (zip path (pathSteps found)) $ \(m, step) -> do
                    let tx = recordedTransaction recordings (movedTx m)
                        body = tx ^. bodyTxL
                    historicalCbor step
                        `shouldBe` recordedTransactionBytes
                            recordings
                            (movedTx m)
                    historicalTx step `shouldBe` tx
                    historicalId step `shouldBe` txIdTx tx
                    createdOutputs step
                        `shouldBe` recordedOutputs recordings (movedTx m)
                    spentOutputs step
                        `shouldBe` inputsOf (body ^. inputsTxBodyL)
                    referenceOutputs step
                        `shouldBe` inputsOf
                            (body ^. referenceInputsTxBodyL)
                    scriptValid step `shouldBe` True
                    forM_ (movedSpent m) $ \spent ->
                        map fst (spentOutputs step)
                            `shouldSatisfy` elem spent
                -- the recorded transactions read reference scripts
                concatMap referenceOutputs (pathSteps found)
                    `shouldSatisfy` (not . null)
        it "stops at a checkpoint and returns only what came after" $
            recorded $ \p ->
                forM_ [0 .. length path - 2] $ \n -> do
                    let checkpoint = created !! n
                    found <- walked [checkpoint] p
                    summary found
                        `shouldBe` ( CheckpointMet checkpoint
                                   , drop (n + 1) ids
                                   )
        it "returns no step when the checkpoint holds the token now" $
            recorded $ \p -> do
                let current = last created
                found <- walked [current] p
                summary found `shouldBe` (CheckpointMet current, [])
        it "meets the newest of several, passing a rolled-back one" $
            recorded $ \p -> do
                let rolledBack = TxIn (txIdHex (Text.replicate 64 "a")) (TxIx 0)
                forM_
                    [ [rolledBack, created !! 3, created !! 1]
                    , [created !! 1, created !! 3, rolledBack]
                    ]
                    $ \checkpoints -> do
                        found <- walked checkpoints p
                        summary found
                            `shouldBe` ( CheckpointMet (created !! 3)
                                       , drop 4 ids
                                       )
        it "walks to the mint when no checkpoint is on the path" $
            recorded $ \p -> do
                oldest <- case created of
                    TxIn key _ : _ -> pure key
                    [] -> fail "the expected path is empty"
                let off =
                        [ TxIn (txIdHex (Text.replicate 64 "a")) (TxIx 0)
                        , TxIn (txIdHex (Text.replicate 64 "c")) (TxIx 2)
                        , TxIn oldest (TxIx 1)
                        ]
                found <- walked off p
                summary found `shouldBe` (MintReached, ids)

    describe "a walk that cannot be completed" $ do
        it "refuses a transaction an input names that is not supplied" $
            recorded $ \p -> do
                let creators =
                        nub
                            [ key
                            | m <- path
                            , let body =
                                    recordedTransaction
                                        recordings
                                        (movedTx m)
                                        ^. bodyTxL
                            , TxIn key _ <-
                                Set.toList (body ^. inputsTxBodyL)
                                    <> Set.toList
                                        (body ^. referenceInputsTxBodyL)
                            ]
                            \\ ids
                creators `shouldSatisfy` (not . null)
                answers <- forM creators $ \missing@(TxId _) -> do
                    result <-
                        walk
                            []
                            ( withoutTransaction
                                (lockId missing)
                                p
                            )
                    pure (missing, either Just (const Nothing) result)
                answers
                    `shouldBe` [ ( c
                                 , Just
                                    (HistoryTransactionUnavailable c)
                                 )
                               | c <- creators
                               ]
        it "spends the collateral when a transaction's scripts failed" $
            recorded $ \p -> do
                let spent =
                        head'
                            ( toList
                                ( recordedTransaction
                                    recordings
                                    (movedTx (head' path))
                                    ^. bodyTxL . outputsTxBodyL
                                )
                            )
                    (held, funding, minting, failing) =
                        failedScripts (spent ^. addrTxOutL)
                    token = out minting 0
                    returned = out failing 1
                    served =
                        supplying
                            [funding, minting, failing]
                            (returned, held)
                            p
                whole <- walked [] served
                summary whole
                    `shouldBe` ( MintReached
                               , [txIdTx minting, txIdTx failing]
                               )
                met <- walked [token] served
                summary met
                    `shouldBe` (CheckpointMet token, [txIdTx failing])
                map
                    ( \step ->
                        ( spentOutputs step
                        , createdOutputs step
                        , scriptValid step
                        )
                    )
                    (pathSteps met)
                    `shouldBe` [
                                   ( [(token, held)]
                                   , [(returned, held)]
                                   , False
                                   )
                               ]
        it "refuses when no live output holds the token" $
            recorded $ \p -> do
                let none =
                        p
                            { providerOutputs =
                                fmap (fmap (\a -> a{O.answerValue = []}))
                                    . providerOutputs p
                            }
                walk [] none >>= \case
                    Left (HistoryWalkRefused _) -> pure ()
                    other -> fail (show (void other))
        it "keeps a provider's refusal and another network's" $
            recorded $ \p -> do
                let unavailable =
                        refusing
                            ( O.RefuseUnavailable
                                (O.UnavailableRefusal "rebuilding")
                            )
                            p
                walk [] unavailable >>= \case
                    Left (HistoryReadFailure (BackendReadFailure why)) ->
                        why
                            `shouldSatisfy` Text.isInfixOf "rebuilding"
                    other -> fail (show (void other))
                Adapter.tokenPath p otherNetwork registryToken [] >>= \case
                    Left (HistoryReadFailure _) -> pure ()
                    other -> fail (show (void other))
  where
    lockId key =
        case lockInput (TxIn key (TxIx 0)) of
            O.TxInput identity _ -> identity

{- | Three transactions no recording holds: the first pays two outputs, the
second mints the token, and the third fails its scripts, so the chain takes
its collateral, which holds the token, and pays the collateral return, while
the input it names is not spent. Also the output that holds the token.
-}
failedScripts
    :: Addr
    -> (TxOut ConwayEra, ConwayTx, ConwayTx, ConwayTx)
failedScripts address = (tokenOutput, funding, minting, failing)
  where
    plain = mkBasicTxOut address (MaryValue (Coin 2000000) mempty)
    tokenOutput = mkBasicTxOut address (MaryValue (Coin 2000000) one)
    (policy, name) = registryToken
    one = MultiAsset (Map.singleton policy (Map.singleton name 1))
    spending inputs outputs =
        mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList inputs
            & outputsTxBodyL .~ Exts.fromList outputs
    origin =
        txIn
            "0000000000000000000000000000000000000000000000000000000000000000#0"
    funding = mkBasicTx (spending [origin] [plain, plain])
    minting =
        mkBasicTx
            (spending [out funding 0] [tokenOutput] & mintTxBodyL .~ one)
    failing =
        mkBasicTx
            ( spending [out funding 1] [plain]
                & collateralInputsTxBodyL
                    .~ Set.singleton (out minting 0)
                & collateralReturnTxBodyL .~ SJust tokenOutput
            )
            & isValidTxL .~ IsValid False

out :: ConwayTx -> Int -> TxIn
out tx index = TxIn (txIdTx tx) (TxIx (fromIntegral index))

{- | The provider, tokenOutput these transactions and this one live output of the
token.
-}
supplying
    :: [ConwayTx] -> (TxIn, TxOut ConwayEra) -> Provider -> Provider
supplying transactions (live, held) p =
    p
        { providerOutputs = \(O.OutputsRequest n at _) ->
            answer
                n
                at
                [O.OutputEntry (lockInput live) (O.Output (bytes held))]
                Nothing
        , providerTransactions = \(O.TransactionsRequest n ids) ->
            answer n O.AtTip (NE.map supplied ids) ()
        }
  where
    answer served at value witness =
        pure . Right $
            O.OperationAnswer
                { O.answerNetwork = served
                , O.answerAt = at
                , O.answerValue = value
                , O.answerWitness = witness
                }
    bytes :: (EncCBOR a) => a -> ByteString
    bytes = serialize' (eraProtVerHigh @ConwayEra)
    supplied key =
        maybe
            O.TransactionNotFound
            O.TransactionFound
            (lookup key [(identity tx, material tx) | tx <- transactions])
    identity tx = case lockInput (out tx 0) of
        O.TxInput key _ -> key
    material tx =
        O.TxMaterial
            (O.TransactionBody (bytes (tx ^. bodyTxL)))
            (O.WitnessSet (bytes (tx ^. witsTxL)))
            Nothing
            (tx ^. isValidTxL == IsValid True)

head' :: [a] -> a
head' = \case
    first : _ -> first
    [] -> error "nothing recorded"
