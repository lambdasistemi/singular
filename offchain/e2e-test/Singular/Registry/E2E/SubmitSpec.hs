{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.E2E.SubmitSpec
Description : @singular wallet submit@ against a private development ledger
License     : Apache-2.0

The mounted wallet tree's submit command run in process against a generated
devnet, through its Koios endpoint. The bundles are payments from the genesis
wallet; their witnesses are signed by the wallet library's bundle signing.
What the chain holds is read from the private source's block archive, the
independent record the facade serves from, never the command's own reads.
-}
module Singular.Registry.E2E.SubmitSpec (spec) where

import Cardano.Crypto.DSIGN (rawSerialiseSignKeyDSIGN)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Allegra.Scripts (mkRequireSignatureTimelock)
import Cardano.Ledger.Alonzo.Scripts (AlonzoScript (NativeScript))
import Cardano.Ledger.Api.Tx
    ( addrTxWitsL
    , bodyTxL
    , mkBasicTx
    , txIdTx
    , witsTxL
    )
import Cardano.Ledger.Api.Tx.Body
    ( ValidityInterval (..)
    , feeTxBodyL
    , inputsTxBodyL
    , mintTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out (mkBasicTxOut, valueTxOutL)
import Cardano.Ledger.Api.Tx.Wits (scriptTxWitsL)
import Cardano.Ledger.BaseTypes
    ( Network (Testnet)
    , SlotNo (..)
    , StrictMaybe (..)
    , TxIx (..)
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (Script, hashScript)
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Keys (coerceKeyRole)
import Cardano.Ledger.Mary.Value
    ( AssetName (..)
    , MaryValue (MaryValue)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.TxIn (TxId, TxIn (..))
import Cardano.Ledger.Val (inject, (<->))
import Cardano.Node.Client.E2E.Setup
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , genesisSignKey
    , mkSignKey
    )
import Cardano.Tx.Build qualified as Tx
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , bodyDeadline
    , bodyIdentity
    , encodeBundle
    )
import Cardano.Wallet.Tools.Ledger.Envelope
    ( encodeTextEnvelope
    , transactionEnvelope
    , witnessEnvelope
    )
import Control.Exception (finally)
import Control.Monad (forM, forM_, unless, when)
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Lazy qualified as BL
import Data.ByteString.Short qualified as SBS
import Data.Either (fromRight, isLeft)
import Data.Foldable (toList)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding qualified as TE
import Data.Word (Word64)
import GHC.IO.Handle (hDuplicate, hDuplicateTo)
import Lens.Micro ((&), (.~), (^.))
import Ouroboros.Consensus.HardFork.Combinator.AcrossEras
    ( OneEraHash (..)
    )
import Ouroboros.Network.Block qualified as Chain
import PlutusCore.Data qualified as PLC
import PlutusTx.Builtins.Internal (BuiltinData (..))
import Singular.CLI (runHosted)
import Singular.CLI.State (Host (..), releaseInspects)
import Singular.State.Preimage (configurationTokenName)
import System.Directory (createDirectoryIfMissing)
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO
    ( IOMode (WriteMode)
    , hClose
    , hFlush
    , stdout
    , withFile
    )
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import Control.Tracer (nullTracer)

import Singular.CLI.Command (parseCommand, renderCLIError)
import Singular.CLI.Session (Env (..), serviceEnv)
import Singular.CLI.WalletMount (runWalletTree)
import Singular.CLI.WriteSubmit (signBundle)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.E2E.Fixture (Posted (..), withDevnetObserved)
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.Ledger (ConwayEra)
import Singular.Registry.LedgerProvider
    ( Acquisition (..)
    , LedgerProvider (..)
    , Outputs
    , SubmitResult (..)
    , TipObservation (..)
    )
import Singular.Registry.LedgerProvider qualified as LP
import Singular.Registry.Private.Archive
    ( ArchivedBlock (..)
    , ArchivedTransaction (..)
    , archiveBlocks
    )
import Singular.Registry.Private.Archive qualified as Archive
import Singular.Registry.Private.Codec (txIdHex)
import Singular.Registry.Private.Facade (Facade (..), HeaderPoint)
import Singular.Registry.ProviderAddress (addressAsGiven)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.SessionIO qualified as Services
import Singular.Registry.Signing (signTxWithKey, signedTx)
import Singular.Registry.SyntheticLedger (unitProgram)
import Singular.Registry.TxBuilder.Internal
    ( computeScriptHash
    , scriptFromBytes
    , scriptHashBytes
    )
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    )

