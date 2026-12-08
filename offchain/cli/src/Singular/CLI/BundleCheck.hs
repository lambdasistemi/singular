{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TypeApplications #-}

{- |
Module      : Singular.CLI.BundleCheck
Description : @bundle-check@: read an unsigned bundle against the chain before it is signed
License     : Apache-2.0

The command the holder of an external wallet runs on the bundle a Singular
command staged, before signing it. It reads the bundle, reads the chain once
through the ledger provider's session ('readChainView'), checks every
transaction of the bundle in its order
("Singular.Registry.BundleInspection") and prints one JSON report.

It opens no key and sends nothing. Its status is 0 when every check of every
transaction passes and 1 when one fails; 2 when no report can be made, because
the bundle cannot be read or the chain cannot be.
-}
module Singular.CLI.BundleCheck
    ( bundleCheck
    , readChainView
    ) where

import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( collateralInputsTxBodyL
    , inputsTxBodyL
    , referenceInputsTxBodyL
    )
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Exception
    ( IOException
    , SomeAsyncException
    , SomeException
    , fromException
    , throwIO
    , try
    )
import Control.Monad (forM, unless)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.ByteString.Lazy qualified as LBS
import Data.Containers.ListUtils (nubOrd)
import Data.Either (rights)
import Data.Foldable (toList)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text qualified as T
import Lens.Micro ((^.))
import System.Exit (ExitCode (..))
import System.IO (hPutStrLn, stderr)

import Singular.CLI.FlagGroup (signerAddress)
import Singular.CLI.Session (Env (..))
import Singular.Registry.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , decodeBundle
    , decodeTransactionEnvelope
    , renderBundleRefusal
    )
import Singular.Registry.BundleInspection
    ( ChainView (..)
    , inspectBundle
    , reportPasses
    , reportValue
    )
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Evidence (Evidenced (..), NoWitness)
import Singular.Registry.LedgerProvider
    ( InclusionStatus (..)
    , OutputQuery (..)
    , ReadFailure (..)
    , Session (..)
    , TipObservation (..)
    )
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.SessionIO qualified as SessionIO

{- | @singular bundle-check@: read the bundle, read the chain, print the
report (also to the report file when one is named) and end with the report's
status. A bundle or a chain that cannot be read prints no report: the reason
goes to standard error and the status is 2.
-}
bundleCheck
    :: Env
    -> ProviderSettings
    -> FilePath
    -- ^ the bundle file
    -> Maybe FilePath
    -- ^ where the report is also written
    -> IO ExitCode
bundleCheck env settings bundlePath reportPath =
    try @IOException (BS.readFile bundlePath) >>= \case
        Left _ -> refused ("cannot read the bundle file: " <> bundlePath)
        Right bytes -> case decodeBundle bytes of
            Left refusal ->
                refused
                    ( "the file "
                        <> bundlePath
                        <> " is not a bundle: "
                        <> renderBundleRefusal refusal
                    )
            Right bundle -> case traverse signerAddress (toList (bundleSigners bundle)) of
                Left why -> refused ("the bundle's signers cannot be read: " <> why)
                Right payers ->
                    try
                        ( envReaderReads env settings $ \caps ->
                            SessionIO.withLatest (capReads caps) $ \session ->
                                readChainView session payers bundle
                        )
                        >>= \case
                            Left (failure :: SomeException)
                                | Just (_ :: SomeAsyncException) <- fromException failure ->
                                    throwIO failure
                                | otherwise ->
                                    refused
                                        ( "the provider at "
                                            <> providerUrl settings
                                            <> " could not be read: "
                                            <> show failure
                                        )
                            Right view -> do
                                let report = inspectBundle view bundle
                                    document = LBS.toStrict (Aeson.encode (reportValue report)) <> "\n"
                                BS.putStr document
                                case reportPath of
                                    Nothing -> pure ()
                                    Just path ->
                                        try @IOException (BS.writeFile path document) >>= \case
                                            Left _ ->
                                                hPutStrLn stderr ("cannot write the report file: " <> path)
                                            Right () -> pure ()
                                pure (if reportPasses report then ExitSuccess else ExitFailure 1)
  where
    refused why = hPutStrLn stderr why >> pure (ExitFailure 2)

{- | What the chain tells about a bundle, read once through one session: the
tip, the live parameters, each named output the chain holds as live, and, for
those it does not, whether it holds the transaction that would have produced
them. What the bundle's own transactions create is not read from the chain: it
is not there yet. A failed read stops the reading.
-}
readChainView
    :: Session NoWitness IO -> [Addr] -> Bundle -> IO ChainView
readChainView session payers bundle = do
    let bodies = decodedBodies bundle
        bundleIds = Set.fromList (map txIdTx bodies)
        named = foldMap namedBy bodies
        onChain =
            [ i
            | i@(TxIn producer _) <- Set.toList named
            , producer `Set.notMember` bundleIds
            ]
    observed <- fact (tipObservation session)
    params <- fact (protocolParameters session)
    answered <- forM onChain $ \reference ->
        outputs session (AtTxIn reference) >>= \case
            Right found -> pure (reference, Just (value found))
            Left (MissingOutput _) -> pure (reference, Nothing)
            Left failure -> throwIO failure
    let live = Map.fromList (concat (mapMaybe snd answered))
        notLive = [reference | (reference, Nothing) <- answered]
        producers = nubOrd [producer | TxIn producer _ <- notLive]
    statuses <-
        if null producers
            then pure []
            else fact (inclusion session producers)
    unless (length statuses == length producers) $
        throwIO
            ( BackendReadFailure
                "the provider answered for a different number of transactions than asked"
            )
    let held =
            Set.fromList
                [producer | (producer, IncludedAt _ _) <- zip producers statuses]
        gone =
            Set.fromList
                [i | i@(TxIn producer _) <- notLive, producer `Set.member` held]
    pure
        ChainView
            { viewParams = params
            , viewTipSlot = observedSlot observed
            , viewOutputs = live
            , viewGone = gone
            , viewPayers = payers
            , viewReads =
                [ "tip: slot " <> T.pack (show (observedSlot observed))
                , "protocol parameters: the live parameters"
                , count (length onChain) "output reference"
                    <> " named by the bodies' inputs, reference inputs and collateral, read one by one"
                ]
                    <> [ count (length producers) "producing transaction"
                            <> " of outputs that are not live, asked where they sit"
                       | not (null producers)
                       ]
            }
  where
    fact action = action >>= either throwIO (pure . value)
    count n what = T.pack (show n) <> " " <> what <> (if n == 1 then "" else "s")

-- | The bodies of the bundle that decode, in order.
decodedBodies :: Bundle -> [ConwayTx]
decodedBodies bundle =
    rights
        [ decodeTransactionEnvelope (bundleTxEnvelope entry)
        | entry <- toList (bundleTransactions bundle)
        ]

-- | Every output the body names: its inputs, its reference inputs and its collateral.
namedBy :: ConwayTx -> Set TxIn
namedBy tx =
    Set.unions
        [ body inputsTxBodyL
        , body referenceInputsTxBodyL
        , body collateralInputsTxBodyL
        ]
  where
    body l = tx ^. bodyTxL . l
