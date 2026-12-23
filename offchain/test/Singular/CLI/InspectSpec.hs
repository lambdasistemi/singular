{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.InspectSpec
Description : A reader asks the packaged command for a key without a signer
License     : Apache-2.0

The provider supplies ledger observations, not reader conclusions. These are
command-boundary fixtures, not evidence of a connected ledger lifecycle.
-}
module Singular.CLI.InspectSpec (spec) where

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Alonzo.Scripts (AsIx (..))
import Cardano.Ledger.Alonzo.TxWits (Redeemers (..))
import Cardano.Ledger.Api.Scripts.Data
    ( Data (..)
    , Datum (..)
    , binaryDataToData
    )
import Cardano.Ledger.Api.Tx (mkBasicTx, txIdTx, witsTxL)
import Cardano.Ledger.Api.Tx.Body
    ( feeTxBodyL
    , inputsTxBodyL
    , mintTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out
    ( TxOut
    , addrTxOutL
    , datumTxOutL
    , mkBasicTxOut
    , valueTxOutL
    )
import Cardano.Ledger.Api.Tx.Wits (rdmrsTxWitsL)
import Cardano.Ledger.BaseTypes (Network (Testnet), TxIx (..))
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Conway.Scripts (ConwayPlutusPurpose (..))
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value
    ( AssetName
    , MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.Plutus.ExUnits (ExUnits (..))
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Tx.Ledger (ConwayTx)
import Control.Monad (forM_)
import Control.Tracer (Tracer)
import Data.Aeson
    ( Value (..)
    , decodeStrict'
    , eitherDecodeStrict'
    , encode
    , object
    , toJSON
    , (.=)
    )
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as LBS
import Data.Foldable (toList)
import Data.IORef
    ( IORef
    , modifyIORef'
    , newIORef
    , readIORef
    , writeIORef
    )
import Data.List (nub)
import Data.List.NonEmpty qualified as NE
import Data.Map.Strict qualified as Map
import Data.Maybe (fromJust)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Version (versionBranch)
import Lens.Micro ((&), (.~), (^.))
import PlutusCore.Data qualified as PLC
import Singular.CLI.Command (parseCommand)
import Singular.CLI.CommandRunSpec
    ( capabilities
    , captured
    , envOf
    , evidenceOf
    , shouldCarryEvidence
    , withRig
    )
import Singular.CLI.Packaged (neutralPackaged)
import Singular.CLI.Root (runPackagedVia)
import Singular.CLI.Session (Env (..), serviceEnv)
import Singular.CLI.Trace (Trace)
import Singular.CLI.Version (releaseTag)
import Singular.Provider.Lockness (locknessLedgerProvider)
import Singular.Registry.Address (renderRegistryAddress)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.ContractTable
    ( ApplicationIdentity (..)
    , ContractTable
    , Contracts (..)
    , Installed (..)
    , Serving (..)
    , applicationRows
    , contractsOf
    , loadContractTable
    , releaseUrl
    , servingLines
    , servingOf
    , tableRows
    )
import Singular.Registry.Deployment (parseOutRef, renderOutRef)
import Singular.Registry.Evidence
    ( Evidenced (..)
    , SessionBinding (..)
    )
import Singular.Registry.LedgerProvider qualified as LP
import Singular.Registry.LocknessKoios (locknessKoios)
import Singular.Registry.NetworkTimeSpec (loadNetworkFixture)
import Singular.Registry.Private.Codec qualified as Codec
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.SessionEvidence (FactRecord (..))
import Singular.Registry.StubSession (stubSession)
import Singular.Registry.TimeSource (TimeSource (..))
import Singular.Registry.TrieState
    ( RegistryIdentity (..)
    , StatePolicyId (..)
    )
import Singular.Registry.TxBuilder.BookingFixture (payer)
import Singular.Registry.TxBuilder.Internal (emptyRoot, mkInlineDatum)
import Singular.State.Lineage (registryAsset)
import Singular.State.Preimage
    ( activeTokenName
    , configurationTokenName
    , locatorTokenName
    , stateTokenName
    )
import Singular.State.Records
    ( genesisRedeemer
    , locatorDatum
    , stateDatum
    )
import Singular.Testing.FakeService
    ( Seen (..)
    , respond
    , respondPage
    , withFakeService
    )
import System.Exit (ExitCode (..))
import Test.Hspec

import Paths_singular_registry (version)

spec :: Spec
spec = describe "inspect a registry key without a signer" $ do
    it
        "describes machine output, query work and exit statuses in the command's own help"
        $ withReader
        $ \_ provider _ _ -> do
            (code, out, _) <-
                captured
                    ( runPackagedVia
                        provider
                        neutralPackaged
                        (pure Nothing)
                        ["registry", "inspect", "--help"]
                        []
                    )
            code `shouldBe` ExitSuccess
            BC.unpack out `shouldContain` "--json"
            BC.unpack out `shouldContain` "--query-work"
    it
        "runs the neutral reader and prints its active datum and published application as JSON"
        $ withReader
        $ \line provider identity seen -> do
            parseCommand (line <> ["--json"])
                `shouldSatisfy` either (const False) (const True)
            (code, out, _) <-
                captured
                    ( runPackagedVia
                        provider
                        neutralPackaged
                        (pure Nothing)
                        (line <> ["--json"])
                        []
                    )
            code `shouldBe` ExitSuccess
            document <- either fail pure (eitherDecodeStrict' out)
            field "answer" document `shouldBe` Just (String "active")
            field "application" document `shouldBe` Just (toJSON identity)
            field "datum" document `shouldBe` Just (object ["int" .= (7 :: Int)])
            readIORef seen `shouldReturn` ["network", "asset"]
    it "prints a readable answer by default" $
        withReader $ \line provider _ _ -> do
            (code, out, _) <-
                captured
                    (runPackagedVia provider neutralPackaged (pure Nothing) line [])
            code `shouldBe` ExitSuccess
            BC.unpack out `shouldContain` "active"
            BC.unpack out `shouldContain` "Application policy:"
            BC.unpack out `shouldContain` "Datum:"
            (eitherDecodeStrict' out :: Either String Value)
                `shouldSatisfy` either (const True) (const False)
    it
        "reports per-read work and totals from multiple provider trace pages, excluding other sessions"
        $ withReader
        $ \line provider _ _ -> do
            (code, out, _) <-
                captured
                    ( runPackagedVia
                        provider
                        neutralPackaged
                        (pure Nothing)
                        (line <> ["--json", "--query-work"])
                        []
                    )
            code `shouldBe` ExitSuccess
            document <- either fail pure (eitherDecodeStrict' out)
            field "queryWork" document
                `shouldBe` Just
                    ( object
                        [ "reads" .= object ["network" .= work 1 1, "asset" .= work 2 3]
                        , "total" .= work 3 4
                        ]
                    )
    it
        "returns an unavailable answer rather than a parse refusal when a provider read fails"
        $ withReader
        $ \line provider _ _ -> do
            let failed tracer =
                    (provider tracer)
                        { envReaderReads = \_ _ -> ioError (userError "provider disconnected")
                        }
            (code, out, _) <-
                captured
                    ( runPackagedVia
                        failed
                        neutralPackaged
                        (pure Nothing)
                        (line <> ["--json"])
                        []
                    )
            code `shouldBe` ExitFailure 1
            document <- either fail pure (eitherDecodeStrict' out)
            field "answer" document `shouldBe` Just (String "unavailable")
            field "reason" document
                `shouldSatisfy` maybe
                    False
                    (\v -> "provider disconnected" `T.isInfixOf` T.pack (show v))
    it
        "says no session was observed, as null and not as an empty list of facts, when the provider capabilities cannot be opened"
        $ withReader
        $ \line provider _ _ -> do
            let failed tracer =
                    (provider tracer)
                        { envReaderReads = \_ _ -> ioError (userError "provider disconnected")
                        }
            (_, out, _) <-
                captured
                    ( runPackagedVia
                        failed
                        neutralPackaged
                        (pure Nothing)
                        (line <> ["--json"])
                        []
                    )
            document <- either fail pure (eitherDecodeStrict' out)
            field "answer" document `shouldBe` Just (String "unavailable")
            field "sessionEvidence" document `shouldBe` Just Null
    it
        "says no session was observed, as null, when the provider recorded no fact"
        $ withReader
        $ \line provider _ _ -> do
            (_, out, _) <-
                captured
                    ( runPackagedVia
                        provider
                        neutralPackaged
                        (pure Nothing)
                        (line <> ["--json"])
                        []
                    )
            document <- either fail pure (eitherDecodeStrict' out)
            field "answer" document `shouldBe` Just (String "active")
            field "sessionEvidence" document `shouldBe` Just Null
    forM_ ["--signing-key", "--signing-key-vault", "--wallet-address"] $ \flag ->
        it ("refuses the signer setting " <> flag <> " before reading it") $
            withReader $ \line _ _ _ ->
                parseCommand (line <> [flag, "unread-file"])
                    `shouldSatisfy` either (const True) (const False)
    it "knows the release it belongs to as the package's own tag" $
        releaseTag
            `shouldBe` ( "v"
                            <> T.intercalate
                                "."
                                (map (T.pack . show) (take 3 (versionBranch version)))
                       )
    it
        "names the release that serves a registry of an earlier contract, without reading the chain"
        $ withTable
        $ \table -> do
            let earlier = [(hash, tags) | (hash, tags) <- tableRows table, not (null tags)]
            length earlier `shouldSatisfy` (> 1)
            forM_ earlier $ \(hash, tags) -> do
                let said = servingLines (ServedByEarlier (NE.fromList tags))
                (code, out, asked) <- inspectPolicy True hash
                code `shouldBe` ExitFailure 2
                asked `shouldBe` ["network"]
                document <- either fail pure (eitherDecodeStrict' out)
                field "answer" document `shouldBe` Just (String "refused")
                field "refusal" document
                    `shouldBe` Just (String "unknown-state-policy")
                field "guidance" document `shouldBe` Just (toJSON said)
                (_, printed, _) <- inspectPolicy False hash
                forM_ said $ \line' ->
                    BC.unpack printed `shouldContain` T.unpack line'
                servingOf table (Installed releaseTag []) hash
                    `shouldBe` ServedByEarlier (NE.fromList tags)
                said `shouldSatisfy` any (T.isInfixOf (releaseUrl (last tags)))
    it
        "says no release is known, and names none, for contracts no row holds"
        $ withTable
        $ \table -> do
            let unknown =
                    [ hash
                    | byte <- [0 .. 255]
                    , let hash = BS.replicate 28 byte
                    , contractsOf table hash == NoKnownRelease
                    ]
            unknown `shouldSatisfy` (not . null)
            forM_ (take 3 unknown) $ \hash -> do
                (code, out, asked) <- inspectPolicy True hash
                code `shouldBe` ExitFailure 2
                asked `shouldBe` ["network"]
                document <- either fail pure (eitherDecodeStrict' out)
                field "refusal" document
                    `shouldBe` Just (String "unknown-state-policy")
                field "guidance" document
                    `shouldBe` Just (toJSON (servingLines UnknownContract))
                BC.unpack out `shouldNotContain` "releases/tag"
    it "adds no guidance for a registry the installed release serves" $
        withReader $ \line provider _ _ -> do
            (code, out, _) <-
                captured
                    ( runPackagedVia
                        provider
                        neutralPackaged
                        (pure Nothing)
                        (line <> ["--json"])
                        []
                    )
            code `shouldBe` ExitSuccess
            document <- either fail pure (eitherDecodeStrict' out)
            field "guidance" document `shouldBe` Nothing
    describe "inspect over the provider on a loopback service" $ do
        let journey = journeyServing (\held -> producing [held])
            journeyServing cborOf rowsOf = withReaderHolding $ \line provider identity _ (_, holding) -> do
                (manifest, genesis, eras, _) <- loadNetworkFixture "devnet"
                let source = TimeSource manifest genesis eras
                    producer = producing [holding]
                    genuine = (TxIn (txIdTx producer) (TxIx 0), holding)
                    scene seen _ = case seenPath seen of
                        "/genesis" ->
                            respond
                                200
                                []
                                (LBS.toStrict (encode [object ["networkmagic" .= (42 :: Int)]]))
                        "/asset_utxos" -> respondPage (rowsOf genuine) 0 20
                        "/tx_cbor" ->
                            respond
                                200
                                []
                                (transactionAnswer (txIdTx producer) (cborOf holding))
                        _ -> respond 404 [] "none"
                withFakeService scene $ \url _ -> do
                    backend <-
                        locknessKoios
                            ( ProviderSettings
                                (fromJust (providerAddress (T.unpack url)))
                                42
                                Nothing
                                Nothing
                            )
                    (served, submitter) <- either (fail . T.unpack) pure backend
                    let adapted =
                            locknessLedgerProvider
                                (LP.Network 42)
                                (pure (Right source))
                                served
                                submitter
                        overService tracer =
                            let env = provider tracer
                            in  env
                                    { envReaderReads = \t k ->
                                        envReaderReads env t $ \caps ->
                                            k caps{capReads = (LP.Network 42, adapted)}
                                    }
                    (code, out, _) <-
                        captured
                            ( runPackagedVia
                                overService
                                neutralPackaged
                                (pure Nothing)
                                (line <> ["--json"])
                                []
                            )
                    document <- either fail pure (eitherDecodeStrict' out)
                    pure (code, document, identity)
        it
            "identifies a genuine active holding served over HTTP, as the control for the refusals below"
            $ do
                (code, document, identity) <- journey (\held -> [servedRow held])
                code `shouldBe` ExitSuccess
                field "answer" document `shouldBe` Just (String "active")
                field "application" document `shouldBe` Just (toJSON identity)
                field "datum" document `shouldBe` Just (object ["int" .= (7 :: Int)])
        it
            "does not identify the registry when the service holds no output for the token"
            $ do
                (code, document, _) <- journey (const [])
                code `shouldNotBe` ExitSuccess
                field "answer" document `shouldNotBe` Just (String "active")
        forM_
            [ ("-1", "a negative quantity")
            , (T.pack (show (2 ^ (64 :: Int) :: Integer)), "a quantity of 2^64")
            ]
            $ \(quantity, what) ->
                it
                    ( "reads the holding from its producing transaction when the row carries "
                        <> what
                    )
                    $ do
                        (code, document, identity) <-
                            journey (\held -> [withQuantity quantity (servedRow held)])
                        code `shouldBe` ExitSuccess
                        field "answer" document `shouldBe` Just (String "active")
                        field "application" document `shouldBe` Just (toJSON identity)
                        field "datum" document `shouldBe` Just (object ["int" .= (7 :: Int)])
        it
            "answers unavailable when the service returns another transaction for the holding"
            $ do
                (code, document, _) <-
                    journeyServing
                        (\held -> producing [held, held])
                        (\held -> [servedRow held])
                code `shouldBe` ExitFailure 1
                field "answer" document `shouldBe` Just (String "unavailable")
                field "reason" document
                    `shouldBe` Just (String "ProviderUnavailable <not published>")
    describe
        "inspect over the ordinary provider environment, reading the active token and then the state token"
        $ do
            let run rowsOf = withCreated $ \created ->
                    (,) created <$> inspectOverService created (rowsOf created)
                askedNames served =
                    [ name
                    | seen <- served
                    , seenPath seen == "/asset_utxos"
                    , (_, name) <- askedAssets seen
                    ]
                callsOf name document = do
                    Object measured <- field "queryWork" document
                    Object reads' <- KM.lookup "reads" measured
                    Object counts <- KM.lookup name reads'
                    KM.lookup "calls" counts
                reasonOf document = case field "reason" document of
                    Just (String why) -> why
                    other -> T.pack ("no reason: " <> show other)
                -- The fact the session recorded for the lookup of one token
                lookupsOf name facts =
                    [ fact
                    | fact <- facts
                    , "HoldingAsset" `T.isPrefixOf` factQuery fact
                    , Codec.assetNameHex name `T.isInfixOf` factQuery fact
                    ]
                -- Every fact of the one acquisition: its session, unbound
                sessionOf facts = do
                    map factBinding facts `shouldBe` map (const Unbound) facts
                    map factNetwork facts `shouldBe` map (const (LP.Network 42)) facts
                    length (nub (map factSession facts)) `shouldBe` 1
            it
                "identifies a genuine state output, asking the service for the active token and then, separately, for the state token"
                $ do
                    (created, Inspected code document served facts _) <-
                        run (\created -> [servedRow (createdState created)])
                    code `shouldBe` ExitSuccess
                    field "answer" document `shouldBe` Just (String "never-registered")
                    field "stateOutput" document
                        `shouldBe` Just (String (renderOutRef (fst (createdState created))))
                    field "root" document
                        `shouldBe` Just (String (TE.decodeUtf8 (B16.encode emptyRoot)))
                    askedNames served
                        `shouldBe` map
                            Codec.assetNameHex
                            [ createdActive created
                            , createdLocatorName created
                            , createdConfigurationName created
                            , createdStateName created
                            , -- the walk of the token's path asks its output again
                              createdStateName created
                            ]
                    callsOf "outputs" document `shouldBe` Just (toJSON (5 :: Int))
                    callsOf "transactions" document `shouldSatisfy` (/= Nothing)
                    sessionOf facts
                    case ( lookupsOf (createdActive created) facts
                         , lookupsOf (createdLocatorName created) facts
                         , lookupsOf (createdConfigurationName created) facts
                         , lookupsOf (createdStateName created) facts
                         ) of
                        ([active], [locator], [configuration], [state]) -> do
                            map factVerdict [active, locator, configuration, state]
                                `shouldBe` replicate 4 "Unverified"
                            map factReason [active, locator, configuration, state]
                                `shouldBe` replicate 4 (Just "NoVerifierConfigured")
                            factValue active `shouldBe` toJSON ([] :: [Value])
                            T.pack (show (factValue state))
                                `shouldSatisfy` T.isInfixOf
                                    (Codec.txIdHex (let TxIn key _ = fst (createdState created) in key))
                        other -> expectationFailure ("not one fact per token: " <> show other)
            it
                "answers that the state output was not found, after asking for both tokens, when the service holds none"
                $ do
                    (created, Inspected code document served facts _) <- run (const [])
                    code `shouldBe` ExitFailure 1
                    field "answer" document `shouldBe` Just (String "unavailable")
                    field "read" document `shouldBe` Just (String "state")
                    reasonOf document
                        `shouldBe` "the registry's state output was not found"
                    askedNames served
                        `shouldBe` map
                            Codec.assetNameHex
                            [ createdActive created
                            , createdLocatorName created
                            , createdConfigurationName created
                            , createdStateName created
                            ]
                    callsOf "outputs" document `shouldBe` Just (toJSON (4 :: Int))
                    callsOf "transactions" document `shouldBe` Nothing
                    sessionOf facts
                    case ( lookupsOf (createdActive created) facts
                         , lookupsOf (createdLocatorName created) facts
                         , lookupsOf (createdConfigurationName created) facts
                         , lookupsOf (createdStateName created) facts
                         ) of
                        ([active], [locator], [configuration], [state]) -> do
                            map factVerdict [active, locator, configuration, state]
                                `shouldBe` replicate 4 "Unverified"
                            map factValue [active, state]
                                `shouldBe` replicate 2 (toJSON ([] :: [Value]))
                        other -> expectationFailure ("not one fact per token: " <> show other)
            it
                "answers an unreadable state, not the genuine row, when a row of the same query does not hold the token"
                $ do
                    (created, Inspected code document _ _ _) <-
                        run
                            ( \created ->
                                [ servedRow (createdState created)
                                , servedRow (createdForeign created)
                                ]
                            )
                    code `shouldBe` ExitFailure 1
                    field "answer" document `shouldBe` Just (String "unavailable")
                    field "read" document `shouldBe` Just (String "state")
                    reasonOf document
                        `shouldSatisfy` T.isInfixOf
                            (renderOutRef (fst (createdForeign created)))
            it
                "answers a provider read failure naming the call and the output, not a missing state, when the state row does not hold the exact token"
                $ do
                    (created, Inspected code document _ facts _) <-
                        run (\created -> [servedRow (createdForeign created)])
                    code `shouldBe` ExitFailure 1
                    field "answer" document `shouldBe` Just (String "unavailable")
                    field "read" document `shouldBe` Just (String "state")
                    let why = reasonOf document
                    why `shouldSatisfy` T.isInfixOf "without the requested asset"
                    why
                        `shouldSatisfy` T.isInfixOf
                            (renderOutRef (fst (createdForeign created)))
                    why
                        `shouldNotBe` "the registry's state output was not found"
                    callsOf "transactions" document `shouldBe` Nothing
                    sessionOf facts
                    case ( lookupsOf (createdActive created) facts
                         , lookupsOf (createdLocatorName created) facts
                         , lookupsOf (createdConfigurationName created) facts
                         , lookupsOf (createdStateName created) facts
                         ) of
                        ([active], [_], [_], [state]) -> do
                            factVerdict active `shouldBe` "Unverified"
                            factVerdict state `shouldBe` "Refused"
                            factReason state `shouldBe` Nothing
                            let refusal = T.pack (show (factValue state))
                            forM_
                                [ "without the requested asset"
                                , T.pack (show (renderOutRef (fst (createdForeign created))))
                                ]
                                $ \named ->
                                    refusal `shouldSatisfy` T.isInfixOf (T.filter (/= '"') named)
                        other -> expectationFailure ("not one fact per token: " <> show other)
            forM_
                [
                    ( "a genuine state output"
                    , \created -> [servedRow (createdState created)]
                    )
                ,
                    ( "no state output"
                    , const []
                    )
                ,
                    ( "a state row that does not hold the exact token"
                    , \created -> [servedRow (createdForeign created)]
                    )
                ]
                $ \(outcome, rowsOf) ->
                    it
                        ( "carries in its document the session evidence its session recorded, for "
                            <> outcome
                        )
                        $ do
                            (_, Inspected _ document _ facts trace) <- run rowsOf
                            facts `shouldSatisfy` (not . null)
                            shouldCarryEvidence
                                (field "sessionEvidence" document)
                                (evidenceOf facts trace)
                            map factVerdict facts
                                `shouldSatisfy` all (`elem` ["Unverified", "Refused"])
            it
                "keeps the session evidence observed up to the refusal: the refused lookup is a Refused fact in the document"
                $ do
                    (_, Inspected _ document _ facts trace) <-
                        run (\created -> [servedRow (createdForeign created)])
                    "Refused" `elem` map factVerdict facts `shouldBe` True
                    shouldCarryEvidence
                        (field "sessionEvidence" document)
                        (evidenceOf facts trace)
            it
                "keeps every field the document had: the evidence is an added field"
                $ do
                    (_, Inspected _ document _ _ _) <-
                        run (\created -> [servedRow (createdState created)])
                    forM_
                        [ "answer"
                        , "application"
                        , "command"
                        , "keyHex"
                        , "provider"
                        , "queryWork"
                        , "registry"
                        , "root"
                        , "stateOutput"
                        ]
                        $ \key -> field key document `shouldSatisfy` (/= Nothing)
            it
                "keeps the evidence observed when the command's read ends in an exception"
                $ do
                    (_, Inspected code document _ facts trace) <-
                        withCreated $ \created ->
                            (,) created
                                <$> inspectAfter
                                    (ioError (userError "the read was cut off"))
                                    42
                                    created
                                    [servedRow (createdState created)]
                    code `shouldBe` ExitFailure 1
                    field "answer" document `shouldBe` Just (String "unavailable")
                    facts `shouldSatisfy` (not . null)
                    shouldCarryEvidence
                        (field "sessionEvidence" document)
                        (evidenceOf facts trace)
            it
                "keeps the evidence of the session that was acquired and refused, when the service serves another network"
                $ do
                    (_, Inspected code document _ facts trace) <-
                        withCreated $ \created ->
                            (,) created <$> inspectOver 1 created []
                    code `shouldNotBe` ExitSuccess
                    facts `shouldSatisfy` (not . null)
                    shouldCarryEvidence
                        (field "sessionEvidence" document)
                        (evidenceOf facts trace)
  where
    field key (Object o) = KM.lookup key o
    field _ _ = Nothing
    work calls rows =
        object
            [ "calls" .= (calls :: Int)
            , "rows" .= (rows :: Int)
            ]

withTable :: (ContractTable -> IO a) -> IO a
withTable use = loadContractTable >>= either (fail . T.unpack) use

{- | Inspect a registry of this state policy over a provider that serves only
its network: the reader refuses before it reads any output. The names of the
provider's reads are returned beside the output.
-}
inspectPolicy
    :: Bool -> BS.ByteString -> IO (ExitCode, BS.ByteString, [Text])
inspectPolicy json policy = withRig $ \rig -> do
    reference <-
        either fail pure (parseOutRef (T.replicate 64 "a" <> "#0"))
    let registry =
            RegistryIdentity
                (StatePolicyId policy)
                (stateTokenName reference (BS.replicate 28 0x11))
    asset <-
        maybe
            (fail "registry asset is malformed")
            pure
            (registryAsset registry)
    address <-
        maybe
            (fail "registry address cannot be rendered")
            pure
            (renderRegistryAddress 42 asset)
    seen <- newIORef []
    let note label action = modifyIORef' seen (<> [label]) >> action
        session =
            stubSession
                { LP.servedNetwork =
                    note "network" (pure (Right (Evidenced (LP.Network 42) Nothing)))
                , LP.outputs = \_ -> note "outputs" (fail "inspect asked for outputs")
                }
        provider _ =
            (envOf rig)
                { envReads = \_ _ -> fail "inspect opened builder startup"
                , envReaderReads = \_ k ->
                    k
                        ( (capabilities rig)
                            { capReads =
                                ( LP.Network 42
                                , LP.LedgerProvider
                                    { LP.acquire = \_ action -> Right <$> action session
                                    , LP.submitTx = \_ _ -> fail "inspect submitted a transaction"
                                    }
                                )
                            }
                        )
                }
        line =
            [ "registry"
            , "inspect"
            , "--registry"
            , T.unpack address
            , "--koios-url"
            , "http://fixture.invalid"
            , "--network-magic"
            , "42"
            , "--key"
            , "my-key"
            ]
                <> ["--json" | json]
    (code, out, _) <-
        captured
            (runPackagedVia provider neutralPackaged (pure Nothing) line [])
    asked <- readIORef seen
    pure (code, out, asked)

withReader
    :: ( [String]
         -> (Tracer IO Trace -> Env)
         -> ApplicationIdentity
         -> IORef [Text]
         -> IO a
       )
    -> IO a
withReader use =
    withReaderHolding
        (\line provider identity seen _ -> use line provider identity seen)

-- | 'withReader' that also hands over the active holding its provider serves.
withReaderHolding
    :: ( [String]
         -> (Tracer IO Trace -> Env)
         -> ApplicationIdentity
         -> IORef [Text]
         -> (TxIn, TxOut ConwayEra)
         -> IO a
       )
    -> IO a
withReaderHolding use = withRig $ \rig -> do
    table <- loadContractTable >>= either (fail . T.unpack) pure
    identity <- case applicationRows table of
        one : _ -> pure one
        [] -> fail "packaged release table has no application"
    reference <-
        either fail pure (parseOutRef (T.replicate 64 "a" <> "#0"))
    let registry =
            RegistryIdentity
                (StatePolicyId (appliedStatePolicy identity))
                (stateTokenName reference (applicationPolicy identity))
    asset <-
        maybe
            (fail "registry asset is malformed")
            pure
            (registryAsset registry)
    script <-
        maybe
            (fail "application script is malformed")
            pure
            (hashFromBytes (applicationScript identity))
    address <-
        maybe
            (fail "registry address cannot be rendered")
            pure
            (renderRegistryAddress 42 asset)
    seen <- newIORef []
    let note label action = modifyIORef' seen (<> [label]) >> action
        (policy, _) = asset
        active = activeTokenName registry "my-key"
        holding =
            mkBasicTxOut
                (Addr Testnet (ScriptHashObj (ScriptHash script)) StakeRefNull)
                ( MaryValue
                    (Coin 5000000)
                    (MultiAsset (Map.singleton policy (Map.singleton active 1)))
                )
                & datumTxOutL
                    .~ mkInlineDatum (PLC.I 7)
        session =
            stubSession
                { LP.servedNetwork =
                    note "network" (pure (Right (Evidenced (LP.Network 42) Nothing)))
                , LP.outputs = \query -> note "asset" $ case query of
                    LP.HoldingAsset asked
                        | asked == (policy, active) ->
                            pure (Right (Evidenced [(reference, holding)] Nothing))
                    _ -> fail "inspect made an unexpected output query"
                }
        provider _ =
            (envOf rig)
                { envReads = \_ _ -> fail "inspect opened builder startup"
                , envReaderReads = \_ k ->
                    k
                        ( (capabilities rig)
                            { capReads =
                                ( LP.Network 42
                                , LP.LedgerProvider
                                    { LP.acquire = \_ action -> Right <$> action session
                                    , LP.submitTx = \_ _ -> fail "inspect submitted a transaction"
                                    }
                                )
                            , capTrace =
                                pure
                                    [ exchange "raw-builder-fixture" "network" 1 1
                                    , exchange "raw-builder-fixture" "asset" 1 1
                                    , exchange "raw-builder-fixture" "asset" 1 2
                                    , exchange "another-session" "asset" 99 99
                                    ]
                            }
                        )
                }
        line =
            [ "registry"
            , "inspect"
            , "--registry"
            , T.unpack address
            , "--koios-url"
            , "http://fixture.invalid"
            , "--network-magic"
            , "42"
            , "--key"
            , "my-key"
            ]
    use line provider identity seen (reference, holding)
  where
    exchange session call calls rows =
        object
            [ "kind" .= ("operation" :: Text)
            , "session" .= (session :: Text)
            , "call" .= (call :: Text)
            , "work"
                .= object
                    [ "calls" .= (calls :: Int)
                    , "rows" .= (rows :: Int)
                    ]
            ]

{- | The wire form of an output, as the service sends it: its own address,
amounts as strings, assets and the inline datum.
-}
servedRow :: (TxIn, TxOut ConwayEra) -> Value
servedRow (TxIn key (TxIx index), output) =
    let MaryValue (Coin lovelace) (MultiAsset assets) = output ^. valueTxOutL
        base =
            [ "tx_hash" .= Codec.txIdHex key
            , "tx_index" .= index
            , "address" .= Codec.renderAddress (output ^. addrTxOutL)
            , "value" .= show lovelace
            , "asset_list"
                .= [ object
                        [ "policy_id" .= Codec.policyHex policy
                        , "asset_name" .= Codec.assetNameHex name
                        , "quantity" .= show quantity
                        ]
                   | (policy, names) <- Map.toList assets
                   , (name, quantity) <- Map.toList names
                   ]
            ]
    in  object $ case output ^. datumTxOutL of
            Datum binary ->
                ( "inline_datum"
                    .= object
                        [ "bytes"
                            .= TE.decodeUtf8
                                ( B16.encode
                                    (serialize' (eraProtVerHigh @ConwayEra) (binaryDataToData binary))
                                )
                        ]
                )
                    : base
            _ -> base

-- | The transaction that creates exactly these outputs.
producing :: [TxOut ConwayEra] -> ConwayTx
producing outputs =
    mkBasicTx
        (mkBasicTxBody & outputsTxBodyL .~ StrictSeq.fromList outputs)

{- | The answer to a transaction read: the transaction claimed to be the
named one, as its bytes.
-}
transactionAnswer :: TxId -> ConwayTx -> BS.ByteString
transactionAnswer named tx =
    LBS.toStrict
        ( encode
            [ object
                [ "tx_hash" .= Codec.txIdHex named
                , "block_hash" .= T.replicate 64 "b"
                , "absolute_slot" .= (1 :: Int)
                , "cbor"
                    .= TE.decodeUtf8
                        (B16.encode (serialize' (eraProtVerHigh @ConwayEra) tx))
                ]
            ]
        )

-- | The same row with its one asset at another quantity on the wire.
withQuantity :: Text -> Value -> Value
withQuantity quantity = \case
    Object fields
        | Just (Array entries) <- KM.lookup "asset_list" fields ->
            Object
                ( KM.insert
                    "asset_list"
                    ( Array
                        ( fmap
                            ( \case
                                Object entry -> Object (KM.insert "quantity" (String quantity) entry)
                                other -> other
                            )
                            entries
                        )
                    )
                    fields
                )
    other -> other

{- | A registry created by one genesis transaction, in ledger types, as the
loopback server serves it: the transaction mints the state token once into an
output at the state address with the empty root.
-}
data Created = Created
    { createdAddress :: Text
    , createdActive :: AssetName
    -- ^ The active token's name for the key the command reads
    , createdLocatorName :: AssetName
    , createdConfigurationName :: AssetName
    , createdStateName :: AssetName
    , createdSeed :: (TxIn, TxOut ConwayEra)
    , createdFunding :: ConwayTx
    , createdGenesis :: ConwayTx
    , createdState :: (TxIn, TxOut ConwayEra)
    , createdLocator :: (TxIn, TxOut ConwayEra)
    , createdConfiguration :: (TxIn, TxOut ConwayEra)
    , createdForeign :: (TxIn, TxOut ConwayEra)
    {- ^ An output at the state address that holds the active token, not the
    state token
    -}
    }

withCreated :: (Created -> IO a) -> IO a
withCreated use = do
    table <- loadContractTable >>= either (fail . T.unpack) pure
    identity <- case applicationRows table of
        one : _ -> pure one
        [] -> fail "packaged release table has no application"
    origin <- either fail pure (parseOutRef (T.replicate 64 "a" <> "#0"))
    -- the seed is an output of a transaction the service holds: a walk
    -- resolves every input of the transactions on a token's path
    let paid =
            mkBasicTxOut payer (MaryValue (Coin 10000000) (MultiAsset Map.empty))
        funding =
            mkBasicTx
                ( mkBasicTxBody
                    & inputsTxBodyL .~ Set.singleton origin
                    & outputsTxBodyL .~ StrictSeq.singleton paid
                )
        seed = TxIn (txIdTx funding) (TxIx 0)
    let registry =
            RegistryIdentity
                (StatePolicyId (appliedStatePolicy identity))
                (stateTokenName seed (applicationPolicy identity))
        active = activeTokenName registry "my-key"
        locatorName = locatorTokenName registry
        configurationName = configurationTokenName registry
    asset@(policy, stateName) <-
        maybe
            (fail "registry asset is malformed")
            pure
            (registryAsset registry)
    address <-
        maybe
            (fail "registry address cannot be rendered")
            pure
            (renderRegistryAddress 42 asset)
    let PolicyID stateScript = policy
        stateAddress = Addr Testnet (ScriptHashObj stateScript) StakeRefNull
        tokens name = MultiAsset (Map.singleton policy (Map.singleton name 1))
        holding name = MaryValue (Coin 3000000) (tokens name)
        stateOut =
            mkBasicTxOut stateAddress (holding stateName)
                & datumTxOutL
                    .~ mkInlineDatum (stateDatum emptyRoot)
        locatorOut =
            mkBasicTxOut stateAddress (holding locatorName)
                & datumTxOutL
                    .~ mkInlineDatum (locatorDatum seed (applicationPolicy identity))
        applicationScript =
            maybe
                (error "the application policy is no script hash")
                ScriptHash
                (hashFromBytes (applicationPolicy identity))
        applicationAddress = Addr Testnet (ScriptHashObj applicationScript) StakeRefNull
        configurationOut =
            mkBasicTxOut
                applicationAddress
                ( MaryValue
                    (Coin 3000000)
                    ( MultiAsset
                        ( Map.singleton
                            (PolicyID applicationScript)
                            (Map.singleton configurationName 1)
                        )
                    )
                )
                & datumTxOutL
                    .~ mkInlineDatum
                        (PLC.Constr 0 [PLC.Constr 0 (map PLC.I [1, 2, 3, 4, 5])])
        foreignOut =
            mkBasicTxOut stateAddress (holding active)
                & datumTxOutL
                    .~ mkInlineDatum (stateDatum emptyRoot)
        genesis =
            mkBasicTx
                ( mkBasicTxBody
                    & inputsTxBodyL .~ Set.singleton seed
                    & outputsTxBodyL
                        .~ StrictSeq.fromList
                            [stateOut, locatorOut, configurationOut, foreignOut]
                    & mintTxBodyL
                        .~ MultiAsset
                            ( Map.fromList
                                [
                                    ( policy
                                    , Map.fromList [(stateName, 1), (locatorName, 1)]
                                    )
                                ,
                                    ( PolicyID applicationScript
                                    , Map.singleton configurationName 1
                                    )
                                ]
                            )
                    & feeTxBodyL .~ Coin 200000
                )
                & witsTxL . rdmrsTxWitsL
                    .~ Redeemers
                        ( Map.singleton
                            (ConwayMinting (AsIx 0))
                            ( Data (genesisRedeemer seed (applicationPolicy identity))
                            , ExUnits 1 1
                            )
                        )
        created = txIdTx genesis
    use
        Created
            { createdAddress = address
            , createdActive = active
            , createdLocatorName = locatorName
            , createdConfigurationName = configurationName
            , createdStateName = stateName
            , createdSeed = (seed, paid)
            , createdFunding = funding
            , createdGenesis = genesis
            , createdState = (TxIn created (TxIx 0), stateOut)
            , createdLocator = (TxIn created (TxIx 1), locatorOut)
            , createdConfiguration = (TxIn created (TxIx 2), configurationOut)
            , createdForeign = (TxIn created (TxIx 3), foreignOut)
            }

{- | What the ordinary command did: its exit, its JSON document, the requests
the server saw, and the facts its session recorded.
-}
data Inspected = Inspected ExitCode Value [Seen] [FactRecord] [Value]

{- | The ordinary @registry inspect@ for the registry's key, over the
shipping provider environment and a loopback server. The server tells the
active token's query from the state token's by the asset the request names:
the active token is held by nothing, the state token's rows are the ones
given, and the registry's history is its genesis transaction. The
capabilities the command opens are tapped after its read, for the facts their
session recorded; the tap changes nothing the command does.
-}
inspectOverService :: Created -> [Value] -> IO Inspected
inspectOverService = inspectOver 42

-- | 'inspectOverService' against a service that serves this network magic.
inspectOver :: Int -> Created -> [Value] -> IO Inspected
inspectOver = inspectAfter (pure ())

{- | 'inspectOver' where the command's read is followed by this action inside
the capabilities' scope: one that throws is a read that ended in an exception.
-}
inspectAfter :: IO () -> Int -> Created -> [Value] -> IO Inspected
inspectAfter followed served created stateRows = do
    recorded <- newIORef []
    traced <- newIORef []
    let tapped tracer =
            let env = serviceEnv tracer
            in  env
                    { envReaderReads = \settings use ->
                        envReaderReads env settings $ \caps ->
                            use caps
                                <* (capFacts caps >>= writeIORef recorded)
                                <* (capTrace caps >>= writeIORef traced)
                                <* followed
                    }
    withFakeService scene $ \url requests -> do
        (code, out, _) <-
            captured
                ( runPackagedVia
                    tapped
                    neutralPackaged
                    (pure Nothing)
                    (line url)
                    []
                )
        document <- either fail pure (eitherDecodeStrict' out)
        Inspected code document
            <$> requests
            <*> readIORef recorded
            <*> readIORef traced
  where
    TxIn genesisId _ = fst (createdState created)
    line url =
        [ "registry"
        , "inspect"
        , "--registry"
        , T.unpack (createdAddress created)
        , "--koios-url"
        , T.unpack url
        , "--network-magic"
        , "42"
        , "--key"
        , "my-key"
        , "--json"
        , "--query-work"
        ]
    scene seen _ = case seenPath seen of
        "/genesis" ->
            respond 200 [] (jsonBytes [object ["networkmagic" .= served]])
        "/asset_utxos" -> case map snd (askedAssets seen) of
            [name]
                | name == Codec.assetNameHex (createdActive created) -> paged seen []
                | name == Codec.assetNameHex (createdLocatorName created) ->
                    paged seen [servedRow (createdLocator created)]
                | name == Codec.assetNameHex (createdConfigurationName created) ->
                    paged seen [servedRow (createdConfiguration created)]
                | name == Codec.assetNameHex (createdStateName created) ->
                    paged seen stateRows
            _ -> respond 400 [] "an asset query this registry never makes"
        "/tx_info" -> respond 200 [] (jsonBytes [informed])
        "/tx_cbor" ->
            respond 200 [] . jsonBytes $
                [ serialized tx
                | tx <- [createdGenesis created, createdFunding created]
                , Codec.txIdHex (txIdTx tx) `elem` askedHashes seen
                ]
        _ -> respond 404 [] "none"
    paged seen rows =
        let number name fallback =
                maybe fallback (read . T.unpack) (lookup name (seenQuery seen))
        in  respondPage rows (number "offset" 0) (number "limit" 1000)
    jsonBytes = LBS.toStrict . encode
    informed =
        object
            [ "tx_hash" .= Codec.txIdHex genesisId
            , "block_height" .= (20 :: Int)
            , "inputs" .= [resolved (createdSeed created)]
            , "reference_inputs" .= ([] :: [Value])
            , "outputs"
                .= map
                    resolved
                    [ createdState created
                    , createdLocator created
                    , createdConfiguration created
                    ]
            , "valid_contract" .= True
            ]
    serialized tx =
        object
            [ "tx_hash" .= Codec.txIdHex (txIdTx tx)
            , "block_hash" .= T.replicate 64 "5"
            , "absolute_slot" .= (500 :: Int)
            , "cbor"
                .= TE.decodeUtf8
                    (B16.encode (serialize' (eraProtVerHigh @ConwayEra) tx))
            , "valid_contract" .= True
            ]
    resolved pair@(_, output) = case servedRow pair of
        Object fields ->
            Object
                ( KM.insert
                    "payment_addr"
                    (object ["bech32" .= Codec.renderAddress (output ^. addrTxOutL)])
                    fields
                )
        other -> other

-- | The (policy, name) pairs a request body asks the asset query for.
askedAssets :: Seen -> [(Text, Text)]
askedAssets seen = case decodeStrict' (seenBody seen) of
    Just (Object body)
        | Just (Array entries) <- KM.lookup "_asset_list" body ->
            [ (policy, name)
            | Array pair <- toList entries
            , [String policy, String name] <- [toList pair]
            ]
    _ -> []

-- | The transaction identities a request body asks for.
askedHashes :: Seen -> [Text]
askedHashes seen = case decodeStrict' (seenBody seen) of
    Just (Object body)
        | Just (Array hashes) <- KM.lookup "_tx_hashes" body ->
            [hash | String hash <- toList hashes]
    _ -> []