-- | What every row runs over: the devnet, its wallet and capabilities, a directory.
data Context = Context
    { contextFacade :: Facade
    , contextWallet :: Wallet
    , contextCapabilities :: Capabilities NoWitness IO
    , contextPosted :: IO [Posted]
    -- ^ what the facade received on its submit endpoint so far
    , contextDirectory :: FilePath
    }

spec :: Spec
spec =
    aroundAll withSource $
        describe "Submitting a signed bundle with the mounted wallet tree" $ do
            it
                "refuses a witness for another body and a missing witness, each \
                \by its own sentence, and tells every transaction not sent"
                $ \devnet -> do
                    held <- heldBy devnet
                    bound <- far devnet
                    let both = bundleOf devnet (chained devnet held bound)
                        lone = bundleOf devnet (take 1 (chained devnet held bound))
                    witnesses <- writeWitnesses devnet "both" both
                    loneFile <- writeBundle devnet "lone.json" lone
                    bothFile <- writeBundle devnet "both.json" both
                    beforeRefusals <- markPosted devnet
                    -- the second body's witness is for no body of the lone bundle
                    (refusedForeign, foreignReceipt) <-
                        runSubmit devnet "foreign" [witnesses !! 1] loneFile
                    expectRefusedBeforeSending
                        (identitiesOf lone)
                        refusedForeign
                        foreignReceipt
                        "verifies against no transaction of the bundle"
                    -- the second body has no witness
                    (missing, absent) <-
                        runSubmit devnet "missing" (take 1 witnesses) bothFile
                    expectRefusedBeforeSending
                        (identitiesOf both)
                        missing
                        absent
                        "none was given"
                    -- the archive holds neither the lone body nor either of both
                    postedSince devnet beforeRefusals `shouldReturn` []
                    archived <- archivedIdentities devnet
                    forM_ (identitiesOf both) $ \identity ->
                        Set.member (hexOf identity) archived `shouldBe` False
            it
                "refuses a later body the tip has reached, sending not even \
                \the live one before it; with the later body live, both are \
                \sent, in order, and the receipt names the blocks that carry them"
                $ \devnet -> do
                    held <- heldBy devnet
                    tip <- tipSlot devnet
                    bound <- far devnet
                    -- the first body differs from the live bundle's: its own bound
                    let expired = bundleOf devnet (chainOf devnet held [bound + 1, tip])
                    expiredFile <- writeBundle devnet "expired.json" expired
                    expiredWitnesses <- writeWitnesses devnet "expired" expired
                    beforeExpired <- markPosted devnet
                    (code, refusal) <-
                        runSubmit devnet "expired" expiredWitnesses expiredFile
                    expectRefusedBeforeSending
                        (identitiesOf expired)
                        code
                        refusal
                        "rebuild the bundle"
                    postedSince devnet beforeExpired `shouldReturn` []
                    afterRefusal <- markPosted devnet
                    let live = bundleOf devnet (chainOf devnet held [bound, bound])
                    liveFile <- writeBundle devnet "live.json" live
                    liveWitnesses <- writeWitnesses devnet "live" live
                    (liveCode, receipt) <-
                        runSubmit devnet "live" liveWitnesses liveFile
                    liveCode `shouldBe` ExitSuccess
                    postedSince devnet afterRefusal
                        >>= (`shouldSatisfy` oncePerIdentity (identitiesOf live))
                    textAt "outcome" receipt `shouldBe` Just "success"
                    archived <- archivedIdentities devnet
                    map (textAt "identity") (transactionsOf receipt)
                        `shouldBe` map (Just . hexOf) (identitiesOf live)
                    map (textAt "how") (transactionsOf receipt)
                        `shouldBe` [Just "sent", Just "sent"]
                    map ((`Set.member` archived) . hexOf) (identitiesOf live)
                        `shouldBe` [True, True]
                    -- no body of the refused bundle reached the chain, the first
                    -- one included: it is not the live bundle's first
                    map ((`Set.member` archived) . hexOf) (identitiesOf expired)
                        `shouldBe` [False, False]
                    forM_ (transactionsOf receipt) $ \entry -> do
                        carrying <-
                            blocksCarrying devnet (fromMaybe "" (textAt "identity" entry))
                        pointOf entry `shouldSatisfy` (`elem` map Just carrying)
            it
                "run again, finds every transaction on the chain and sends nothing"
                $ \devnet -> do
                    held <- heldBy devnet
                    bound <- far devnet
                    let bundle = bundleOf devnet (chainOf devnet held [bound, bound])
                    file <- writeBundle devnet "twice.json" bundle
                    witnesses <- writeWitnesses devnet "twice" bundle
                    beforeFirst <- markPosted devnet
                    (first, _) <- runSubmit devnet "first" witnesses file
                    first `shouldBe` ExitSuccess
                    postedSince devnet beforeFirst
                        >>= (`shouldSatisfy` oncePerIdentity (identitiesOf bundle))
                    transactionsBefore <- archivedTransactionCount devnet
                    afterFirst <- markPosted devnet
                    (second, receipt) <- runSubmit devnet "second" witnesses file
                    second `shouldBe` ExitSuccess
                    textAt "outcome" receipt `shouldBe` Just "success"
                    map (textAt "how") (transactionsOf receipt)
                        `shouldBe` [Just "found", Just "found"]
                    forM_ (identitiesOf bundle) $ \identity -> do
                        carrying <- blocksCarrying devnet (hexOf identity)
                        length carrying `shouldBe` 1
                    -- nothing new landed, and a second send of a landed body
                    -- would have been answered by the node as a refusal (11)
                    archivedTransactionCount devnet
                        `shouldReturn` transactionsBefore
                    postedSince devnet afterFirst `shouldReturn` []

            it
                "the observation of the facade sees a deliberate second post: a \
                \body sent twice is two posts, and is not one accepted post"
                $ \devnet -> do
                    held <- heldBy devnet
                    bound <- far devnet
                    body <- case chained devnet held bound of
                        first : _ -> pure first
                        [] -> fail "a payment was expected"
                    let caps = contextCapabilities devnet
                        sealed = signTxWithKey genesisSignKey body
                        identity = bodyIdentity body
                    mark <- markPosted devnet
                    capSubmit caps sealed >>= \case
                        SubmitAccepted _ -> capConfirm caps (signedTx sealed)
                        other -> fail ("the first post was not accepted: " <> show other)
                    -- the deliberate second post of a body that has landed
                    _ <- capSubmit caps sealed
                    posts <- postedSince devnet mark
                    map postedIdentity posts `shouldBe` [hexOf identity, hexOf identity]
                    posts `shouldSatisfy` not . oncePerIdentity [identity]
                    -- while the one accepted post is what the clean check accepts
                    take 1 posts `shouldSatisfy` oncePerIdentity [identity]

            it
                "a registry write's transaction the ledger refuses is a refusal \
                \after one post, never accepted and never retried"
                $ \devnet -> do
                    bound <- far devnet
                    -- spends an output no transaction ever created
                    let missing = TxIn (txIdTx (mkBasicTx mkBasicTxBody :: ConwayTx)) (TxIx 0)
                        body = payment devnet [missing] bound [inject (Coin 5_000_000)]
                        caps = contextCapabilities devnet
                    mark <- markPosted devnet
                    answer <- capSubmit caps (signTxWithKey genesisSignKey body)
                    answer `shouldSatisfy` \case
                        SubmitRefused _ -> True
                        _ -> False
                    posts <- postedSince devnet mark
                    map (\p -> (postedIdentity p, postedStatus p)) posts
                        `shouldBe` [(hexOf (bodyIdentity body), 400)]
                    archived <- archivedIdentities devnet
                    Set.member (hexOf (bodyIdentity body)) archived `shouldBe` False

            it
                "a registry write the node refuses reports that step rejected \
                \with the node's verdict, and nothing reports it included"
                $ \devnet -> do
                    let directory = contextDirectory devnet
                        keyPath = directory </> "genesis.skey"
                        blueprintPath = directory </> "plutus.json"
                        receiptPath = directory </> "refused.receipt.json"
                        settings = facadeSettings (contextFacade devnet)
                        real = serviceEnv nullTracer
                        -- the transaction the command signed, sent with a
                        -- stranger's witness in place of its own: the node's
                        -- verdict is the node's own
                        wrapped caps =
                            caps
                                { capSubmit = \sealed ->
                                    capSubmit
                                        caps
                                        ( signTxWithKey
                                            strangerKey
                                            ( signedTx sealed
                                                & witsTxL . addrTxWitsL .~ mempty
                                            )
                                        )
                                }
                        env =
                            real
                                { envWrites = \given use ->
                                    envWrites real given (use . wrapped)
                                }
                    BS.writeFile
                        keyPath
                        (B16.encode (rawSerialiseSignKeyDSIGN genesisSignKey))
                    BL.writeFile blueprintPath (Aeson.encode acceptAllBlueprint)
                    command <-
                        either (fail . renderCLIError) pure . parseCommand $
                            [ "registry"
                            , "create"
                            , "--application-policy"
                            , policyHex
                            , "--blueprint"
                            , blueprintPath
                            , "--state-dir"
                            , directory </> "refused-state"
                            , "--koios-url"
                            , addressAsGiven (providerUrl settings)
                            , "--network-magic"
                            , show (providerMagic settings)
                            , "--signing-key"
                            , keyPath
                            , "--receipt"
                            , receiptPath
                            ]
                                <> concat
                                    [ ["--network-time", time]
                                    | Just time <- [providerTimeDirectory settings]
                                    ]
                    mark <- markPosted devnet
                    code <-
                        quietly
                            (directory </> "refused.stdout")
                            (runHosted standInHost "singular" env command)
                    receipt <-
                        either fail pure . Aeson.eitherDecodeStrict
                            =<< BS.readFile receiptPath
                    unless (code == ExitFailure 11) $
                        expectationFailure
                            ("exit " <> show code <> ", receipt " <> show (Aeson.encode receipt))
                    -- the node saw exactly one post, of the transaction the
                    -- wrapper sent, and that transaction is not on the chain
                    posts <- postedSince devnet mark
                    rejectionHolds posts receipt `shouldBe` Right ()
                    archived <- archivedIdentities devnet
                    forM_ posts $ \posted ->
                        Set.member (postedIdentity posted) archived `shouldBe` False
                    -- the controls: the one assertion, on receipts it must refuse
                    rejectionHolds posts (inEverySubmission "case" "included" receipt)
                        `shouldSatisfy` isLeft
                    rejectionHolds
                        posts
                        (inEverySubmission "tx" (Text.replicate 64 "0") receipt)
                        `shouldSatisfy` isLeft
                    rejectionHolds [] receipt `shouldSatisfy` isLeft

            it
                "reads by its id the transaction that minted a token the next \
                \one burned, and answers an id no transaction has as not held"
                $ \devnet -> do
                    held <- heldBy devnet
                    bound <- far devnet
                    let caps = contextCapabilities devnet
                        (network, provider) = capReads caps
                        signer = case walletAddr (contextWallet devnet) of
                            Addr _ (KeyHashObj key) _ -> coerceKeyRole key
                            other -> error ("not a key address: " <> show other)
                        script =
                            NativeScript (mkRequireSignatureTimelock signer)
                                :: Script ConwayEra
                        policy = PolicyID (hashScript script)
                        asset n =
                            MultiAsset
                                (Map.singleton policy (Map.singleton (AssetName "burned") n))
                        total = foldMap ((^. valueTxOutL) . snd) held
                        withPolicy body =
                            body
                                & witsTxL . scriptTxWitsL
                                    .~ Map.singleton (hashScript script) script
                        minting =
                            withPolicy
                                ( payment
                                    devnet
                                    (map fst held)
                                    bound
                                    [ (total <-> inject fee)
                                        <> MaryValue (Coin 0) (asset 1)
                                    ]
                                    & bodyTxL . mintTxBodyL .~ asset 1
                                )
                        burning =
                            withPolicy
                                ( payment
                                    devnet
                                    [TxIn (txIdTx minting) (TxIx 0)]
                                    bound
                                    [(total <-> inject fee) <-> inject fee]
                                    & bodyTxL . mintTxBodyL .~ asset (-1)
                                )
                        unheld =
                            txIdTx (mkBasicTx (mkBasicTxBody & feeTxBodyL .~ Coin 7) :: ConwayTx)
                    forM_ [minting, burning] $ \body -> do
                        let sealed = signTxWithKey genesisSignKey body
                        capSubmit caps sealed >>= \case
                            SubmitAccepted _ -> capConfirm caps (signedTx sealed)
                            other -> fail ("not accepted: " <> show other)
                    -- the independent record of the chain: the block archive
                    archive <- facadeArchive (contextFacade devnet)
                    let archivedBytes identity =
                            [ archivedCBOR archived
                            | block <- archiveBlocks archive
                            , archived <- archivedTransactions block
                            , Archive.archivedId archived == identity
                            ]
                    answer <-
                        acquire provider (Latest network) $ \session ->
                            LP.transactions
                                session
                                (txIdTx minting :| [unheld, txIdTx burning, txIdTx minting])
                    case answer of
                        Right
                            ( Right
                                    ( LP.HeldByArchive first
                                            :| [lost, LP.HeldByArchive second, LP.HeldByArchive again]
                                        )
                                ) -> do
                                [LP.archivedCbor first] `shouldBe` archivedBytes (txIdTx minting)
                                [LP.archivedCbor second] `shouldBe` archivedBytes (txIdTx burning)
                                LP.archivedId first `shouldBe` txIdTx minting
                                txIdTx (LP.archivedTx first) `shouldBe` txIdTx minting
                                (LP.archivedTx first ^. bodyTxL . mintTxBodyL) `shouldBe` asset 1
                                (LP.archivedTx second ^. bodyTxL . mintTxBodyL) `shouldBe` asset (-1)
                                LP.archivedScriptValid first `shouldBe` True
                                again `shouldBe` first
                                lost `shouldBe` LP.NotHeldByArchive unheld
                        other -> expectationFailure (show other)

