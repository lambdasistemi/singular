{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE ScopedTypeVariables #-}

{- |
Module      : Singular.CLI.State
Description : Create the registry of an application, and fold its pending registrations, with the library's builders
License     : Apache-2.0

The commands that make a registry on the proved design and fold what is booked
in it. They are written once, against the library's builders, and a program
hosts them by handing over what it knows of its application: the policy of the
application and the validators it owns, the steps it adds to the creation of a
registry, and the pending registrations it lets a fold spend. The neutral
@singular@ program knows no application beyond the policy it is given; open datum
knows its request validator.

@create@ publishes the state validator, and the validators the application
owns, as reference scripts when no live copy of them exists, each in a transaction
of its own; a later registry finds the live copies and sends one transaction. The
transaction that creates the registry spends the seed.

@fold@ builds, from the chain alone, the transaction that folds the pending
registrations the caller names into the registry: it reads the registry's state,
replays its public history and proves each key absent. Nothing of the
registrations' booker is needed.
-}
module Singular.CLI.State
    ( -- * What a program hosts
      Host (..)
    , neutralHost
    , releaseInspects

      -- * The commands
    , runStateCreate
    , runStateFold
    ) where

import Control.Exception
    ( SomeAsyncException
    , SomeException
    , annotateIO
    , fromException
    , throwIO
    , tryJust
    )
import Control.Monad (forM_, unless)
import Data.Aeson (Value, object, toJSON, (.=))
import Data.ByteString (ByteString)
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Short qualified as SBS
import Data.Either (fromRight)
import Data.Functor ((<&>))
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (nub)
import Data.Maybe (fromMaybe, isJust, maybeToList)
import Data.Text (Text)
import Data.Text qualified as T
import Lens.Micro ((^.))
import System.Timeout (timeout)

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Allegra.Scripts (ValidityInterval (..))
import Cardano.Ledger.Api.Tx (bodyTxL)
import Cardano.Ledger.Api.Tx.Body (vldtTxBodyL)
import Cardano.Ledger.Api.Tx.Out (coinTxOutL)
import Cardano.Ledger.BaseTypes (Network (Testnet), StrictMaybe (..))
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (Script, hashScript)
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value (PolicyID (..))
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Slotting.Slot (SlotNo (..))

import Singular.CLI.Budget (wholeEnd)
import Singular.CLI.Command
    ( ApplicationPolicy (..)
    , RegistryAccess (..)
    , StateCreateArgs (..)
    , StateFoldArgs (..)
    , WriteSettings (..)
    )
import Singular.CLI.Failure
    ( OfACreation (..)
    , SayAfterwards (..)
    , SeedOnScreen (..)
    , reportedOf
    )
import Singular.CLI.Live (receipt, txInText)
import Singular.CLI.Promise (Promise (..))
import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.CLI.Registry (registryFields)
import Singular.CLI.Session
    ( Env (..)
    , WriteContext (..)
    , failWith
    , failWithFields
    , readStep
    , readsIn
    , stageHandOver
    , stageSeedChoice
    , stageSeedShown
    )
import Singular.CLI.Steps
    ( creationToken
    , loadReleaseBlueprint
    , observeOutput
    , refusalFields
    , refuseUnserved
    , refusing
    , renderRefusal
    , scriptSource
    , sendStep
    , stateWrite
    )
import Singular.CLI.Stop
    ( Saw (..)
    , Unsettled (..)
    , creationSeeds
    , creations
    , mayStillCreateLines
    , seenCreatingLines
    )
import Singular.Registry.Blueprint (Blueprint)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.ContractTable
    ( applicationRows
    , appliedStatePolicy
    , loadContractTable
    )
import Singular.Registry.Deployment (renderOutRef)
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.Ledger (ConwayEra, TxOut)
import Singular.Registry.LedgerProvider (Session, SubmitResult (..))
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.SessionIO qualified as Cage
import Singular.Registry.SessionServices qualified as Services
import Singular.Registry.Signing (signedTx)
import Singular.Registry.StateToken (renderStateToken)
import Singular.Registry.TrieState
    ( RegistryIdentity (..)
    , StatePolicyId (..)
    )
import Singular.Registry.TxBuilder.Internal (scriptHashBytes)
import Singular.Registry.WaitTypes (WaitFailure (..), WaitStage (..))
import Singular.State.Assemble
    ( Payer (..)
    , Program
    , inlineDatumOf
    , resolvePayer
    )
import Singular.State.Fold qualified as Fold
import Singular.State.Genesis (buildGenesis)
import Singular.State.Publication
    ( Publication (..)
    , ReferenceDiscovery (..)
    , References (..)
    , planNextReference
    , planReferences
    )
import Singular.State.Records (decodeStateDatum)
import Singular.State.Refusal (Refusal (DuplicateKey))
import Singular.State.Script
    ( ScriptSource (..)
    , StateScript (..)
    , referenceOutputs
    , stateScriptFromBlueprint
    )

-- | What a program that hosts the commands knows of its application.
data Host = Host
    { hostCreates :: Bool
    {- ^ Whether the program composes an application whose step makes the
    creation of a registry valid: the state validator requires the
    application's configuration token in every genesis, so a program without
    one cannot create a registry
    -}
    , hostScripts
        :: Blueprint
        -> ScriptHash
        -> Maybe ApplicationPolicy
        -> Either String (PolicyID, [Script ConwayEra])
    {- ^ The policy of the application, which a registry is opened with, and
    the validators the application owns, from the release's blueprint, the hash
    of the state validator the application is parameterised with and the policy
    the caller gave, when the program lets the caller give it
    -}
    , hostCreation
        :: [(Script ConwayEra, ScriptSource)]
        -> TxIn
        -> RegistryIdentity
        -> Program ()
    {- ^ The steps the application adds to the transaction that creates a
    registry, given where each validator it owns is taken from, the seed and
    the registry
    -}
    , hostFold
        :: Session NoWitness IO
        -> Network
        -> [(Script ConwayEra, ScriptSource)]
        -> IO (Either String Fold.Application)
    {- ^ What the application contributes to a fold, given where each
    validator it owns is taken from
    -}
    , hostInspects :: ScriptHash -> IO Bool
    {- ^ Whether the program's own @inspect@ answers for a registry of the
    state validator of this hash
    -}
    }

{- | Whether @inspect@ answers for a registry of this state validator: the
table of releases names it.
-}
releaseInspects :: ScriptHash -> IO Bool
releaseInspects hash =
    loadContractTable <&> \case
        Left _ -> False
        Right table ->
            scriptHashBytes hash
                `elem` map appliedStatePolicy (applicationRows table)

{- | The program that knows no application beyond the policy it is given: it
creates a registry with no step of its own and folds nothing.
-}
neutralHost :: Host
neutralHost =
    Host
        { hostCreates = False
        , hostScripts = \_ _ given -> case given of
            Nothing -> Left "no application policy is given"
            Just (ApplicationPolicy bytes) -> case hashFromBytes (SBS.fromShort bytes) of
                Just hash -> Right (PolicyID (ScriptHash hash), [])
                Nothing -> Left "the application policy is not a 28-byte hash"
        , hostCreation = \_ _ _ -> pure ()
        , hostInspects = releaseInspects
        , hostFold = \_ _ _ ->
            pure
                (Left "this program composes no application, so it folds nothing")
        }

-- ---------------------------------------------------------
-- create
-- ---------------------------------------------------------

{- | Create a registry: publish the scripts no live copy carries, then spend
the seed.
-}
runStateCreate :: Text -> Env -> Host -> StateCreateArgs -> IO Value
runStateCreate command env host a = do
    unless (hostCreates host) $
        failWith ClientRefusal creationNeedsAnApplication
    blueprint <- loadReleaseBlueprint (stateCreateBlueprint a)
    stateScript <-
        either (failWith ClientRefusal . ("the state validator: " <>)) pure $
            stateScriptFromBlueprint blueprint
    (application, own) <-
        either (failWith ClientRefusal) pure $
            hostScripts
                host
                blueprint
                (hashScript stateScript)
                (stateCreatePolicy a)
    let ws = stateCreateWrite a
        magic = providerMagic (writeProvider ws)
        scripts = stateScript : own
    kept <- newIORef (pure [])
    creating <- newIORef Nothing
    seedShown <- newIORef False
    sayingUnsettled env kept creating seedShown
        . stateWrite
            env
            (stateCreateStateDir a)
            (creationToken (hashScript stateScript))
            command
            ws
        $ \wc reconciled -> do
            -- a stop may say this create can be run again with --seed
            stageSeedChoice wc
            let payer = wcCaller wc
            (found, published, discovery) <-
                publishScripts wc payer (maybeToList (stateCreateSeed a)) scripts
            let sourceOf script = scriptSource script found
                stateSource = sourceOf stateScript
                ownSources = [(script, sourceOf script) | script <- own]
            (confirmed, (registry, seed)) <-
                keepingOutcome
                    env
                    Keeping
                        { keepingPolicy = PolicyID (hashScript stateScript)
                        , keepingSeedGiven = isJust (stateCreateSeed a)
                        , keepingLook =
                            (\answers -> if answers then Just (writeProvider ws) else Nothing)
                                <$> hostInspects host (hashScript stateScript)
                        , keepingSaid = kept
                        , keepingCreating = creating
                        , keepingSeedShown = seedShown
                        }
                    wc
                    $ \sending ->
                        sendStep
                            sending
                            "create"
                            ["wallet outputs"]
                            ( \(RegistryIdentity _ name, _) -> HoldsToken (PolicyID (hashScript stateScript)) name
                            )
                            $ \view -> do
                                funded <- resolvePayer view payer >>= refusing
                                let seed = fromMaybe (fst (payerFunding funded)) (stateCreateSeed a)
                                carriers <-
                                    concat
                                        <$> traverse
                                            ( \(script, source) ->
                                                referenceOutputs view script source >>= refusing
                                            )
                                            ownSources
                                (tx, registry) <-
                                    buildGenesis
                                        view
                                        (StateScript stateScript stateSource)
                                        seed
                                        application
                                        payer
                                        carriers
                                        (hostCreation host ownSources seed)
                                        >>= refusing
                                pure (tx, (registry, seed))
            let RegistryIdentity _ name = registry
                token = (PolicyID (hashScript stateScript), name)
            (output, out) <-
                observeOutput wc "create" confirmed 0 (HoldsToken (fst token) name)
            pure . receipt command Success $
                registryFields magic token
                    <> [ ("stateToken", toJSON (renderStateToken token))
                       , ("seed", toJSON (txInText seed))
                       , ("stateOutput", toJSON (txInText output))
                       , ("root", toJSON (rootOf out))
                       ,
                           ( "applicationPolicy"
                           , toJSON (hexOf (scriptHashBytes (policyHash application)))
                           )
                       ,
                           ( "scripts"
                           , toJSON
                                ( scriptsFields
                                    (zip ("state" : map (const "application") own) scripts)
                                    found
                                    published
                                    discovery
                                )
                           )
                       , ("reconciled", reconciled)
                       ]
  where
    policyHash (PolicyID hash) = hash

-- | What the step that creates a registry needs to speak of its outcome.
data Keeping = Keeping
    { keepingPolicy :: PolicyID
    -- ^ the policy of the registry's state token
    , keepingSeedGiven :: Bool
    , keepingLook :: IO (Maybe ProviderSettings)
    {- ^ the settings to look with, where the program's inspect answers for
    this contract
    -}
    , keepingSaid :: IORef (IO [Text])
    -- ^ where the lines for a person wait until the command has stopped
    , keepingCreating :: IORef (Maybe (Maybe Text))
    {- ^ once the creation was handed over: the one seed its body names, for
    the reason of any later stop
    -}
    , keepingSeedShown :: IORef Bool
    -- ^ whether a staged run's own lines have told a person that seed
    }

{- | Run the step that creates the registry, noting in memory the transaction
just before it is handed over, and that the chain showed it in a block. That
does not show the registry was made: its scripts may have failed. Once seen,
the lines of a later stop say what was seen. When the step stops with it
handed over and not seen, keep what a person has to read: the journal is not
asked, the chain is read for the time only when the lines will be shown, and
nothing done here takes the place of the stop.
-}
keepingOutcome
    :: Env
    -> Keeping
    -> WriteContext
    -> (WriteContext -> IO a)
    -> IO a
keepingOutcome env keeping wc step = do
    handed <- newIORef Nothing
    seen <- newIORef False
    let caps = wcCapabilities wc
        noting signed = do
            handOver (Just (signedTx signed))
            answer <- capSubmit caps signed
            -- these two answers say it is not on the chain through this
            case answer of
                SubmitRefused _ -> handOver Nothing
                SubmitWrongNetwork _ _ -> handOver Nothing
                _ -> pure ()
            pure answer
        handOver sent = do
            writeIORef handed sent
            writeIORef (keepingCreating keeping) (seedOf <$> sent)
        confirming signed = do
            capConfirm caps signed
            -- a run that hands nothing over has nothing to say was seen
            readIORef handed >>= mapM_ sawIt
        sawIt tx = do
            writeIORef seen True
            writeIORef (keepingSaid keeping) (seenLines tx)
        watched =
            caps{capSubmit = noting, capConfirm = confirming}
        -- a staged run hands nothing to these capabilities: the session
        -- tells each transaction it hands over, and only the creation's
        -- seed is noted, so nothing more is said at a terminal
        handedByTheSession signed = case tokenOf signed of
            Nothing -> pure (pure ())
            Just _ -> do
                writeIORef (keepingCreating keeping) (Just (seedOf signed))
                pure (writeIORef (keepingCreating keeping) Nothing)
    stageHandOver wc handedByTheSession
    stageSeedShown wc (writeIORef (keepingSeedShown keeping) True)
    tryJust thrownBy (step wc{wcCapabilities = watched}) >>= \case
        Right done -> pure done
        Left failure -> do
            _ <- tryJust thrownBy $ do
                sent <- readIORef handed
                shown <- readIORef seen
                unless shown $ forM_ sent (notice failure)
            throwIO failure
  where
    -- the lines are made only for a person who will see them
    notice failure tx =
        envSigningNotice env $ do
            unsettledLines failure tx
                >>= writeIORef (keepingSaid keeping) . pure
            pure []
    seedOf tx = case creationSeeds [tx] of
        [seed] -> Just (renderOutRef seed)
        _ -> Nothing
    -- asking whether inspect answers never costs the lines
    looking =
        fromRight Nothing <$> tryJust thrownBy (keepingLook keeping)
    seenLines tx = case tokenOf tx of
        Nothing -> pure []
        Just token ->
            seenCreatingLines
                (envProgram env)
                (renderStateToken token)
                (seedOf tx)
                (keepingSeedGiven keeping)
                <$> looking
    unsettledLines failure tx = case tokenOf tx of
        Nothing -> pure []
        Just token -> do
            saw <- sawOf failure (endOf tx)
            look <- looking
            pure $
                mayStillCreateLines
                    (envProgram env)
                    Unsettled
                        { unsettledToken = renderStateToken token
                        , unsettledSaw = saw
                        , unsettledSeed = seedOf tx
                        , unsettledSeedGiven = keepingSeedGiven keeping
                        , unsettledLook = look
                        }
    tokenOf tx =
        case [ (policy, name)
             | (policy, _, name) <- creations [tx]
             , policy == keepingPolicy keeping
             ] of
            [token] -> Just token
            _ -> Nothing
    -- the time is read only for a window that is named in the lines
    sawOf failure end = case waitOf failure of
        Just waited
            | waitStage waited == SessionConfirmationWait
            , isJust (waitClosedAt waited) ->
                pure ClosedWithout
            | waitStage waited == UndecidedConfirmationWait ->
                ClosedUnknown <$> untilWhen end
        _ -> MayStillLand <$> untilWhen end
    waitOf failure = fromException (snd (reportedOf failure))
    endOf tx = case tx ^. bodyTxL . vldtTxBodyL of
        ValidityInterval _ (SJust end) -> Just end
        _ -> Nothing
    untilWhen = \case
        Nothing -> pure "its end, which cannot be read"
        Just end@(SlotNo number) -> do
            at <-
                tryJust thrownBy
                    . timeout (10 * 1000000)
                    . Cage.withLatest
                        ( readsIn
                            (wcSource wc)
                            (wcTracer wc)
                            (wcCapabilities wc)
                        )
                    $ \view -> Services.slotStart view end
            pure . wholeEnd (toInteger number) $ case at of
                Right (Just (Right time)) -> Just time
                _ -> Nothing

-- | What a call threw, a cancellation left to pass.
thrownBy :: SomeException -> Maybe SomeException
thrownBy failure = case fromException failure of
    Just (_ :: SomeAsyncException) -> Nothing
    Nothing -> Just failure

{- | The command's stop, with what was kept for a person to read after it
noted on it.
-}
sayingUnsettled
    :: Env
    -> IORef (IO [Text])
    -> IORef (Maybe (Maybe Text))
    -> IORef Bool
    -> IO a
    -> IO a
sayingUnsettled env kept creating seedShown =
    annotateIO (SayAfterwards (readIORef kept >>= envSigningNotice env))
        . annotateIO (OfACreation (readIORef creating))
        . annotateIO (SeedOnScreen (readIORef seedShown))

{- | Publish one missing script at a time. Confirmation and readback finish
before the next fresh chain view chooses funding or a missing script. A rerun
reuses every genuine live copy after stateWrite reconciles uncertain sends.
-}
publishScripts
    :: WriteContext
    -> Addr
    -> [TxIn]
    -> [Script ConwayEra]
    -> IO ([(ScriptHash, TxIn)], [(ScriptHash, TxIn)], [ReferenceDiscovery])
publishScripts wc payer reserved scripts = next [] []
  where
    next published discovery = do
        let remaining =
                [ script
                | script <- scripts
                , hashScript script `notElem` map fst published
                ]
        references <-
            readStep
                (wcTracer wc)
                (wcSource wc)
                ["wallet outputs", "reference scripts"]
                (wcCapabilities wc)
                (\view -> planNextReference reserved view payer remaining)
                >>= refusing
        let seen = discovery <> referencesDiscovery references
        case referencesPublication references of
            Nothing ->
                pure
                    ( [(hash, ref) | (hash, (ref, _)) <- referencesLive references]
                        <> published
                    , published
                    , seen
                    )
            Just publication -> case publicationOutputs publication of
                [(hash, _)] -> do
                    let step = publicationStep hash
                    (confirmed, (located, freshDiscovery)) <-
                        sendStep
                            wc
                            step
                            ["wallet outputs", "reference scripts"]
                            (CarriesScript . fst . fst)
                            $ \view -> do
                                fresh <- planNextReference reserved view payer remaining >>= refusing
                                case referencesPublication fresh of
                                    Just built
                                        | [located@(actual, _)] <- publicationOutputs built
                                        , actual == hash ->
                                            pure (publicationTx built, (located, referencesDiscovery fresh))
                                    _ ->
                                        failWith
                                            ClientRefusal
                                            "the live script copies changed while publication was being planned; run the command again"
                    _ <- observeOutput wc step confirmed 0 (CarriesScript hash)
                    next (published <> [located]) (seen <> freshDiscovery)
                _ ->
                    failWith ClientRefusal "the publication must hold exactly one script"
    publicationStep hash = case scripts of
        [_] -> "publish-scripts"
        state : _ | hashScript state == hash -> "publish-state-script"
        _ -> "publish-application-script"

-- | The scripts of the creation, each with where it is taken from and whether this run published it.
scriptsFields
    :: [(Text, Script ConwayEra)]
    -> [(ScriptHash, TxIn)]
    -> [(ScriptHash, TxIn)]
    -> [ReferenceDiscovery]
    -> [Value]
scriptsFields named found published discovery =
    [ object
        [ "script" .= role
        , "hash" .= hexOf (scriptHashBytes (hashScript script))
        , "reference" .= fmap txInText (lookup (hashScript script) found)
        , "published" .= (hashScript script `elem` map fst published)
        , "outcome"
            .= ( if hashScript script `elem` map fst published
                    then "published"
                    else "reused" :: Text
               )
        , "discovery" .= discoveryField (hashScript script)
        ]
    | (role, script) <- named
    ]
  where
    discoveryField hash =
        let candidates =
                nub
                    [ candidate
                    | ReferenceDiscovery expected inspected <- discovery
                    , expected == hash
                    , candidate <- inspected
                    ]
        in  object
                [ "status"
                    .= ( if any ((== Just hash) . snd) candidates
                            then "live copy"
                            else "no live copy" :: Text
                       )
                , "candidates"
                    .= [ object
                            [ "reference" .= txInText ref
                            , "foundHash" .= fmap (hexOf . scriptHashBytes) actual
                            , "expectedHash" .= hexOf (scriptHashBytes hash)
                            , "verdict"
                                .= (if actual == Just hash then "genuine" else "foreign" :: Text)
                            ]
                       | (ref, actual) <- candidates
                       ]
                ]

-- | The root a state output's datum carries, in hex.
rootOf :: TxOut ConwayEra -> Text
rootOf out = maybe "" hexOf (inlineDatumOf out >>= decodeStateDatum)

hexOf :: ByteString -> Text
hexOf = T.pack . BC.unpack . B16.encode

-- ---------------------------------------------------------
-- fold
-- ---------------------------------------------------------

{- | Fold the pending registrations the caller names into the registry, built
from the chain alone.
-}
runStateFold :: Env -> Host -> StateFoldArgs -> IO Value
runStateFold env host a = do
    blueprint <- loadReleaseBlueprint (stateFoldBlueprint a)
    stateScript <-
        either (failWith ClientRefusal . ("the state validator: " <>)) pure $
            stateScriptFromBlueprint blueprint
    (_, own) <-
        either (failWith ClientRefusal) pure $
            hostScripts host blueprint (hashScript stateScript) Nothing
    let token@(policy, name) = accessToken (stateFoldAccess a)
        ws = stateFoldWrite a
        magic = providerMagic (writeProvider ws)
        PolicyID statePolicyHash = policy
        registry =
            RegistryIdentity
                (StatePolicyId (scriptHashBytes statePolicyHash))
                name
        scripts = stateScript : own
    refuseUnserved (PolicyID (hashScript stateScript)) token
    stateWrite env (stateFoldStateDir a) token "fold" ws $ \wc reconciled -> do
        let payer = wcCaller wc
        (confirmed, folded) <-
            sendStep
                wc
                "fold"
                ["wallet outputs", "reference scripts", "registry"]
                (const (HoldsToken policy name))
                $ \view -> do
                    references <- planReferences view payer scripts >>= refusing
                    let found = [(hash, ref) | (hash, (ref, _)) <- referencesLive references]
                        sourceOf script = scriptSource script found
                    contributed <-
                        hostFold host view Testnet [(script, sourceOf script) | script <- own]
                            >>= either (failWith ClientRefusal) pure
                    selected <-
                        Fold.attemptFold
                            view
                            (StateScript stateScript (sourceOf stateScript))
                            contributed
                            registry
                            (stateFoldPending a)
                            payer
                            (stateFoldLimit a)
                            >>= either foldRefused pure
                    pure (Fold.foldTransaction selected, selected)
        (output, out) <-
            observeOutput wc "fold" confirmed 0 (HoldsToken policy name)
        pure . receipt "fold" Success $
            registryFields magic token
                <> [ ("stateToken", toJSON (renderStateToken token))
                   , ("stateOutput", toJSON (txInText output))
                   , ("root", toJSON (rootOf out))
                   , ("lovelace", toJSON (coinOf out))
                   ,
                       ( "folded"
                       , toJSON
                            [ object
                                [ "pending" .= txInText (Fold.pendingRef pending)
                                , "key" .= hexOf (Fold.requestKey (Fold.pendingRequest pending))
                                , "kind" .= requestKind (Fold.pendingRequest pending)
                                ]
                            | pending <- Fold.foldSelected folded
                            ]
                       )
                   , ("skipped", skippedValue (Fold.foldSkipped folded))
                   , ("left", toJSON (Fold.foldLeft folded))
                   , ("reconciled", reconciled)
                   ]
  where
    coinOf out = let Coin c = out ^. coinTxOutL in c
    foldRefused failure =
        failWithFields
            ClientRefusal
            (renderRefusal (Fold.foldFailureReason failure))
            $ refusalFields (Fold.foldFailureReason failure)
                <> case Fold.foldFailureObserved failure of
                    Nothing -> []
                    Just (holders, left) ->
                        [ ("folded", toJSON ([] :: [Value]))
                        , ("skipped", skippedValue holders)
                        , ("left", toJSON left)
                        ]
    skippedValue holders =
        toJSON
            [ object
                [ "reference" .= txInText (Fold.skippedRef holder)
                , "reason" .= skipReason (Fold.skippedReason holder)
                ]
            | holder <- holders
            ]
    requestKind Fold.RegistrationRequest{} = "registration" :: Text
    requestKind Fold.TerminationRequest{} = "termination"
    skipReason Fold.HeldAtKeyAddress = "held at a key address" :: Text
    skipReason Fold.DecodedForAnotherRegistry = "a request of another registry"
    skipReason Fold.NotAcceptedByApplication = "not accepted by the application's decode"
    -- the same words: the receipt says what the decode did
    skipReason Fold.HoldsNoDatum = skipReason Fold.NotAcceptedByApplication
    skipReason (Fold.UnfoldableRequest (DuplicateKey key)) =
        "another foldable request has already taken the key " <> hexOf key
    skipReason (Fold.UnfoldableRequest reason) = T.pack (renderRefusal reason)

{- | Why a program that composes no application cannot create a registry. The
state validator requires the application's configuration token in every
genesis, which only the application's own builder adds, so the command stops
before it publishes or sends anything.
-}
creationNeedsAnApplication :: String
creationNeedsAnApplication =
    "registry creation needs an application: this program composes none, and the \
    \state validator refuses a registry whose creation does not mint its \
    \application's configuration token. Create the registry with the \
    \application's own command; nothing was published or sent."
