{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}
{-# LANGUAGE TupleSections #-}

{- |
Module      : Singular.CLI.Reconcile
Description : The next command reconciles the journal with the chain
License     : Apache-2.0

The next command reconciles saved signed bodies and journal phases with
an acquired session's chain reads, submitting nothing. Each identity is
judged by its 'standingOf': included with successful scripts is confirmed,
with failed scripts rejected; not on the chain with an unspent input shows a
rollback, and with its window shut as well permits exclusion. These
decisions append journal lines and preserve earlier observations.

Key after-states are proved by fresh public-history replay at the live
state output. An included transaction is observed once when its prepared
after-state reads back. No mirror, saved root or journal edge supplies the
trie. Unresolved cases retain their public refusal class and transaction id.
-}
module Singular.CLI.Reconcile
    ( -- * Reconciling
      Reconciliation (..)
    , Recovery (..)
    , reconcile
    , reconcileIncomplete
    , reconcileBundles
    , refuseUnreconciled
    , refusePendingBundle
    , observe
    , observeVerdicts
    , Sighting
    , sighted
    , rollBack
    , recoverInclusion
    , KeyRead

      -- * Receipts
    , reconciledJson
    , recoveryJson
    , renderPoint
    , chainPointText
    , recoveryLine
    ) where

import Control.Exception (IOException, try)
import Control.Monad (forM, forM_, unless, when)
import Data.Aeson (Value, object, toJSON, (.=))
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.Either (isRight, rights)
import Data.Foldable (toList)
import Data.Functor ((<&>))
import Data.List (intercalate, nub)
import Data.Maybe (catMaybes, listToMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time.Clock.POSIX (getPOSIXTime)
import Lens.Micro ((^.))
import System.Directory (doesFileExist, removeFile)
import System.FilePath ((</>))

import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( ValidityInterval (..)
    , outputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( TxOut
    , addrTxOutL
    , datumTxOutL
    , referenceScriptTxOutL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..))
import Cardano.Ledger.Core (hashScript)
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , bundleBytesHash
    , decodeBundle
    )

import Cardano.Slotting.Slot qualified as Cage
import Singular.CLI.Failure (failWith, failWithFields)
import Singular.CLI.Live
    ( Saved (..)
    , attachLive
    , liveOutputFor
    , liveOutputs
    , observedRoot
    , requireTrieSelection
    , trieLeaf
    , txInText
    )
import Singular.CLI.Promise
    ( Promise (..)
    , parsePromise
    , promiseKept
    )
import Singular.CLI.Proof (AuthError, Leaf (..))
import Singular.CLI.Receipt
    ( BundleState (..)
    , FoldTransition (..)
    , JournalEntry (..)
    , OutcomeClass (..)
    , SubmissionCase (..)
    , appendJournal
    , bodiesDir
    , bundleStates
    , caseName
    , foldScalarsAgree
    , foldTransitions
    , nonMemberLines
    , pendingBundles
    , readJournal
    , submissionCase
    , unjudgedMembers
    , unresolved
    )
import Singular.CLI.ReceiptBody (boundBody, waitingBody)
import Singular.CLI.Recovery (excludedBy, rollbackEvidence)
import Singular.CLI.Registry
    ( hexT
    , pendingPath
    )
import Singular.Registry.Application
    ( Application (..)
    , DecodedHolding (..)
    )
import Singular.Registry.Deployment (parseOutRef)
import Singular.Registry.Evidence qualified as Cage
import Singular.Registry.Ledger (ConwayEra, SlotNo (..))
import Singular.Registry.LedgerProvider qualified as Cage
import Singular.Registry.LedgerProvider qualified as Provider
import Singular.Registry.SessionIO qualified as Cage
import Singular.Registry.Standing
    ( Place
    , Standing (..)
    , placesOf
    , standingOf
    , windowShut
    )
import Singular.Registry.TxBuilder.Internal
    ( extractCageDatum
    , mkInlineDatum
    , scriptHashBytes
    , toPlcData
    , txInToRef
    )
import Singular.Registry.TxBuilder.Publication (adaOnlyOut)
import Singular.Registry.Types
    ( CageDatum (..)
    , OnChainRoot (..)
    , OnChainTokenState (..)
    )
import Singular.Registry.Wallet (bech32Address)

-- | What one reconciliation found and did.
data Reconciliation = Reconciliation
    { rcRolledBack :: [Text]
    -- ^ The transactions it journalled @rolled-back@
    , rcRecovered :: [Recovery]
    -- ^ Every transaction that was unresolved once rollbacks were journalled
    , rcExcluded :: [Text]
    -- ^ The transactions it journalled @excluded@
    , rcObserved :: [Text]
    -- ^ The transactions it journalled @observed@
    , rcRemaining :: Maybe (JournalEntry, SubmissionCase)
    , rcBundles :: [(Text, BundleState)]
    -- ^ Every bundle in the journal with its state, judged by this reconciliation
    , rcPendingBundles :: [(Text, Value)]
    {- ^ For each bundle still pending, what a stop names: hash, saved path, members awaited
    ^ The first transaction still unresolved, with its case
    -}
    }

-- | What chain evidence showed for one unresolved transaction.
data Recovery = Recovery
    { recTx :: Text
    , recStep :: Text
    , recIncluded :: Bool
    -- ^ The chain has it and its scripts succeeded
    , recUnshown :: Bool
    -- ^ The chain has it and the provider shows no script result
    , recExcluded :: Bool
    -- ^ It can never be included: journalled @excluded@
    , recNote :: Text
    , recPrepared :: Maybe JournalEntry
    , recFirstOutput :: Maybe (TxOut ConwayEra)
    , recBody :: Maybe ConwayTx
    , recLast :: JournalEntry
    }

{- | Reconcile a saved registry's journal against one view of the chain,
on behalf of the named command, which the lines it appends carry.
-}
reconcile
    :: Application
    -> Text
    -> FilePath
    -> Saved
    -> Cage.Session Cage.NoWitness IO
    -> IO Reconciliation
reconcile app command dir saved view = do
    (bundles, pendingReports) <- reconcileBundles command dir view
    seen <- sighted dir view
    rolled <- rollBack command dir seen
    recovered <- recoverInclusion command dir view seen
    live <- attachLive view saved
    root <- either (failWith Partial) pure (observedRoot live)
    selected <- requireTrieSelection saved live
    outs <- liveOutputs app view saved
    let readKey key = do
            leaf <- trieLeaf selected key root
            pure (leaf, liveOutputFor app saved key outs)
    observedNow <- observe command dir (Just readKey) recovered
    remaining <- remainingOf <$> readJournal dir
    pure
        Reconciliation
            { rcRolledBack = rolled
            , rcRecovered = recovered
            , rcExcluded = excludedOf recovered
            , rcObserved = observedNow
            , rcRemaining = remaining
            , rcBundles = bundles
            , rcPendingBundles = pendingReports
            }

{- | Reconcile the journal of a create that stopped before saving its
registry: rollback, inclusion, exclusion and the after-states that need
no key; the registry identity has not been saved yet.
-}
reconcileIncomplete
    :: Text
    -> FilePath
    -> Cage.Session Cage.NoWitness IO
    -> IO Reconciliation
reconcileIncomplete command dir view = do
    (bundles, pendingReports) <- reconcileBundles command dir view
    seen <- sighted dir view
    rolled <- rollBack command dir seen
    recovered <- recoverInclusion command dir view seen
    observedNow <- observe command dir Nothing recovered
    remaining <- remainingOf <$> readJournal dir
    pure
        Reconciliation
            { rcRolledBack = rolled
            , rcRecovered = recovered
            , rcExcluded = excludedOf recovered
            , rcObserved = observedNow
            , rcRemaining = remaining
            , rcBundles = bundles
            , rcPendingBundles = pendingReports
            }

excludedOf :: [Recovery] -> [Text]
excludedOf recovered = [recTx r | r <- recovered, recExcluded r]

remainingOf :: [JournalEntry] -> Maybe (JournalEntry, SubmissionCase)
remainingOf entries = do
    e <- unresolved entries
    c <- submissionCase entries (journalTxId e)
    pure (e, c)

{- | A write stops before building anything on a bundle still pending,
with status 19, naming the bundle (its hash, saved path, the members
awaited and their deadlines); or on a transaction that reconciliation left
unresolved, naming its case and id: @partial@ while its outcome is unknown,
acknowledged, timed out or rolled back; @stale-state@ when it was included
but its journalled edge does not take the replay to the ledger's root.
Nothing is resubmitted.
-}
refuseUnreconciled :: Reconciliation -> IO ()
refuseUnreconciled r = case rcPendingBundles r of
    pending : _ -> refusePendingBundle pending [("reconciled", reconciledJson r)]
    [] -> refuseRemaining r

{- | Stop at status 19 on a pending bundle, naming it and what the receipt
adds. The one place a write is stopped by a pending bundle.
-}
refusePendingBundle :: (Text, Value) -> [(Text, Value)] -> IO a
refusePendingBundle (h, pending) fields =
    failWithFields
        WaitingForSignatures
        ( "the journal holds bundle "
            <> T.unpack h
            <> stagedFor
            <> ", waiting for signatures: sign it and send it with singular wallet submit,"
            <> " or let a member's deadline pass; nothing was built or submitted"
        )
        (("pendingBundle", pending) : fields)
  where
    -- whose bundle it is: an address of the same key but another stake
    -- part reaches the same journal
    stagedFor = case pending of
        Aeson.Object o
            | Just (Aeson.Array found) <- KeyMap.lookup "signers" o
            , addresses@(_ : _) <-
                [T.unpack a | Aeson.String a <- toList found] ->
                ", staged for " <> intercalate " and " addresses
        _ -> ""

-- | The stop on the first transaction reconciliation left unresolved.
refuseRemaining :: Reconciliation -> IO ()
refuseRemaining r = case rcRemaining r of
    Nothing -> pure ()
    Just (e, c) ->
        failWithFields
            (if c == CaseIncluded then StaleState else Partial)
            ( "the journal holds "
                <> T.unpack (journalStep e)
                <> " transaction "
                <> T.unpack (journalTxId e)
                <> ", case "
                <> T.unpack (caseName c)
                <> " (last phase "
                <> T.unpack (journalEvent e)
                <> "), "
                <> why e c
                <> "; nothing was built or submitted, and it is never resubmitted"
            )
            [
                ( "unresolved"
                , object
                    [ "tx" .= journalTxId e
                    , "step" .= journalStep e
                    , "lastPhase" .= journalEvent e
                    , "case" .= caseName c
                    ]
                )
            , ("reconciled", reconciledJson r)
            ]
  where
    why e c
        | any unshown (rcRecovered r) =
            "which is on the chain, but this provider cannot show whether its \
            \scripts succeeded: look for "
                <> T.unpack (journalTxId e)
        | otherwise =
            "which the chain does not let this command reconcile"
                <> ( if c == CaseIncluded
                        then
                            ": its prepared after-state is not observed at the ledger's root"
                        else ""
                   )
      where
        unshown found = recTx found == journalTxId e && recUnshown found

-- | What a reconciliation did, as a receipt names it.
reconciledJson :: Reconciliation -> Value
reconciledJson r =
    object
        [ "rolledBack" .= rcRolledBack r
        , "recovery" .= recoveryJson (rcRecovered r)
        , "excluded" .= rcExcluded r
        , "observed" .= rcObserved r
        , "bundles" .= map bundleJson (rcBundles r)
        ]

-- | Each unresolved transaction and what chain evidence showed.
recoveryJson :: [Recovery] -> Value
recoveryJson recovered =
    toJSON
        [ object
            [ "tx" .= recTx r
            , "step" .= recStep r
            , "included" .= recIncluded r
            , "excluded" .= recExcluded r
            , "note" .= recNote r
            ]
        | r <- recovered
        ]

-- | A chain point as the journal writes it: slot, a dot, the block hash.
renderPoint :: Cage.TipObservation -> Text
renderPoint p =
    T.pack (show (Cage.unSlotNo (Cage.observedSlot p)))
        <> "."
        <> hexT (Cage.observedHash p)

-- ---------------------------------------------------------
-- 1 and 2. Rollback, inclusion and exclusion
-- ---------------------------------------------------------

{- | A read of where journalled transactions stand. One that fails stops the
command: nothing is journalled from missing data.
-}
orStop :: IO (Either Cage.ReadFailure a) -> IO a
orStop reading =
    reading
        >>= either
            ( \failure ->
                failWith
                    NodeUnavailable
                    ( "the standing of journalled transactions could not be read: "
                        <> show failure
                    )
            )
            pure

{- | One look at the chain for the journalled transactions rollback and
recovery judge: the tip, and then where each of them sits, its identity asked
once.
-}
data Sighting = Sighting
    { sightTip :: Provider.TipObservation
    , sightPlaces :: [(Text, Place)]
    }

{- | Look at every transaction whose latest case is included or whose latest
line does not settle it, by the saved body its @prepared@ line names.
-}
sighted
    :: FilePath -> Cage.Session Cage.NoWitness IO -> IO Sighting
sighted dir view = do
    observed <- Cage.tip view
    entries <- nonMemberLines <$> readJournal dir
    let judged t =
            submissionCase entries t == Just CaseIncluded
                || journalEvent (lastOf entries t) `notElem` settledEvents
    bodies <-
        forM (filter judged (nub (map journalTxId entries))) $ \t ->
            (t,) . snd <$> boundBody entries t
    let saved = [(t, tx) | (t, Right tx) <- bodies]
    places <- orStop (placesOf view (map snd saved))
    pure (Sighting observed (zip (map fst saved) places))

-- | The journal events after which a transaction is not judged again.
settledEvents :: [Text]
settledEvents = ["observed", "rejected", "excluded"]

{- | Journal @rolled-back@ for every transaction whose latest case is
included but which the chain no longer has while an input it spends is
unspent. Returns them.
-}
rollBack :: Text -> FilePath -> Sighting -> IO [Text]
rollBack command dir seen = do
    entries <- nonMemberLines <$> readJournal dir
    let observed = sightTip seen
    let included =
            [ t
            | t <- nub (map journalTxId entries)
            , submissionCase entries t == Just CaseIncluded
            ]
    fmap catMaybes . forM included $ \t -> do
        (prepared, _) <- boundBody entries t
        let offChain = either (Just . OffChain) (const Nothing)
        case lookup t (sightPlaces seen)
            >>= offChain
            >>= rollbackEvidence (Just CaseIncluded) of
            Nothing -> pure Nothing
            Just found -> do
                let transitions = maybe [] foldTransitions prepared
                    isFold = not (null transitions)
                    returnsTo = transitionRootBefore <$> listToMaybe transitions
                appendJournal
                    dir
                    ( recoveryLine
                        command
                        (lastOf entries t)
                        "rolled-back"
                        ( "it is not on the chain and "
                            <> T.pack (show (length found))
                            <> " input(s) it spends are unspent: it is no longer on the chain"
                            <> ( if isFold
                                    then
                                        "; its "
                                            <> T.pack (show (length transitions))
                                            <> " request(s) are pending again and the public state returns to its root before"
                                    else ""
                               )
                        )
                    )
                        { journalChainPoint = Nothing
                        , journalObservedTip = Just (renderPoint observed)
                        , journalInputs = Just (map txInText found)
                        , journalRootBefore = if isFold then returnsTo else Nothing
                        }
                pure (Just t)

{- | The chain's evidence for each unresolved transaction, from its saved
body bound to its @prepared@ line: journals @confirmed@ for an included
one whose scripts succeeded and that lacked it, @rejected@ for one whose
scripts failed, and @excluded@ for one that can never be included. A line
already saying @confirmed@ records inclusion, so it needs the scripts'
result too and is not written twice.
-}
recoverInclusion
    :: Text
    -> FilePath
    -> Cage.Session Cage.NoWitness IO
    -> Sighting
    -> IO [Recovery]
recoverInclusion command dir view seen = do
    now <- round . (* 1000) <$> getPOSIXTime
    entries <- nonMemberLines <$> readJournal dir
    let observed = sightTip seen
        open =
            [ lastOf entries t
            | t <- nub (map journalTxId entries)
            , journalEvent (lastOf entries t) `notElem` settledEvents
            ]
        tip = Cage.observedSlot observed
    forM open $ \e -> do
        (prepared, body) <- boundBody entries (journalTxId e)
        let txid = journalTxId e
            base =
                Recovery
                    { recTx = txid
                    , recStep = journalStep e
                    , recIncluded = False
                    , recUnshown = False
                    , recExcluded = False
                    , recNote = ""
                    , recPrepared = prepared
                    , recFirstOutput = Nothing
                    , recBody = Nothing
                    , recLast = e
                    }
            succeeded tx = do
                unless (journalEvent e == "confirmed") $
                    appendJournal
                        dir
                        ( recoveryLine
                            command
                            e
                            "confirmed"
                            "the transaction is on the chain and its scripts succeeded"
                        )
                pure
                    base
                        { recIncluded = True
                        , recNote = "included: its scripts succeeded"
                        , recFirstOutput =
                            listToMaybe (toList (tx ^. bodyTxL . outputsTxBodyL))
                        , recBody = Just tx
                        }
        case (body, lookup txid (sightPlaces seen)) of
            (Left why, _) -> pure base{recNote = why}
            (Right _, Nothing) -> pure base
            (Right tx, Just place) ->
                standingOf view tx place >>= \case
                    Succeeded{} -> succeeded tx
                    -- a line saying it was confirmed records inclusion, not
                    -- its scripts' result
                    Unshown{} ->
                        pure
                            base
                                { recUnshown = True
                                , recNote =
                                    "on the chain; this provider cannot show whether \
                                    \its scripts succeeded"
                                }
                    Failed point _ -> do
                        let why =
                                "it is on the chain with failed scripts: collateral was \
                                \taken and the work was not done"
                        appendJournal
                            dir
                            (recoveryLine command e "rejected" why)
                                { journalChainPoint = Just (chainPointText point)
                                , journalObservedTip = Just (renderPoint observed)
                                }
                        pure base{recNote = why}
                    OffChain unspent -> do
                        shut <- windowShut view now observed tx
                        case ( excludedBy shut (submissionCase entries txid) (OffChain unspent)
                             , upperOf tx
                             ) of
                            (Just live, Just (SlotNo upper)) -> do
                                appendJournal
                                    dir
                                    ( recoveryLine
                                        command
                                        e
                                        "excluded"
                                        ( "it is not on the chain ("
                                            <> T.pack (show (length live))
                                            <> " input(s) it spends are live) and the tip's slot "
                                            <> T.pack (show (Cage.unSlotNo tip))
                                            <> " has reached its validity upper bound "
                                            <> T.pack (show upper)
                                            <> ": it can never be included"
                                        )
                                    )
                                        { journalChainPoint = Nothing
                                        , journalObservedTip = Just (renderPoint observed)
                                        , journalInputs = Just (map txInText live)
                                        }
                                pure
                                    base
                                        { recExcluded = True
                                        , recNote = "excluded: off the chain and past its upper bound"
                                        }
                            _ ->
                                pure
                                    base
                                        { recNote =
                                            if null unspent
                                                then
                                                    "not on the chain as far as this provider shows, and \
                                                    \nothing it spends is unspent"
                                                else
                                                    "not on the chain: an input it spends is live; \
                                                    \it may still be included"
                                        }

-- | A body's validity upper bound, when it has one.
upperOf :: ConwayTx -> Maybe SlotNo
upperOf tx = case tx ^. bodyTxL . vldtTxBodyL of
    ValidityInterval _ (SJust upper) -> Just upper
    ValidityInterval _ SNothing -> Nothing

lastOf :: [JournalEntry] -> Text -> JournalEntry
lastOf entries t = last [e | e <- entries, journalTxId e == t]

-- | A key's proven leaf and its holding at the application, read now.
type KeyRead =
    ByteString
    -> IO
        ( Either AuthError Leaf
        , Either String ((TxIn, TxOut ConwayEra), DecodedHolding)
        )

{- | The readback verdicts for one included transaction's prepared
after-state: for a fold (a @prepared@ line with a non-empty
'foldTransitions'), the scalar agreement with its list, the state output
carrying the last transition's root after, and each distinct key the list
touches read against the expectation of the last transition that moves
it; for any other step, the one verdict of its single after-state.
-}
observeVerdicts
    :: Text
    -> JournalEntry
    -> TxOut ConwayEra
    -> Maybe KeyRead
    -> IO [Either Text Text]
observeVerdicts command p out0 readKey = case foldTransitions p of
    [] ->
        maybe
            [Left (command <> ": its after-state is not read back")]
            (\d -> [Right d])
            <$> holds p out0
    ts
        | not (foldScalarsAgree p) ->
            pure
                [Left (command <> ": its scalars disagree with its transition list")]
        | otherwise -> do
            keys <-
                forM (lastPerKey ts) $ \t -> case decodeKey (transitionKey t) of
                    Nothing -> pure (Left ("the key " <> transitionKey t <> " is not hex"))
                    Just key -> keyVerdict key (transitionExpect t)
            pure (rootVerdict out0 (last ts) : keys)
  where
    -- Each key the fold touches, in the order it first touches it, with
    -- the transition that moves it last: only that after-state is read.
    lastPerKey moves =
        [ last [t | t <- moves, transitionKey t == k]
        | k <- nub (map transitionKey moves)
        ]
    -- The fold's first output is the registry's new state output.
    rootVerdict out t = case extractCageDatum out of
        Just (StateDatum st)
            | hexT (unOnChainRoot (stateRoot st)) == transitionRootAfter t ->
                Right
                    ( command
                        <> ": the state output carries the fold's root after 0x"
                        <> transitionRootAfter t
                    )
        _ ->
            Left
                ( command
                    <> ": the state output does not carry the fold's root after 0x"
                    <> transitionRootAfter t
                )
    decodeKey = either (const Nothing) Just . B16.decode . BC.pack . T.unpack
    keyVerdict key expect = case readKey of
        Nothing -> pure (Left (command <> ": no key reader for key 0x" <> hexT key))
        Just reader -> do
            got <- reader key
            pure
                ( maybe
                    ( Left
                        (command <> ": key 0x" <> hexT key <> " has not reached " <> expect)
                    )
                    Right
                    (keyHolds key expect got)
                )
    -- The one check of a key against the leaf it must read back, shared
    -- by the single-key path below and every transition of a fold.
    keyHolds key expect (leafE, holdE) = case T.breakOn ":" expect of
        ("active", h) -> case (leafE, holdE) of
            (Right Active, Right (_, dh))
                | ":" <> hexT (dhDatumHash dh) == h ->
                    Just
                        ( command
                            <> ": key 0x"
                            <> hexT key
                            <> " Active against the ledger's root and its one holding carries the envelope"
                        )
            _ -> Nothing
        ("payload", h) -> case (leafE, holdE) of
            (Right Active, Right (_, dh))
                | ":" <> hexT (dhDatumHash dh) == h ->
                    Just
                        ( command
                            <> ": key 0x"
                            <> hexT key
                            <> "'s one holding carries the updated envelope"
                        )
            _ -> Nothing
        ("terminal", _) -> case (leafE, holdE) of
            (Right Terminal, Left _) ->
                Just
                    ( command
                        <> ": key 0x"
                        <> hexT key
                        <> " Terminal against the ledger's root and no holding of it is live"
                    )
            _ -> Nothing
        _ -> Nothing
    keyOf entry =
        journalKey entry
            >>= either (const Nothing) Just . B16.decode . BC.pack . T.unpack
    withKey entry expect k = case (readKey, keyOf entry) of
        (Just reader, Just key) -> k key expect <$> reader key
        _ -> pure Nothing
    holds entry out = case T.breakOn ":" <$> journalExpect entry of
        Just ("reference", h)
            | SJust sc <- out ^. referenceScriptTxOutL
            , ":" <> hexT (scriptHashBytes (hashScript sc)) == h ->
                pure
                    ( Just
                        (command <> ": the reference output it created carries its script")
                    )
        Just ("state", _)
            | Just (StateDatum _) <- extractCageDatum out ->
                pure (Just (command <> ": it created the state output"))
        Just ("request", _)
            | Just (RequestDatum _) <- extractCageDatum out ->
                pure (Just (command <> ": it created the request output"))
        Just ("reclaim", h)
            | Right request <- parseOutRef (T.drop 1 h)
            , Just inputs <- journalInputs entry
            , txInText request `elem` inputs
            , out ^. datumTxOutL == mkInlineDatum (toPlcData (txInToRef request)) ->
                pure
                    (Just (command <> ": it created the request-bound return output"))
        Just ("funding", h)
            | T.pack (bech32Address (out ^. addrTxOutL)) == T.drop 1 h
            , adaOnlyOut out ->
                pure
                    ( Just
                        ( command
                            <> ": it created the funding output, ada only, at the payer's address"
                        )
                    )
        Just (tag, rest)
            | Just promise <- parsePromise tag rest
            , promiseKept promise out ->
                pure (Just (command <> ": " <> createdAs promise))
        Just _
            | Just expect <- journalExpect entry ->
                withKey entry expect keyHolds
        _ -> pure Nothing

{- | Journal @observed@ for each included transaction whose prepared
after-state is read back now. A key-bound after-state is read for the
key its own @prepared@ line names; without a key reader none is.
-}
observe
    :: Text -> FilePath -> Maybe KeyRead -> [Recovery] -> IO [Text]
observe command dir readKey recovered = do
    verdicts <-
        forM
            [ (r, p, out0)
            | r <- recovered
            , recIncluded r
            , Just p <- [recPrepared r]
            , Just out0 <- [recFirstOutput r]
            ]
            $ \(r, p, out0) -> (r,) <$> observeVerdicts command p out0 readKey
    forM_ verdicts $ \(r, vs) ->
        when (not (null vs) && all isRight vs) $
            appendJournal
                dir
                ( recoveryLine
                    command
                    (recLast r)
                    "observed"
                    (T.intercalate "; " (rights vs))
                )
    pure [recTx r | (r, vs) <- verdicts, not (null vs), all isRight vs]

{- | What a kept promise says once the transaction is read back: what its
first output was created with, not that the output is still there.
-}
createdAs :: Promise -> Text
createdAs = \case
    CarriesScript _ -> "the first output it created carries its reference script"
    HoldsToken{} -> "the first output it created holds the token alone"
    MatchesOutput _ ->
        "the first output it created matches the complete output prepared by \
        \the command"
    PaidTo _ ->
        "the first output it created is ada only, at the address it was paid to"

-- | A journal line reconciliation appends for a recovered transaction.
recoveryLine :: Text -> JournalEntry -> Text -> Text -> JournalEntry
recoveryLine command e event detail =
    e
        { journalCommand = command
        , journalEvent = event
        , journalDetail = Just detail
        , journalInputs = Nothing
        , journalNetwork = Nothing
        , journalEra = Nothing
        , journalBody = Nothing
        , journalBodyHash = Nothing
        , journalChainPoint = Nothing
        , journalSession = Nothing
        , journalObservedTip = Nothing
        , journalKey = Nothing
        , journalExpect = Nothing
        , journalEdge = Nothing
        , journalRootBefore = Nothing
        , journalRootAfter = Nothing
        , journalTransitions = Nothing
        }

{- | Judge the members of every pending bundle, and the members of a dead
bundle still without their line, by where the chain holds their identities
and by the tip, and nothing else: a landed line for each member found, with
its chain point and confirmations. Once a member not found has the tip at or
past its exclusive upper bound, or the bundle is already dead, every member
not landed gets a dead line ("expired, rebuild" for the expired, first, then
"its bundle died"). A run stopped between those appends is completed by the
next. A create bundle that lands settles the pending identity its create
recorded, as the key-file create does once its boot is confirmed. Returns
every bundle's state and, for each still pending, what a stop names. A
failed tip or inclusion read stops the command, the bundle left as it was.
-}
reconcileBundles
    :: Text
    -> FilePath
    -> Cage.Session Cage.NoWitness IO
    -> IO ([(Text, BundleState)], [(Text, Value)])
reconcileBundles command dir view = do
    entries <- readJournal dir
    let toJudge = unjudgedMembers entries
        alreadyDead h = case lookup h (bundleStates entries) of
            Just BundleDead{} -> True
            _ -> False
    unless (null toJudge) $ do
        observed <- Cage.tip view
        let tipSlot = Cage.observedSlot observed
            tipText = renderPoint observed
        forM_ toJudge $ \(h, awaited) -> do
            bodies <- mapM (memberBody entries) awaited
            answered <- Cage.inclusion view (map txIdTx bodies)
            statuses <-
                either
                    ( \failure ->
                        failWith
                            NodeUnavailable
                            ( "the inclusion of a pending bundle's members could not be read: "
                                <> show failure
                            )
                    )
                    (pure . Cage.value)
                    answered
            let judged = zip3 awaited bodies statuses
                line m event detail =
                    (recoveryLine command (waitingLine entries m) event detail)
                        { journalObservedTip = Just tipText
                        }
            forM_ judged $ \case
                (m, _, Cage.IncludedAt point confirmations) ->
                    appendJournal
                        dir
                        (line m "landed" (T.pack (show confirmations) <> " confirmations"))
                            { journalChainPoint = Just (chainPointText point)
                            }
                _ -> pure ()
            let unfound = [(m, body) | (m, body, Cage.NotOnChain) <- judged]
                expired =
                    [ m
                    | (m, body) <- unfound
                    , Just upper <- [upperOf body]
                    , tipSlot >= upper
                    ]
            -- The expired members' lines come first: a bundle's reason is
            -- its first dead line's, and that is why it died. A bundle
            -- already dead gets the lines a stopped run did not write.
            unless (null expired && not (alreadyDead h))
                $ forM_
                    ( [(m, "expired, rebuild") | (m, _) <- unfound, m `elem` expired]
                        <> [(m, "its bundle died") | (m, _) <- unfound, m `notElem` expired]
                    )
                $ \(m, reason) -> appendJournal dir (line m "dead" reason)
    after <- readJournal dir
    let states = bundleStates after
    forM_ states $ \(h, st) ->
        when (st == BundleLanded && createBundle after h) $ do
            recorded <- doesFileExist (pendingPath dir)
            when recorded $ removeFile (pendingPath dir)
    reports <- forM (pendingBundles states) $ \(h, awaited) -> do
        members <- forM awaited $ \m -> do
            body <- memberBody after m
            pure $
                object
                    ( [ "identity" .= m
                      , "step" .= journalStep (waitingLine after m)
                      ]
                        <> [ "deadline" .= Cage.unSlotNo upper
                           | Just upper <- [upperOf body]
                           ]
                    )
        let saved = bodiesDir dir </> ("bundle-" <> T.unpack h <> ".bundle")
        signers <- savedSigners h saved
        pure
            ( h
            , object
                ( [ "hash" .= h
                  , "saved" .= saved
                  , "awaited" .= members
                  ]
                    <> ["signers" .= found | Just found <- [signers]]
                )
            )
    pure (states, reports)
  where
    -- the addresses the saved bundle names, and only if its bytes are the
    -- journalled bundle: a file that cannot be read or is another one
    -- leaves the stop naming the path alone
    savedSigners h path =
        try @IOException (BS.readFile path) <&> \case
            Right bytes
                | hexT (bundleBytesHash bytes) == h
                , Right bundle <- decodeBundle bytes ->
                    Just (toList (bundleSigners bundle))
            _ -> Nothing
    memberBody entries m =
        waitingBody entries m
            >>= either
                ( \why ->
                    failWith
                        ClientRefusal
                        ( "the saved body of bundle member "
                            <> T.unpack m
                            <> " cannot be read: "
                            <> T.unpack why
                        )
                )
                pure
    waitingLine entries m =
        case [ e
             | e <- entries
             , journalTxId e == m
             , journalEvent e == "waiting-for-signatures"
             ] of
            e : _ -> e
            [] ->
                error
                    ("reconcileBundles: a member without its waiting line: " <> T.unpack m)
    createBundle entries h =
        or
            [ journalCommand e == "create"
            | e <- entries
            , journalEvent e == "waiting-for-signatures"
            , journalDetail e == Just h
            ]

-- | A bundle's state as a receipt reports it.
bundleJson :: (Text, BundleState) -> Value
bundleJson (h, st) = object (("hash" .= h) : fields)
  where
    fields = case st of
        BundlePending awaited -> ["state" .= ("pending" :: Text), "awaited" .= awaited]
        BundleLanded -> ["state" .= ("landed" :: Text)]
        BundleDead reason died went ->
            [ "state" .= ("dead" :: Text)
            , "reason" .= reason
            , "died" .= died
            , "wentThrough" .= went
            ]

-- | A chain point as the journal writes it: slot, a dot, the block hash.
chainPointText :: Provider.ChainPoint -> Text
chainPointText = \case
    Provider.Genesis -> "genesis"
    Provider.At slot header ->
        T.pack (show (Cage.unSlotNo slot)) <> "." <> hexT header