{- | What a refused registry write must show: the facade received exactly one
post, answered 400, and the receipt's one step of that very transaction is
rejected, no step is included, the run ended as a ledger refusal and its words
are the node's verdict.
-}
rejectionHolds :: [Posted] -> Aeson.Value -> Either String ()
rejectionHolds posts receipt = do
    posted <- case posts of
        [one] | postedStatus one == 400 -> Right one
        _ -> Left "the facade did not receive exactly one post answered 400"
    let steps = submissionSteps receipt
    case [s | s <- steps, textAt "tx" s == Just (postedIdentity posted)] of
        [step]
            | textAt "case" step == Just "rejected" -> Right ()
            | otherwise ->
                Left "the step of the refused transaction is not rejected"
        _ ->
            Left "the receipt does not carry one step of the refused transaction"
    when (any ((== Just "included") . textAt "case") steps) $
        Left "a step is reported included"
    when (textAt "outcome" receipt /= Just "ledger-refusal") $
        Left "the run did not end as a ledger refusal"
    unless
        ( Text.isInfixOf
            "TxCmdTxSubmitValidationError"
            (fromMaybe "" (textAt "reason" receipt))
        )
        $ Left "the reason is not the node's verdict"

-- | A receipt whose every step carries this value under this key.
inEverySubmission :: Text -> Text -> Aeson.Value -> Aeson.Value
inEverySubmission key value = \case
    Aeson.Object o ->
        Aeson.Object
            ( KeyMap.mapWithKey
                (\k v -> if k == "submissions" then steps v else v)
                o
            )
    other -> other
  where
    steps = \case
        Aeson.Array xs -> Aeson.Array (fmap set xs)
        other -> other
    set = \case
        Aeson.Object o ->
            Aeson.Object (KeyMap.insert (Key.fromText key) (Aeson.String value) o)
        other -> other

