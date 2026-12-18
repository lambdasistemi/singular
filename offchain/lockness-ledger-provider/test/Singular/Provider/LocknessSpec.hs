{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.Provider.LocknessSpec
Description : Sessions of the adapter over recorded Koios answers
License     : Apache-2.0

Every read of a session is answered through haskell-lockness, over the
recordings of the preprod network or a provider value built over them. The
values compared with are read from the recordings, never from the code under
test.
-}
module Singular.Provider.LocknessSpec (spec) where

import Cardano.Crypto.Hash.Class (hashToBytes)
import Cardano.Ledger.Api.PParams (PParams)
import Cardano.Ledger.Api.Tx.Out (addrTxOutL)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Hashes (extractHash)
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Control.Exception (IOException, try)
import Control.Monad (forM_, replicateM, void)
import Data.Aeson (Value (..))
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Types (parseEither)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.Either (isLeft)
import Data.IORef (modifyIORef', newIORef, readIORef, writeIORef)
import Data.List (isSubsequenceOf, sortOn)
import Data.List.NonEmpty (NonEmpty (..))
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Data.Vector qualified as V
import Lens.Micro ((^.))
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Provider (Provider (..))
import Singular.Provider.Lockness (locknessLedgerProvider)
import Singular.Provider.Lockness.Fixtures
import Singular.Provider.Lockness.Operations
import Singular.Provider.Lockness.Providers
import Singular.Provider.Lockness.Recorded
import Singular.Registry.Evidence
    ( Evidenced (..)
    , SessionBinding (..)
    )
import Singular.Registry.LedgerProvider
import Singular.Registry.NetworkTime (networkMagic)
import Singular.Registry.TimeSource (loadPinnedSource)
import System.FilePath ((</>))
import Test.Hspec
    ( Spec
    , describe
    , it
    , runIO
    , shouldBe
    , shouldNotSatisfy
    , shouldReturn
    , shouldSatisfy
    )

spec :: Spec
spec = do
    recordings <- runIO loadRecordings
    let recorded = withRecordedProvider recordings
        outputsOf query p =
            withSession p $ \session ->
                outputs session query >>= \case
                    Left why -> pure (Left why)
                    Right answer -> pure (Right (value answer))
        entries = expectedEntries recordings
        addressOf name = do
            refs <- expectedRefs name
            case refs of
                r : _ ->
                    pure (recordedOutput recordings r ^. addrTxOutL)
                [] -> fail (name <> " is empty")

    describe "a tip session" $ do
        it "reads the outputs at an address with their ledger bytes" $
            recorded $ \p ->
                mapM_
                    ( \name -> do
                        address <- addressOf name
                        expected <- entries name
                        outputsOf (AtAddress address) p
                            `shouldReturn` Right expected
                    )
                    [ "outputs-address-483f.json"
                    , "outputs-address-70fd.json"
                    ]
        it "reads the outputs holding an asset and a policy" $
            recorded $ \p -> do
                asset <- entries "outputs-asset-bb41.json"
                outputsOf (HoldingAsset registryToken) p
                    `shouldReturn` Right asset
                policy <- entries "outputs-policy-8ac9.json"
                length policy `shouldBe` 2
                outputsOf (HoldingPolicy policy8ac9) p
                    `shouldReturn` Right policy
        it "reads an exact reference and a reference script" $
            recorded $ \p -> do
                input <- entries "outputs-input-9c82.json"
                case input of
                    [(reference, _)] ->
                        outputsOf (AtTxIn reference) p
                            `shouldReturn` Right input
                    _ -> fail "one reference expected"
                script <- entries "outputs-ref-c05d.json"
                outputsOf (CarryingReferenceScript scriptC05d) p
                    `shouldReturn` Right script
        it "refuses an absent exact reference by name" $
            recorded $ \p -> do
                [(reference, _)] <- entries "outputs-input-9c82.json"
                let gone = dropping reference p
                outputsOf (AtTxIn reference) gone
                    `shouldReturn` Left (MissingOutput reference)
                outputsOf
                    ( AnyOf
                        ( CarryingReferenceScript scriptA93d
                            :| [AtTxIn reference]
                        )
                    )
                    gone
                    `shouldReturn` Left (MissingOutput reference)
        it "composes queries as their union and intersection" $
            recorded $ \p -> do
                input <- entries "outputs-input-9c82.json"
                other <- entries "outputs-input-e8f6.json"
                token <- entries "outputs-asset-bb41.json"
                policy <- entries "outputs-policy-8ac9.json"
                (asked, apart) <- case (input, other) of
                    ([(one, _)], [(two, _)]) -> pure (one, two)
                    _ -> fail "one reference each expected"
                let held = HoldingAsset registryToken
                    either' a b = sortOn fst (a <> b)
                -- a union of operands that answer the same output
                recordedUnion <- entries "outputs-anyof-input-ref.json"
                recordedUnion `shouldBe` input
                outputsOf
                    ( AnyOf
                        ( AtTxIn asked
                            :| [CarryingReferenceScript scriptC05d]
                        )
                    )
                    p
                    `shouldReturn` Right recordedUnion
                -- a union that neither operand answers alone
                length (either' input token) `shouldBe` 2
                outputsOf (AnyOf (AtTxIn asked :| [held])) p
                    `shouldReturn` Right (either' input token)
                outputsOf
                    ( AnyOf
                        (CarryingReferenceScript scriptC05d :| [held])
                    )
                    p
                    `shouldReturn` Right (either' input token)
                -- an intersection smaller than its first operand
                length policy `shouldBe` 2
                length token `shouldBe` 1
                outputsOf
                    (AllOf (HoldingPolicy policy8ac9 :| [held]))
                    p
                    `shouldReturn` Right token
                -- operands with nothing in common
                outputsOf
                    ( AllOf
                        ( AtTxIn asked
                            :| [CarryingReferenceScript scriptA93d]
                        )
                    )
                    p
                    `shouldReturn` Right []
                -- and one that keeps what both name
                outputsOf
                    ( AllOf
                        ( AtTxIn apart
                            :| [CarryingReferenceScript scriptA93d]
                        )
                    )
                    p
                    `shouldReturn` Right other
        it "answers several references once, live or missing" $
            recorded $ \p -> do
                [first'] <- entries "outputs-input-9c82.json"
                [second'] <- entries "outputs-input-e8f6.json"
                let a = fst first'
                    b = fst second'
                let both =
                        ReferencedOutputs
                            { liveOutputs = sortOn fst [first', second']
                            , missingReferences = []
                            }
                withSession p $ \session ->
                    fact (referencedOutputs session (b :| [a, b]))
                        `shouldReturn` both
                withSession (dropping a p) $ \session ->
                    fact (referencedOutputs session (a :| [b]))
                        `shouldReturn` ReferencedOutputs [second'] [a]
        it "reads the protocol parameters the ledger reads" $
            recorded $ \p -> do
                expected <- recordedParameters
                withSession p $ \session ->
                    fact (protocolParameters session)
                        `shouldReturn` expected
        it "observes the tip" $
            recorded $ \p -> do
                expected <- expectedJson "tip.json"
                withSession p $ \session ->
                    fact (tipObservation session)
                        `shouldReturn` TipObservation
                            { observedSlot =
                                SlotNo (numberAt "slot" expected)
                            , observedHash =
                                unhex (textAt "block-hash" expected)
                            , observedHeight = numberAt "height" expected
                            , observedBlockTime =
                                numberAt "block-time" expected
                            }
        it "reads the served network" $
            recorded $ \p ->
                withSession p $ \session ->
                    fact (servedNetwork session) `shouldReturn` network
        it "reads whether a script's stake credential is registered" $
            recorded $ \p -> do
                rows <- expectedJson "script-registered.json"
                withSession p $ \session ->
                    mapM_
                        ( \row ->
                            fact
                                ( scriptRegistered
                                    session
                                    ( stakeScript
                                        (textAt "stake-address" row)
                                    )
                                )
                                `shouldReturn` boolAt "registered" row
                        )
                        (arrayOf rows)
        it "reads the mint record of an asset" $
            recorded $ \p -> do
                expected <- expectedJson "mint-record.json"
                withSession p $ \session ->
                    fact (mintRecord session mintedAsset)
                        `shouldReturn` Just
                            MintRecord
                                { mintTransaction =
                                    txIdHex (textAt "mint-tx" expected)
                                , mintSpentInputs =
                                    [ txIn t
                                    | String t <- arrayAt "spent" expected
                                    ]
                                , mintSupply =
                                    numberAt "supply" expected
                                }
        it "says where each transaction sits, in the order asked" $
            recorded $ \p -> do
                rows <- arrayOf <$> expectedJson "inclusion.json"
                let landed =
                        txIdHex
                            "c8c5be03023b828cffd1dc623b345c3e\
                            \f061f73b0d7ddb1b8b4d924d2a1c57a3"
                    unknown =
                        txIdHex (Text.replicate 64 "0")
                expected <- case rows of
                    [Object o, String "not-found"]
                        | Just found <- KM.lookup "included" o ->
                            pure
                                [ IncludedAt
                                    ( At
                                        ( SlotNo
                                            (numberAt "slot" found)
                                        )
                                        ( unhex
                                            (textAt "block-hash" found)
                                        )
                                    )
                                    (numberAt "confirmations" found)
                                , NotOnChain
                                ]
                    _ -> fail "unexpected inclusion.json"
                withSession p $ \session -> do
                    fact (inclusion session [landed, unknown])
                        `shouldReturn` expected
                    fact (inclusion session []) `shouldReturn` []
        it "gives the pinned network time" $
            recorded $ \p ->
                withSession p $ \session -> do
                    time <- fact (networkTime session)
                    networkMagic time `shouldBe` 1
        it "reads one pinned time source for each session" $
            recorded $ \p -> do
                loads <- newIORef (0 :: Int)
                let loading =
                        modifyIORef' loads (+ 1) >> loadPinnedSource 1 Nothing
                    provider =
                        locknessLedgerProvider network loading p noSubmitter
                    three session =
                        replicateM 3 (fact (networkTime session))
                forM_ [1, 2] $ \sessions -> do
                    acquire provider (Latest network) three
                        >>= either (fail . show) (const (pure ()))
                    readIORef loads `shouldReturn` sessions
        it "reads the served network without the time source" $
            recorded $ \p -> do
                let unreadable =
                        BackendReadFailure "time source unreadable: a stand-in"
                    provider =
                        locknessLedgerProvider
                            network
                            (pure (Left unreadable))
                            p
                            noSubmitter
                answers <-
                    acquire provider (Latest network) $ \session -> do
                        served <- fact (servedNetwork session)
                        time <- networkTime session
                        pure (served, void time)
                answers `shouldBe` Right (network, Left unreadable)
        it "asks every state read at the tip" $
            recorded $ \p -> do
                (traced, asked) <- tracing p
                withSession traced $ \session -> do
                    sessionBinding session `shouldBe` Unbound
                    stateReads session
                requests <- asked
                let points =
                        [ at | Asked _ (Just at) <- requests
                        ]
                length points `shouldSatisfy` (>= 5)
                points `shouldBe` map (const O.AtTip) points

    describe "a session at a point" $ do
        let slot = 133795571
            hash = BS.replicate 32 0x69
            point = At (SlotNo slot) hash
            held = O.ChainPoint slot (O.BlockHash hash)
            acquireAt p at use =
                withAdapter p $ \provider ->
                    acquire provider (AtPoint network at) use
        it "names the point in every state request it makes" $
            recorded $ \p -> do
                live <- newIORef True
                (traced, asked) <- tracing (holding held live p)
                result <- acquireAt traced point $ \session -> do
                    sessionBinding session
                        `shouldBe` Bound (toInteger slot) hash
                    stateReads session
                either (fail . show) pure result
                requests <- asked
                let points = [at | Asked _ (Just at) <- requests]
                length points `shouldSatisfy` (>= 5)
                points `shouldBe` map (const (O.AtPoint held)) points
        it "refuses a point the provider holds no more, by name" $
            recorded $ \p -> do
                live <- newIORef False
                acquireAt (holding held live p) point (const (pure ()))
                    `shouldReturn` Left (PointNotSupported point)
        it "refuses a point of a provider that holds none, unasked" $
            recorded $ \p -> do
                (traced, asked) <- tracing p
                acquireAt traced point (const (pure ()))
                    `shouldReturn` Left (PointNotSupported point)
                asked >>= \requests ->
                    map askedOperation requests
                        `shouldBe` [O.OperationProfile]
        it "refuses as any acquisition does when the point's probe is" $
            recorded $ \p -> do
                live <- newIORef True
                let probing refusal =
                        (holding held live p)
                            { providerProtocolParameters = \_ ->
                                pure (Left refusal)
                            }
                    refused refusal =
                        acquireAt
                            (probing refusal)
                            point
                            (const (pure ()))
                refused
                    ( O.RefuseWrongNetwork
                        ( O.WrongNetworkRefusal
                            (O.Network 1)
                            (O.Network 2)
                        )
                    )
                    `shouldReturn` Left
                        (WrongNetwork (Network 2) (Network 1))
                -- the profile's refusal reads the same way
                let unavailable =
                        O.RefuseUnavailablePoint
                            ( O.UnavailablePointRefusal
                                (O.Network 1)
                                held
                            )
                acquireAt
                    p
                        { providerProfile =
                            const (pure (Left unavailable))
                        }
                    point
                    (const (pure ()))
                    `shouldReturn` Left (PointNotSupported point)
                mapM_
                    ( \(refusal, reason) ->
                        refused refusal >>= \case
                            Left (AcquisitionReadFailure failure) ->
                                namesAll [reason] (Left failure)
                            other -> fail (show other)
                    )
                    [
                        ( O.RefuseNotCovered
                            ( O.NotCoveredRefusal
                                O.OperationProtocolParameters
                            )
                        , "OperationProtocolParameters"
                        )
                    ,
                        ( O.RefuseUnavailable
                            ( O.UnavailableRefusal
                                "the archive is rebuilding"
                            )
                        , "the archive is rebuilding"
                        )
                    ]
        it "refuses the genesis point, which names no block" $
            recorded $ \p -> do
                live <- newIORef True
                acquireAt (holding held live p) Genesis (const (pure ()))
                    `shouldReturn` Left (PointNotSupported Genesis)
        it "refuses an answer stated at another point, by name" $
            recorded $ \p -> do
                live <- newIORef True
                let other =
                        O.ChainPoint
                            (slot + 1)
                            (O.BlockHash (BS.replicate 32 0x70))
                    misstated =
                        restating
                            (O.AtPoint other)
                            (holding held live p)
                result <- acquireAt misstated point $ \session ->
                    answered' (outputs session (HoldingAsset registryToken))
                        >>= namesAll
                            [ Text.pack (show slot)
                            , Text.pack (show (slot + 1))
                            ]
                either (fail . show) pure result
        it "turns a view that expired into the released session" $
            recorded $ \p -> do
                live <- newIORef True
                [(reference, _)] <- entries "outputs-input-9c82.json"
                result <-
                    acquireAt (holding held live p) point $ \session -> do
                        _ <- fact (outputs session (AtTxIn reference))
                        writeIORef live False
                        let expired =
                                Left
                                    (ReleasedSession (sessionId session))
                        answered' (outputs session (AtTxIn reference))
                            >>= (`shouldBe` expired)
                        answered' (protocolParameters session)
                            >>= (`shouldBe` expired)
                        answered' (scriptRegistered session scriptA93d)
                            >>= (`shouldBe` expired)
                        answered' (mintRecord session mintedAsset)
                            >>= (`shouldBe` expired)
                        answered' (inclusion session [txIdOf reference])
                            >>= (`shouldBe` expired)
                        answered' (referencedOutputs session (reference :| []))
                            >>= (`shouldBe` expired)
                either (fail . show) pure result

    describe "an output that does not hold what was asked" $
        it "is refused naming the output" $
            recorded $ \p -> do
                -- every asset query is answered with the registry token's
                let swapped =
                        p
                            { providerOutputs =
                                \(O.OutputsRequest n at _) ->
                                    providerOutputs
                                        p
                                        (O.OutputsRequest n at registryQuery)
                            }
                    registryQuery =
                        O.QueryAsset
                            ( O.Asset
                                ( O.PolicyId
                                    (unhex "8ac9562f5fb6be9b9b913ae2ad2cc1d9e038f7f7039256f1ac9f7a62")
                                )
                                ( O.AssetName
                                    ( unhex
                                        "bb41081f54d9c2cad883dbefe690affb0db49cff800e7574822fd1f57d76e778"
                                    )
                                )
                            )
                [(reference, _)] <-
                    withSession p $ \session ->
                        fact (outputs session (HoldingAsset registryToken))
                withSession swapped $ \session ->
                    answered' (outputs session (HoldingAsset mintedAsset))
                        >>= namesAll
                            [ "without the requested asset"
                            , writtenReference reference
                            ]

    describe "a refusal" $ do
        let refusals =
                [
                    ( O.RefuseWrongNetwork
                        ( O.WrongNetworkRefusal
                            (O.Network 1)
                            (O.Network 2)
                        )
                    , ["1", "2"]
                    )
                ,
                    ( O.RefuseNotCovered
                        (O.NotCoveredRefusal O.OperationOutputs)
                    , ["OperationOutputs"]
                    )
                ,
                    ( O.RefuseUnavailable
                        (O.UnavailableRefusal "the archive is rebuilding")
                    , ["the archive is rebuilding"]
                    )
                ]
        it "inside a session keeps its reason and is never empty" $
            recorded $ \p ->
                mapM_
                    ( \(refusal, words') ->
                        withSession (refusing refusal p) $ \session -> do
                            answered' (outputs session (HoldingAsset registryToken))
                                >>= namesAll words'
                            answered' (protocolParameters session)
                                >>= namesAll words'
                            answered' (tipObservation session)
                                >>= namesAll words'
                            -- a refusal of another network states which one
                            -- the provider serves: that read answers it
                            case refusal of
                                O.RefuseWrongNetwork{} ->
                                    fact (servedNetwork session)
                                        `shouldReturn` Network 2
                                _ ->
                                    answered' (servedNetwork session)
                                        >>= namesAll words'
                            answered' (scriptRegistered session scriptA93d)
                                >>= namesAll words'
                            answered' (mintRecord session mintedAsset)
                                >>= namesAll words'
                    )
                    refusals
        it "at acquisition keeps its reason" $
            recorded $ \p -> do
                let refusedProfile refusal =
                        p
                            { providerProfile =
                                const (pure (Left refusal))
                            }
                    acquired refusal =
                        withAdapter (refusedProfile refusal) $ \provider ->
                            acquire
                                provider
                                (Latest network)
                                (const (pure ()))
                acquired
                    ( O.RefuseWrongNetwork
                        ( O.WrongNetworkRefusal
                            (O.Network 1)
                            (O.Network 2)
                        )
                    )
                    `shouldReturn` Left
                        (WrongNetwork (Network 2) (Network 1))
                mapM_
                    ( \(refusal, words') ->
                        acquired refusal >>= \case
                            Left (AcquisitionReadFailure failure) ->
                                namesAll words' (Left failure)
                            other -> fail (show other)
                    )
                    (drop 1 refusals)
        it "refuses another network before asking anything" $
            recorded $ \p -> do
                (traced, asked) <- tracing p
                withAdapter traced $ \provider ->
                    acquire
                        provider
                        (Latest otherNetwork)
                        (const (pure ()))
                        `shouldReturn` Left
                            (WrongNetwork network otherNetwork)
                asked `shouldReturn` []

    describe "the token path of a session" $ do
        let answered checkpoints session =
                tokenPath session registryToken checkpoints
                    >>= either (fail . show) pure
            fields found =
                (pathEnd found, map stepFields (pathSteps found))
        it "is the recorded walk, every field of every step" $ do
            path <- expectedPath
            recorded $ \p ->
                withSession p $ \session -> do
                    found <- answered [] session
                    fields found
                        `shouldBe` ( MintReached
                                   , map (recordedStep recordings) path
                                   )
        it "stops at a checkpoint on the path" $ do
            path <- expectedPath
            case reverse path of
                latest : previous : _ -> recorded $ \p ->
                    withSession p $ \session -> do
                        let checkpoint = movedCreated previous
                        found <- answered [checkpoint] session
                        fields found
                            `shouldBe` ( CheckpointMet checkpoint
                                       , [recordedStep recordings latest]
                                       )
                _ -> fail "the expected path has fewer than two steps"
        it "reads the live output at the session's point" $
            recorded $ \p -> do
                live <- newIORef True
                let held =
                        O.ChainPoint
                            133795571
                            (O.BlockHash (BS.replicate 32 0x69))
                    point =
                        At (SlotNo 133795571) (BS.replicate 32 0x69)
                (traced, asked) <- tracing (holding held live p)
                withAdapter traced $ \provider -> do
                    result <-
                        acquire provider (AtPoint network point) $
                            \session ->
                                tokenPath session registryToken []
                                    >>= either (fail . show) (const (pure ()))
                    either (fail . show) pure result
                requests <- asked
                [ at
                  | Asked O.OperationOutputs (Just at) <- requests
                  ]
                    `shouldBe` [O.AtPoint held]
        it "is refused once the session is released" $
            recorded $ \p -> do
                session <- withSession p pure
                found <- tokenPath session registryToken []
                void found
                    `shouldBe` Left
                        ( HistoryReadFailure
                            (ReleasedSession (sessionId session))
                        )

    describe "the record of provider operations" $ do
        let observed provider use = do
                seen <- newIORef []
                let note identity operation =
                        modifyIORef' seen ((identity, operation) :)
                    adapted = observedAdapter note provider
                result <- use adapted
                operations <- reverse <$> readIORef seen
                pure (result, operations)
            summary operation =
                ( operationName operation
                , operationOutcome operation
                , operationEntries operation
                )
            named name =
                filter ((== name) . operationName . snd)
        it "has one entry per operation, with its answered entries" $
            recorded $ \p -> do
                (identity, operations) <- observed p $ \adapted ->
                    acquire
                        adapted
                        (Latest network)
                        ( \session -> do
                            void (outputs session (HoldingAsset registryToken))
                            void (tipObservation session)
                            pure (sessionId session)
                        )
                        >>= either (fail . show) pure
                map (summary . snd) (named "outputs" operations)
                    `shouldBe` [("outputs", OperationAnswered, Just 1)]
                map (summary . snd) (named "tip" operations)
                    `shouldBe` [("tip", OperationAnswered, Nothing)]
                map fst operations
                    `shouldSatisfy` all (== identity)
                map (operationRequest . snd) (named "outputs" operations)
                    `shouldSatisfy` all (Text.isPrefixOf "asset ")
        it "names the refusal of an operation" $
            recorded $ \p -> do
                let refusal =
                        O.RefuseUnavailable
                            (O.UnavailableRefusal "the archive is rebuilding")
                ((), operations) <-
                    observed (refusing refusal p) $ \adapted ->
                        acquire
                            adapted
                            (Latest network)
                            (void . tipObservation)
                            >>= either (fail . show) pure
                map (summary . snd) (named "tip" operations)
                    `shouldBe` [
                                   ( "tip"
                                   , OperationRefused "unavailable"
                                   , Nothing
                                   )
                               ]
        it "records an operation that threw and lets it throw" $
            recorded $ \p -> do
                let failing =
                        p{providerTip = \_ -> ioError (userError "cut off")}
                (thrown, operations) <- observed failing $ \adapted ->
                    try @IOException $
                        acquire adapted (Latest network) $ \session ->
                            void (tipObservation session)
                void thrown `shouldSatisfy` isLeft
                map (summary . snd) (named "tip" operations)
                    `shouldBe` [
                                   ( "tip"
                                   , OperationFailed "IOException"
                                   , Nothing
                                   )
                               ]
        it "has one entry for every call of an acquisition, in order" $
            recorded $ \p -> do
                (counting, asked) <- tracing p
                (identity, operations) <- observed counting $ \adapted ->
                    acquire
                        adapted
                        (Latest network)
                        ( \session -> do
                            void (outputs session (HoldingAsset registryToken))
                            void (protocolParameters session)
                            void (tipObservation session)
                            void (tipObservation session)
                            void (mintRecord session mintedAsset)
                            pure (sessionId session)
                        )
                        >>= either (fail . show) pure
                calls <- map (recordName . askedOperation) <$> asked
                map (operationName . snd) operations `shouldBe` calls
                map fst operations `shouldSatisfy` all (== identity)
                calls
                    `shouldSatisfy` isSubsequenceOf
                        [ "profile"
                        , "outputs"
                        , "protocol-parameters"
                        , "tip"
                        , "tip"
                        , "mint-record"
                        ]
        it "has one entry for every call of a walk, in order" $
            recorded $ \p -> do
                (counting, asked) <- tracing p
                (identity, operations) <- observed counting $ \adapted ->
                    acquire
                        adapted
                        (Latest network)
                        ( \session -> do
                            tokenPath session registryToken []
                                >>= either (fail . show) (const (pure ()))
                            pure (sessionId session)
                        )
                        >>= either (fail . show) pure
                calls <- map (recordName . askedOperation) <$> asked
                map (operationName . snd) operations `shouldBe` calls
                map fst operations `shouldSatisfy` all (== identity)
                length (filter (== "transactions") calls)
                    `shouldSatisfy` (> 1)

    describe "a session after its scope" $
        it "refuses every read as released" $
            recorded $ \p -> do
                session <- withSession p pure
                let released =
                        Left (ReleasedSession (sessionId session))
                answered' (outputs session (HoldingAsset registryToken))
                    >>= (`shouldBe` released)
                answered' (protocolParameters session)
                    >>= (`shouldBe` released)
                answered' (networkTime session)
                    >>= (`shouldBe` released)
                answered' (tipObservation session)
                    >>= (`shouldBe` released)
                answered' (servedNetwork session)
                    >>= (`shouldBe` released)
                answered' (scriptRegistered session registeredScript)
                    >>= (`shouldBe` released)
                answered' (mintRecord session mintedAsset)
                    >>= (`shouldBe` released)
                answered' (inclusion session [])
                    >>= (`shouldBe` released)
                input <- entries "outputs-input-9c82.json"
                forM_ input $ \(reference, _) ->
                    answered'
                        (referencedOutputs session (reference :| []))
                        >>= (`shouldBe` released)
  where
    answered' action = void <$> action
    txIdOf (TxIn key _) = key
    dropping reference p =
        p
            { providerOutputs =
                fmap (fmap (without reference)) . providerOutputs p
            }
    without reference answer =
        answer
            { O.answerValue =
                [ e
                | e@(O.OutputEntry input _) <- O.answerValue answer
                , input /= lockInput reference
                ]
            }
    namesAll :: [Text] -> Either ReadFailure () -> IO ()
    namesAll words' = \case
        Left (BackendReadFailure reason) -> named reason
        -- the provider's words reach the caller and are never written
        Left failure@(ProviderUnavailable (WithheldText reason)) -> do
            named reason
            forM_ words' $ \w ->
                Text.pack (show failure)
                    `shouldNotSatisfy` Text.isInfixOf w
        other -> fail ("not a backend failure: " <> show other)
      where
        named reason =
            mapM_
                (\w -> reason `shouldSatisfy` Text.isInfixOf w)
                words'

-- | A read of each state capability.
stateReads :: Session w IO -> IO ()
stateReads session = do
    _ <- fact' (outputs session (HoldingAsset registryToken))
    _ <- fact' (protocolParameters session)
    _ <- fact' (scriptRegistered session registeredScript)
    _ <- fact' (mintRecord session mintedAsset)
    _ <-
        fact'
            ( inclusion
                session
                [ txIdHex
                    "c8c5be03023b828cffd1dc623b345c3e\
                    \f061f73b0d7ddb1b8b4d924d2a1c57a3"
                , txIdHex (Text.replicate 64 "0")
                ]
            )
    pure ()
  where
    fact' action = action >>= either (fail . show) (pure . value)

recordedParameters :: IO (PParams ConwayEra)
recordedParameters = do
    bytes <-
        BS.readFile
            ( fixtureDirectory
                </> "cli_protocol_params-b777448425778d13.json"
            )
    either fail pure $ do
        document <- Aeson.eitherDecodeStrict' bytes
        body <- parseEither (Aeson.withObject "recording" pick) document
        Aeson.eitherDecodeStrict' (TE.encodeUtf8 body)
  where
    pick o =
        o Aeson..: "answer" >>= Aeson.withObject "answer" (Aeson..: "body")

numberAt :: (Num n) => Text -> Value -> n
numberAt key = \case
    Object o
        | Just (Number n) <- KM.lookup (Key.fromText key) o ->
            fromInteger (round n)
    other -> error (Text.unpack key <> " missing in " <> show other)

boolAt :: Text -> Value -> Bool
boolAt key = \case
    Object o
        | Just (Bool b) <- KM.lookup (Key.fromText key) o -> b
    other -> error (Text.unpack key <> " missing in " <> show other)

arrayAt :: Text -> Value -> [Value]
arrayAt key = \case
    Object o
        | Just v <- KM.lookup (Key.fromText key) o -> arrayOf v
    other -> error (Text.unpack key <> " missing in " <> show other)

arrayOf :: Value -> [Value]
arrayOf = \case
    Array v -> V.toList v
    other -> error ("not a list: " <> show other)

-- the name a record gives each operation a provider is asked for
recordName :: O.OperationName -> Text
recordName = \case
    O.OperationOutputs -> "outputs"
    O.OperationProtocolParameters -> "protocol-parameters"
    O.OperationTip -> "tip"
    O.OperationNetworkTime -> "network-time"
    O.OperationServedNetwork -> "served-network"
    O.OperationScriptRegistered -> "script-registered"
    O.OperationMintRecord -> "mint-record"
    O.OperationHistory -> "history"
    O.OperationInclusion -> "inclusion"
    O.OperationTransactions -> "transactions"
    O.OperationLineage -> "lineage"
    O.OperationProfile -> "profile"
    O.OperationPoints -> "points"

-- an output reference as a refusal writes it
writtenReference :: TxIn -> Text
writtenReference (TxIn (TxId key) (TxIx index)) =
    TE.decodeUtf8 (B16.encode (hashToBytes (extractHash key)))
        <> "#"
        <> Text.pack (show index)
