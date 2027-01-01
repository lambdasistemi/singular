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
    , neededOutputs
    , outputRefs
    , outputUnspent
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

import Control.Exception
    ( IOException
    , SomeAsyncException
    , SomeException
    , fromException
    , throwIO
    , try
    )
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
import Data.List (intercalate, nub, partition)
import Data.Maybe (catMaybes, fromMaybe, listToMaybe, mapMaybe)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Time.Clock.POSIX (getPOSIXTime)
import Lens.Micro ((^.))
import System.Directory (doesFileExist, removeFile)
import System.FilePath ((</>))

import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( ValidityInterval (..)
    , collateralInputsTxBodyL
    , inputsTxBodyL
    , outputsTxBodyL
    , referenceInputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( TxOut
    , addrTxOutL
    , datumTxOutL
    , referenceScriptTxOutL
    )
import Cardano.Ledger.BaseTypes (StrictMaybe (..), TxIx (TxIx))
import Cardano.Ledger.Core (hashScript)
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , bodyIdentity
    , bundleBytesHash
    , decodeBundle
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( decodeTransactionEnvelope
    )

import Cardano.Slotting.Slot qualified as Cage
import Singular.CLI.Budget (wholeEnd)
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
    , bundleDiedReason
    , bundleMembers
    , bundleStates
    , caseName
    , expiredReason
    , foldScalarsAgree
    , foldTransitions
    , nonMemberLines
    , pendingBundles
    , readJournal
    , refusedMembers
    , submissionCase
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
import Singular.Registry.SessionServices qualified as Services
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
    , rcWarnings :: [Text]
    {- ^ What a write says before it builds anything of an earlier refused
    run whose transaction can still be accepted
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
            , rcWarnings = []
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
    warnings <- refusedRunWarnings dir view
    pure
        Reconciliation
            { rcRolledBack = rolled
            , rcRecovered = recovered
            , rcExcluded = excludedOf recovered
            , rcObserved = observedNow
            , rcRemaining = remaining
            , rcBundles = bundles
            , rcPendingBundles = pendingReports
            , rcWarnings = warnings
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
            <> ", waiting for signatures: "
            <> wayOn
            <> "; nothing was built or submitted"
        )
        (("pendingBundle", pending) : fields)
  where
    -- a run with a transaction that can no longer land cannot be sent whole
    wayOn
        | partly =
            "part of it can no longer be sent, and a transaction of it can \
            \still be accepted until "
                <> until'
                <> ", its deadline"
        | otherwise =
            "sign it and send it with singular wallet submit, or wait until \
            \every deadline has passed, at "
                <> until'
    partly = case pending of
        Aeson.Object o -> KeyMap.member "cannotLand" o
        _ -> False
    until' = case pending of
        Aeson.Object o
            | Just (Aeson.String at) <- KeyMap.lookup "until" o -> T.unpack at
        _ -> "a time that cannot be read"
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

{- | Settle what the journal knows of each bundle not yet landed, against one
view of the chain, and nothing else: a landed line for each member found,
with its chain point and confirmations, and dead lines once the run is over.

A run a node refused is over: every other member not landed gets a dead line.
Otherwise a run is over by time only when every member not on the chain is
past its exclusive upper bound, or can no longer land because it needs an
output of one that cannot, or one the chain shows as spent or never made.
While one can still be accepted the run stays open and no dead line is
written, also where an earlier release wrote them. Nothing is judged gone
before some member of the run has expired, and a read with no answer never
says gone.

A create bundle that lands settles the pending identity its create recorded,
as the key-file create does once its boot is confirmed. Returns every
bundle's state and, for each still pending, what a stop names. A failed tip
or inclusion read stops the command, the bundle left as it was.
-}
reconcileBundles
    :: Text
    -> FilePath
    -> Cage.Session Cage.NoWitness IO
    -> IO ([(Text, BundleState)], [(Text, Value)])
reconcileBundles command dir view = do
    entries <- readJournal dir
    let unsettled =
            [ (h, notLanded entries h)
            | (h, st) <- bundleStates entries
            , st /= BundleLanded
            ]
    open <-
        if null unsettled
            then pure []
            else do
                observed <- Cage.tip view
                fmap catMaybes . forM unsettled $ \(h, ms) ->
                    fmap (h,) <$> judge entries observed h ms
    after <- readJournal dir
    let states =
            [ (h, maybe st (BundlePending . map fst . fst) (lookup h open))
            | (h, st) <- bundleStates after
            ]
    forM_ states $ \(h, st) ->
        when (st == BundleLanded && createBundle after h) $ do
            recorded <- doesFileExist (pendingPath dir)
            when recorded $ removeFile (pendingPath dir)
    reports <- forM (pendingBundles states) $ \(h, awaited) -> do
        -- a member of a run 4.0.0 gave up may have no single copy left
        let read' = maybe [] fst (lookup h open)
        bodies <-
            forM awaited $ \m -> maybe (memberBody after m) pure (lookup m read')
        let members =
                [ object
                    ( [ "identity" .= m
                      , "step" .= journalStep (waitingLine after m)
                      ]
                        <> [ "deadline" .= Cage.unSlotNo upper
                           | Just upper <- [upperOf body]
                           ]
                    )
                | (m, body) <- zip awaited bodies
                ]
            cannot = maybe [] snd (lookup h open)
        until' <- latestEnd view bodies
        let saved = savedBundlePath dir h
        signers <- fmap (toList . bundleSigners) <$> savedBundle dir h
        pure
            ( h
            , object
                ( [ "hash" .= h
                  , "saved" .= saved
                  , "awaited" .= members
                  ]
                    <> ["until" .= at | Just at <- [until']]
                    <> ["cannotLand" .= cannot | not (null cannot)]
                    <> ["signers" .= found | Just found <- [signers]]
                )
            )
    pure (states, reports)
  where
    -- One run: the members still able to land and those that no longer can
    -- when it stays open against its dead lines or expiry, nothing when the
    -- journal alone states it.
    judge entries observed h ms = do
        let tipSlot = Cage.observedSlot observed
            dead m =
                any
                    (\e -> journalTxId e == m && journalEvent e == "dead")
                    entries
            unwritten = filter (not . dead) ms
            ended = refusedMembers entries (membersOf entries h)
        if not (null ended)
            then do
                unless (null unwritten) $ do
                    bodies <- mapM (memberBody entries) unwritten
                    unfound <-
                        journalLanded entries observed (zip unwritten bodies)
                    giveUp entries observed tipSlot unfound
                pure Nothing
            else do
                -- a member of a run already given up whose body cannot be
                -- read stays given up
                bodies <-
                    forM ms $ \m ->
                        if dead m
                            then fmap (m,) <$> savedTx dir entries h m
                            else Just . (m,) <$> memberBody entries m
                let known = catMaybes bodies
                if null unwritten && not (any (openAt tipSlot . snd) known)
                    then pure Nothing
                    else do
                        unfound <- journalLanded entries observed known
                        let held =
                                all (openAt tipSlot . snd) unfound
                                    && not (any dead ms)
                        if held
                            then pure Nothing
                            else do
                                can <- stillLandable view tipSlot unfound
                                if null can
                                    then do
                                        giveUp
                                            entries
                                            observed
                                            tipSlot
                                            (filter (not . dead . fst) unfound)
                                        pure Nothing
                                    else
                                        pure $
                                            Just
                                                ( can
                                                , [ m
                                                  | (m, _) <- unfound
                                                  , m `notElem` map fst can
                                                  ]
                                                )
    -- journal a landed line for each member the chain has, and return the rest
    journalLanded entries observed members = do
        answered <- Cage.inclusion view (map (txIdTx . snd) members)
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
        forM_ (zip members statuses) $ \case
            ((m, _), Cage.IncludedAt point confirmations) ->
                appendJournal
                    dir
                    ( line
                        entries
                        observed
                        m
                        "landed"
                        (T.pack (show confirmations) <> " confirmations")
                    )
                        { journalChainPoint = Just (chainPointText point)
                        }
            _ -> pure ()
        pure [member | (member, Cage.NotOnChain) <- zip members statuses]
    -- The expired members' lines come first: a bundle's reason is its first
    -- dead line's, and that is why it died. A run stopped between these
    -- appends is completed by the next.
    giveUp entries observed tipSlot unfound = do
        let (alive, expired) =
                partition (openAt tipSlot . snd) unfound
        forM_
            ( [(m, expiredReason) | (m, _) <- expired]
                <> [(m, bundleDiedReason) | (m, _) <- alive]
            )
            $ \(m, reason) ->
                appendJournal dir (line entries observed m "dead" reason)
    line entries observed m event detail =
        (recoveryLine command (waitingLine entries m) event detail)
            { journalObservedTip = Just (renderPoint observed)
            }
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
    createBundle entries h =
        or
            [ journalCommand e == "create"
            | e <- entries
            , journalEvent e == "waiting-for-signatures"
            , journalDetail e == Just h
            ]

-- | The identities a bundle's waiting lines name, in build order.
membersOf :: [JournalEntry] -> Text -> [Text]
membersOf entries h = [m | (m, h') <- bundleMembers entries, h' == h]

-- | The members of a bundle with no landed line.
notLanded :: [JournalEntry] -> Text -> [Text]
notLanded entries h =
    [ m
    | m <- membersOf entries h
    , not
        (any (\e -> journalTxId e == m && journalEvent e == "landed") entries)
    ]

waitingLine :: [JournalEntry] -> Text -> JournalEntry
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

savedBundlePath :: FilePath -> Text -> FilePath
savedBundlePath dir h = bodiesDir dir </> ("bundle-" <> T.unpack h <> ".bundle")

{- | The bundle a run saved in this directory, only if its bytes are the
journalled bundle: a file that cannot be read or is another one is none.
-}
savedBundle :: FilePath -> Text -> IO (Maybe Bundle)
savedBundle dir h =
    try @IOException (BS.readFile (savedBundlePath dir h)) <&> \case
        Right bytes
            | hexT (bundleBytesHash bytes) == h
            , Right bundle <- decodeBundle bytes ->
                Just bundle
        _ -> Nothing

{- | A transaction of a saved run, when it can be read: from the single saved
copy the journal names, from that copy's own name in the folder beside the
journal, or else from the run's bundle there. The journal holds the copy's
path as the run was given its state directory, so a relative one is not found
from another folder.
-}
savedTx
    :: FilePath -> [JournalEntry] -> Text -> Text -> IO (Maybe ConwayTx)
savedTx dir entries h m =
    readAt entries >>= \case
        Just tx -> pure (Just tx)
        Nothing ->
            readAt (map beside entries) >>= \case
                Just tx -> pure (Just tx)
                Nothing -> (>>= fromBundle) <$> savedBundle dir h
  where
    readAt lines' =
        either (const Nothing) Just <$> waitingBody lines' m
    beside line =
        line{journalBody = Just (bodiesDir dir </> T.unpack m <> ".cbor.hex")}
    fromBundle bundle =
        listToMaybe
            [ tx
            | entry <- toList (bundleTransactions bundle)
            , Right tx <-
                [decodeTransactionEnvelope (bundleTxEnvelope entry)]
            , hexT (bodyIdentity tx) == m
            ]

-- | Whether the tip is still under a body's upper bound.
openAt :: SlotNo -> ConwayTx -> Bool
openAt tipSlot = maybe True (tipSlot <) . upperOf

-- | The outputs a transaction needs unspent: what it spends, pledges and reads.
neededOutputs :: ConwayTx -> [TxIn]
neededOutputs tx =
    Set.toList $
        (body ^. inputsTxBodyL)
            <> (body ^. collateralInputsTxBodyL)
            <> (body ^. referenceInputsTxBodyL)
  where
    body = tx ^. bodyTxL

-- | The outputs a transaction would make.
outputRefs :: ConwayTx -> Set TxIn
outputRefs tx =
    Set.fromList
        [ TxIn (txIdTx tx) (TxIx ix)
        | (ix, _) <- zip [0 ..] (toList (tx ^. bodyTxL . outputsTxBodyL))
        ]

-- | Whether an output is unspent now; nothing when the read has no answer.
outputUnspent
    :: Cage.Session Cage.NoWitness IO -> TxIn -> IO (Maybe Bool)
outputUnspent view ref =
    Cage.outputs view (Cage.AtTxIn ref) >>= \case
        Right fact -> pure (Just (any ((== ref) . fst) (Cage.value fact)))
        Left (Cage.MissingOutput _) -> pure (Just False)
        Left _ -> pure Nothing

{- | Of these members not on the chain, in build order, those that can still
be accepted: not past their own upper bound, needing no output of one that
cannot, and needing none the chain shows as gone. An output an earlier
member still able to land would make is not looked for.
-}
stillLandable
    :: Cage.Session Cage.NoWitness IO
    -> SlotNo
    -> [(Text, ConwayTx)]
    -> IO [(Text, ConwayTx)]
stillLandable view tipSlot = go Set.empty Set.empty
  where
    go _ _ [] = pure []
    go lost coming ((m, tx) : rest) = do
        let needed = neededOutputs tx
            stranded =
                not (openAt tipSlot tx) || any (`Set.member` lost) needed
        gone <-
            if stranded
                then pure True
                else anyGone (filter (`Set.notMember` coming) needed)
        if gone
            then go (lost <> outputRefs tx) coming rest
            else ((m, tx) :) <$> go lost (coming <> outputRefs tx) rest
    anyGone [] = pure False
    anyGone (ref : refs) =
        outputUnspent view ref >>= \case
            Just False -> pure True
            _ -> anyGone refs

-- | The end of the latest upper bound among these bodies, as it is said.
latestEnd
    :: Cage.Session Cage.NoWitness IO -> [ConwayTx] -> IO (Maybe Text)
latestEnd view bodies = case mapMaybe upperOf bodies of
    [] -> pure Nothing
    uppers -> Just <$> endOf view (maximum uppers)

-- | A window's end as a person is told it: its slot, day and time.
endOf :: Cage.Session Cage.NoWitness IO -> SlotNo -> IO Text
endOf view slot =
    trySynchronous (Services.slotStart view slot) <&> \started ->
        wholeEnd (toInteger (Cage.unSlotNo slot)) $ case started of
            Right (Right ms) -> Just ms
            _ -> Nothing
  where
    trySynchronous act =
        try @SomeException act >>= \case
            Left failure
                | Just (_ :: SomeAsyncException) <- fromException failure ->
                    throwIO failure
            answered -> pure answered

{- | What a write says first of an earlier run a node refused, while a
transaction that run saved can still be accepted: until when, what sending it
would make, and the file to throw away. A transaction of the run counts
whether the node refused it or it was given up with the run. A read with no
answer leaves the warning given.
-}
refusedRunWarnings
    :: FilePath -> Cage.Session Cage.NoWitness IO -> IO [Text]
refusedRunWarnings dir view = do
    entries <- readJournal dir
    let ended =
            [ h
            | (h, BundleDead{}) <- bundleStates entries
            , not (null (refusedMembers entries (membersOf entries h)))
            ]
    if null ended
        then pure []
        else do
            tipSlot <- Cage.observedSlot <$> Cage.tip view
            fmap catMaybes . forM ended $ \h -> do
                known <-
                    fmap catMaybes . forM (membersOf entries h) $ \m ->
                        fmap (m,) <$> savedTx dir entries h m
                if any (openAt tipSlot . snd) known
                    then warn entries tipSlot h known
                    else pure Nothing
  where
    warn entries tipSlot h known = do
        answered <- Cage.inclusion view (map (txIdTx . snd) known)
        let absent = case answered of
                Right fact ->
                    [m | (m, Cage.NotOnChain) <- zip known (Cage.value fact)]
                Left _ -> known
        can <- stillLandable view tipSlot absent
        if null can
            then pure Nothing
            else do
                until' <- latestEnd view (map snd can)
                pure . Just $
                    "an earlier run was refused, and a transaction it saved \
                    \can still be accepted until "
                        <> fromMaybe "a time with no end" until'
                        <> "."
                        <> again (map (waitingLine entries . fst) can)
                        <> " Do not send it; throw the file away: "
                        <> T.pack (savedBundlePath dir h)
    -- only a creation and a booking can be made twice, and a creation only
    -- by its create, not by a publication of its run
    again lines'
        | any (makes "create" (== "create")) lines' =
            " Sending it can make a second registry."
        | any (makes "insert" (const True)) lines' =
            " Sending it can make a second booking of that key."
        | otherwise = ""
    makes command step line' =
        command `T.isSuffixOf` journalCommand line'
            && step (journalStep line')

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