{- | A run the plan refused before any send: status 10, the run's own words, and
every transaction told as not sent.
-}
expectRefusedBeforeSending
    :: [ByteString] -> ExitCode -> Aeson.Value -> Text -> Expectation
expectRefusedBeforeSending identities code receipt sentence = do
    code `shouldBe` ExitFailure 10
    textAt "outcome" receipt `shouldBe` Just "refused"
    fromMaybe "" (textAt "reason" receipt)
        `shouldSatisfy` Text.isInfixOf sentence
    map (textAt "identity") (transactionsOf receipt)
        `shouldBe` map (Just . hexOf) identities
    map (textAt "outcome") (transactionsOf receipt)
        `shouldSatisfy` (\told -> not (null told) && all (== Just "not-sent") told)

-- | Run @singular wallet submit@ in process against the devnet's Koios endpoint.
runSubmit
    :: Context
    -> String
    -> [FilePath]
    -> FilePath
    -> IO (ExitCode, Aeson.Value)
runSubmit devnet label witnesses bundle = do
    let directory = contextDirectory devnet
        receiptPath = directory </> (label <> ".receipt.json")
        settings = facadeSettings (contextFacade devnet)
    environment <- getEnvironment
    code <-
        quietly
            (directory </> (label <> ".stdout"))
            ( runWalletTree
                "singular"
                environment
                ( ["wallet", "submit", bundle]
                    <> concat [["--witnesses", w] | w <- witnesses]
                    <> [ "--koios-url"
                       , addressAsGiven (providerUrl settings)
                       , "--network-magic"
                       , show (providerMagic settings)
                       , "--confirm-timeout"
                       , "300"
                       , "--receipt"
                       , receiptPath
                       ]
                )
            )
    receipt <- BS.readFile receiptPath
    pure
        ( code
        , fromRight Aeson.Null (Aeson.eitherDecodeStrict receipt)
        )

-- | Standard output of an action, kept in a file instead of the test log.
quietly :: FilePath -> IO a -> IO a
quietly path action = do
    hFlush stdout
    saved <- hDuplicate stdout
    withFile path WriteMode (\file -> hDuplicateTo file stdout >> action)
        `finally` (hFlush stdout >> hDuplicateTo saved stdout >> hClose saved)

identitiesOf :: Bundle -> [ByteString]
identitiesOf = map bundleTxIdentity . toList . bundleTransactions

bundleOf :: Context -> [ConwayTx] -> Bundle
bundleOf devnet bodies =
    Bundle
        { bundleCommand = "create"
        , bundleNetworkMagic = 42
        , bundleStateToken = Nothing
        , bundleSigners = signerOf devnet :| []
        , bundleTransactions =
            case [ BundleTransaction
                    { bundleTxIdentity = bodyIdentity body
                    , bundleTxEnvelope = transactionEnvelope body
                    , bundleTxDeadline = bodyDeadline body
                    , bundleTxEffects = ["pays the genesis wallet back"]
                    }
                 | body <- bodies
                 ] of
                t : ts -> t :| ts
                [] -> error "a bundle needs a transaction"
        , bundleProducers = Nothing
        }

writeBundle :: Context -> FilePath -> Bundle -> IO FilePath
writeBundle devnet name bundle = do
    let path = contextDirectory devnet </> name
    BS.writeFile path (encodeBundle bundle)
    pure path

-- | The witnesses the wallet library's bundle signing writes for the genesis wallet.
writeWitnesses :: Context -> FilePath -> Bundle -> IO [FilePath]
writeWitnesses devnet name bundle = do
    let directory = contextDirectory devnet </> name
    createDirectoryIfMissing True directory
    signed <- signBundle (contextWallet devnet) bundle
    forM (zip (identitiesOf bundle) signed) $ \(identity, witness) -> do
        let path = directory </> (Text.unpack (hexOf identity) <> ".witness")
        BS.writeFile path (encodeTextEnvelope (witnessEnvelope witness))
        pure path

signerOf :: Context -> Text
signerOf devnet = Text.pack (bech32Address (walletAddr (contextWallet devnet)))

-- ---------------------------------------------------------
-- The devnet
-- ---------------------------------------------------------

withSource :: (Context -> IO ()) -> IO ()
withSource action = withDevnetObserved $ \_ facade wallet caps posted ->
    withSystemTempDirectory "e2e-submit" $ \directory ->
        action (Context facade wallet caps posted directory)

heldBy :: Context -> IO Outputs
heldBy devnet =
    Services.withLatest (capReads (contextCapabilities devnet)) $ \session ->
        Services.outputsAt session (walletAddr (contextWallet devnet))

tipSlot :: Context -> IO Word64
tipSlot devnet =
    Services.withLatest
        (capReads (contextCapabilities devnet))
        (fmap (unSlotNo . observedSlot) . Services.tip)

-- | A bound well ahead of the tip.
far :: Context -> IO Word64
far devnet = (+ 100_000) <$> tipSlot devnet

{- | Two chained payments back to the wallet, bounded (exclusively) at
the slot given.
-}
chained :: Context -> Outputs -> Word64 -> [ConwayTx]
chained devnet held bound = chainOf devnet held [bound, bound]

{- | Chained payments back to the wallet, one per bound given: the first
spends every output held, each later one the only output before it;
one ada fee each, each bounded (exclusively) at its own slot.
-}
chainOf :: Context -> Outputs -> [Word64] -> [ConwayTx]
chainOf devnet held = go (map fst held) (foldMap ((^. valueTxOutL) . snd) held)
  where
    go _ _ [] = []
    go spent value (bound : bounds) =
        let paid = value <-> inject fee
            body = payment devnet spent bound [paid]
        in  body : go [TxIn (txIdTx body) (TxIx 0)] paid bounds

-- | A payment back to the wallet: these inputs, one output per value.
payment :: Context -> [TxIn] -> Word64 -> [MaryValue] -> ConwayTx
payment devnet spent bound paid =
    mkBasicTx
        ( mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList spent
            & outputsTxBodyL
                .~ StrictSeq.fromList
                    [mkBasicTxOut (walletAddr (contextWallet devnet)) v | v <- paid]
            & feeTxBodyL .~ fee
            & vldtTxBodyL .~ ValidityInterval SNothing (SJust (SlotNo bound))
        )

fee :: Coin
fee = Coin 1_000_000

-- ---------------------------------------------------------
-- The archive and the receipt
-- ---------------------------------------------------------

archivedTransactionCount :: Context -> IO Int
archivedTransactionCount devnet =
    length . concatMap archivedTransactions . archiveBlocks
        <$> facadeArchive (contextFacade devnet)

-- | The (slot, block hash) of every block of the archive that carries the identity.
blocksCarrying :: Context -> Text -> IO [(Integer, Text)]
blocksCarrying devnet identity = do
    archive <- facadeArchive (contextFacade devnet)
    pure
        [ ( fromIntegral (unSlotNo (archivedSlot block))
          , hashOf (archivedPoint block)
          )
        | block <- archiveBlocks archive
        , tx <- archivedTransactions block
        , identityText (archivedId tx) == identity
        ]

archivedIdentities :: Context -> IO (Set.Set Text)
archivedIdentities devnet = do
    archive <- facadeArchive (contextFacade devnet)
    pure $
        Set.fromList
            [ identityText (archivedId tx)
            | block <- archiveBlocks archive
            , tx <- archivedTransactions block
            ]

-- | The archive's spelling of an identity: lowercase hex, as Koios names it.
identityText :: TxId -> Text
identityText = txIdHex

-- | The block hash of an archived point, in hex.
hashOf :: HeaderPoint -> Text
hashOf = \case
    Chain.BlockPoint _ (OneEraHash header) -> hexOf (SBS.fromShort header)
    Chain.GenesisPoint -> ""

hexOf :: ByteString -> Text
hexOf = TE.decodeUtf8 . B16.encode

fieldAt :: Text -> Aeson.Value -> Maybe Aeson.Value
fieldAt name = \case
    Aeson.Object o -> KeyMap.lookup (Key.fromText name) o
    _ -> Nothing

textAt :: Text -> Aeson.Value -> Maybe Text
textAt name v = case fieldAt name v of
    Just (Aeson.String t) -> Just t
    _ -> Nothing

integerAt :: Text -> Aeson.Value -> Maybe Integer
integerAt name v = case fieldAt name v of
    Just (Aeson.Number n) -> Just (round n)
    _ -> Nothing

pointOf :: Aeson.Value -> Maybe (Integer, Text)
pointOf entry = do
    point <- fieldAt "chainPoint" entry
    (,) <$> integerAt "slot" point <*> textAt "blockHash" point

transactionsOf :: Aeson.Value -> [Aeson.Value]
transactionsOf v = case fieldAt "transactions" v of
    Just (Aeson.Array xs) -> toList xs
    _ -> []

-- | How many submissions the facade has received so far.
markPosted :: Context -> IO Int
markPosted devnet = length <$> contextPosted devnet

-- | The submissions the facade received after the mark, in order.
postedSince :: Context -> Int -> IO [Posted]
postedSince devnet mark = drop mark <$> contextPosted devnet

{- | The submissions are exactly one accepted post for each identity, in the
order of the identities, and no other.
-}
oncePerIdentity :: [ByteString] -> [Posted] -> Bool
oncePerIdentity identities posted =
    [(hexOf identity, 200) | identity <- identities]
        == [(postedIdentity p, postedStatus p) | p <- posted]

-- | The steps a write's receipt lists, in the order they were sent.
submissionSteps :: Aeson.Value -> [Aeson.Value]
submissionSteps v = case fieldAt "submissions" v of
    Just (Aeson.Array xs) -> toList xs
    _ -> []

-- | A registry whose state validator accepts everything, for a refusal by the node alone.
acceptAllBlueprint :: Aeson.Value
acceptAllBlueprint =
    Aeson.object
        [ "preamble"
            Aeson..= Aeson.object
                [ "title" Aeson..= ("synthetic" :: Text)
                , "plutusVersion" Aeson..= ("v3" :: Text)
                ]
        , "validators"
            Aeson..= [validator "singular_state.singular_state.spend" 1]
        , "definitions" Aeson..= Aeson.object []
        ]
  where
    validator :: Text -> Int -> Aeson.Value
    validator title arity =
        let code = unitProgram arity
        in  Aeson.object
                [ "title" Aeson..= title
                , "redeemer" Aeson..= Aeson.object ["schema" Aeson..= Aeson.object []]
                , "hash"
                    Aeson..= TE.decodeUtf8
                        (B16.encode (scriptHashBytes (computeScriptHash code)))
                , "compiledCode"
                    Aeson..= TE.decodeUtf8 (B16.encode (SBS.fromShort code))
                ]

strangerKey :: SignKeyDSIGN Ed25519DSIGN
strangerKey = mkSignKey "e2e-submit-stranger-key-00000001"

-- | The application these rows create a registry for: a script that accepts everything.
standInScript :: Script ConwayEra
standInScript = scriptFromBytes "application stand-in" (unitProgram 1)

-- | The policy of the stand-in application, as the command line names it.
policyHex :: String
policyHex =
    Text.unpack
        ( TE.decodeUtf8
            (B16.encode (scriptHashBytes (computeScriptHash (unitProgram 1))))
        )

{- | The program of the row: the commands hosting the stand-in application,
which creates its configuration token with the registry.
-}
standInHost :: Host
standInHost =
    Host
        { hostCreates = True
        , hostScripts = \_ _ _ ->
            Right (PolicyID (hashScript standInScript), [])
        , hostCreation = \_ _ registry -> do
            let script = standInScript
                policy = PolicyID (hashScript script)
                token = configurationTokenName registry
            _ <-
                Tx.payTo'
                    (Addr Testnet (ScriptHashObj (hashScript script)) StakeRefNull)
                    ( MaryValue
                        (Coin 0)
                        (MultiAsset (Map.singleton policy (Map.singleton token 1)))
                    )
                    (BuiltinData (PLC.Constr 0 []))
            Tx.mint policy (Map.singleton token 1) (BuiltinData (PLC.List []))
            Tx.attachScript script
        , hostInspects = releaseInspects
        , hostFold = \_ _ _ -> pure (Left "this row folds nothing")
        }
