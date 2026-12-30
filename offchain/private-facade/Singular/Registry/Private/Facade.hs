{-# LANGUAGE DataKinds #-}

{- | CI/test-only Koios facade over a generated ledger. Every read is from
LSQ or the full-block source archive. The server imports no terminal receipt,
registry interpretation or acceptance oracle. Only this private composition
receives a node socket; its clients use the normal shared HTTP client.
-}
module Singular.Registry.Private.Facade
    ( Facade (..)
    , GenesisFunding (..)
    , ProtocolStart (..)
    , HeaderPoint
    , SlotLocator
    , networkLocator
    , archiveAnswer
    , withGeneratedFacade
    , withGeneratedFacadeAt
    , withRestartableGeneratedFacade
    ) where

import Cardano.Chain.Common (decodeAddressBase58)
import Cardano.Chain.Slotting (EpochSlots (..))
import Cardano.Ledger.Address
    ( AccountAddress (..)
    , AccountId (..)
    , Addr (..)
    , BootstrapAddress (..)
    , serialiseAddr
    )
import Cardano.Ledger.Alonzo.Scripts
    ( plutusScriptBinary
    , plutusScriptLanguage
    , toPlutusScript
    )
import Cardano.Ledger.Api.PParams (ppProtocolVersionL)
import Cardano.Ledger.Api.Tx (bodyTxL, mkBasicTx, txIdTx)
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
    , referenceScriptTxOutL
    , valueTxOutL
    )
import Cardano.Ledger.BaseTypes
    ( EpochNo (..)
    , ProtVer (..)
    , TxIx (..)
    )
import Cardano.Ledger.Binary
    ( DecoderError
    , decCBOR
    , decodeFullAnnotator
    , getVersion
    , serialize'
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh, hashScript)
import Cardano.Ledger.Hashes (originalBytes)
import Cardano.Ledger.Mary.Value
    ( MaryValue (..)
    , MultiAsset (..)
    , PolicyID (..)
    )
import Cardano.Ledger.Plutus.Data (Datum (..), binaryDataToData)
import Cardano.Ledger.Plutus.Language
    ( Language (..)
    , PlutusBinary (..)
    )
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Node.Client.E2E.Devnet (withCardanoNode)
import Cardano.Node.Client.E2E.Governance (ensurePV11)
import Cardano.Node.Client.E2E.Setup (genesisAddr, genesisSignKey)
import Cardano.Node.Client.N2C.ChainSync
    ( Fetched (..)
    , HeaderPoint
    , mkChainSyncN2C
    , runChainSyncN2C
    )
import Cardano.Node.Client.N2C.Connection
    ( newLSQChannel
    , newLTxSChannel
    , runNodeClient
    )
import Cardano.Node.Client.N2C.Submitter (mkN2CSubmitter)
import Cardano.Node.Client.N2C.Types (LSQChannel, LTxSChannel)
import Cardano.Node.Client.Submitter qualified as Node
import Cardano.Node.Client.Types (Block)
import Cardano.Slotting.EpochInfo (epochInfoEpoch)
import Cardano.Slotting.Slot (SlotNo (..))
import Cardano.Tx.Ledger (ConwayTx)
import ChainFollower
    ( Follower (..)
    , Intersector (..)
    , ProgressOrRewind (..)
    )
import Control.Concurrent (threadDelay)
import Control.Concurrent.Async (link, withAsync)
import Control.Exception (Exception, finally, throwIO)
import Control.Monad (unless, void, when)
import Control.Monad qualified
import Control.Tracer (nullTracer)
import Crypto.Hash (Digest, SHA256, hash)
import Data.Aeson
    ( FromJSON
    , Key
    , Value (..)
    , eitherDecodeStrict'
    , encode
    , object
    , toJSON
    , withObject
    , (.:)
    , (.=)
    )
import Data.Aeson.KeyMap qualified as KeyMap
import Data.Aeson.Types (Parser, parseEither)
import Data.ByteArray (convert)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy qualified as LBS
import Data.ByteString.Short qualified as SBS
import Data.CaseInsensitive qualified as CI
import Data.IORef (IORef, atomicModifyIORef', newIORef, readIORef)
import Data.List (isPrefixOf, sortOn)
import Data.Map.Strict qualified as Map
import Data.Maybe (mapMaybe)
import Data.Maybe.Strict (StrictMaybe (..))
import Data.Sequence.Strict qualified as Seq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (decodeUtf8)
import Data.Time.Clock (getCurrentTime)
import Data.Word (Word64)
import GHC.IO.Handle (hDuplicate, hDuplicateTo)
import Lens.Micro ((&), (.~), (^.))
import Network.HTTP.Types
    ( HeaderName
    , Status
    , status200
    , status400
    , status404
    , statusCode
    )
import Network.HTTP.Types.URI (parseQueryText)
import Network.Wai
    ( Application
    , Request
    , rawPathInfo
    , rawQueryString
    , requestHeaders
    , requestMethod
    , responseLBS
    , strictRequestBody
    )
import Network.Wai.Handler.Warp (testWithApplication)
import Ouroboros.Consensus.HardFork.Combinator.AcrossEras
    ( OneEraHash (..)
    )
import Ouroboros.Network.Block qualified as Chain
import Ouroboros.Network.Magic (NetworkMagic (..))
import Ouroboros.Network.Point qualified as Point
import Singular.Registry.NetworkTime
    ( NetworkTime
    , generatedNetworkTime
    , networkEpochInfo
    , slotStartMs
    )
import Singular.Registry.Private.Archive
import Singular.Registry.Private.Codec qualified as Codec
import Singular.Registry.Private.EpochParameters (epochParameters)
import Singular.Registry.Private.Source
import Singular.Registry.Private.TimePublication (publishTime)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.Signing (signTxWithKey, signedTx)
import Singular.Registry.Wait (tryOutcome)
import System.Directory
    ( createDirectoryIfMissing
    , listDirectory
    , removeFile
    , renameFile
    , withCurrentDirectory
    )
import System.Environment (lookupEnv)
import System.FilePath (takeDirectory, (</>))
import System.IO
    ( hClose
    , hFlush
    , hGetBuffering
    , hSetBuffering
    , stderr
    , stdout
    )
import System.Timeout (timeout)
import Text.Read (readMaybe)

data Facade = Facade
    { facadeSettings :: ProviderSettings
    , facadeArchive :: IO Archive
    , facadeSocket :: FilePath
    -- ^ Private independent probes only; never part of ProviderSettings.
    }

{- | Only the private source actor's funding action changes for the retained
genesis-only coverage control. The ledger/node/time parameters stay identical.
-}
data GenesisFunding = FundGenesis | LeaveGenesis
    deriving stock (Eq, Show)

data Server = Server
    { serverLSQ :: LSQChannel
    , serverSubmit :: LTxSChannel
    , serverArchive :: IORef Archive
    , serverGenesis :: ByteString
    , serverGenesisOutputs :: Map.Map TxIn (TxOut ConwayEra)
    , serverTimeRoot :: FilePath
    , serverObserver :: Value -> IO ()
    }

-- This immutable seed is acquired and checked before any funding. Resumed
-- archives never pretend that a later current UTxO is the genesis allocation.
data FacadeSeed = FacadeSeed
    { seedGenesis :: ByteString
    , seedEpochSlots :: EpochSlots
    , seedOutputs :: Map.Map TxIn (TxOut ConwayEra)
    }

withGeneratedFacade
    :: GenesisFunding
    -> FilePath
    -> (Value -> IO ())
    -> (Integer -> Facade -> IO a)
    -> IO a
withGeneratedFacade = withGeneratedFacadeAt ProtocolTen

{- | The protocol version the generated chain is at when the facade starts answering: 10, or 11, where the genesis starts at 11 or the
governance transition of the node client library moves it there from an earlier version.
-}
data ProtocolStart = ProtocolTen | ProtocolEleven
    deriving stock (Eq, Show)

{- | The generated facade of a chain started at the given protocol version. At 11 any transition the genesis needs is enacted
before the facade opens its first session, so nothing it reads or publishes is of the earlier version.
-}
withGeneratedFacadeAt
    :: ProtocolStart
    -> GenesisFunding
    -> FilePath
    -> (Value -> IO ())
    -> (Integer -> Facade -> IO a)
    -> IO a
withGeneratedFacadeAt start funding genesisDirectory observer action =
    withCardanoNode genesisDirectory $ \socket startMs ->
        snd
            <$> withFacadeSession
                start
                funding
                socket
                observer
                Nothing
                (action startMs)

{- | Bring the chain of the node at the socket to protocol 11, over a connection of its own that is closed before the facade's session opens. A
chain whose genesis starts at 11 is left alone; any other goes through the governance transition of the library's development harness.
-}
reachProtocolEleven :: FilePath -> IO ()
reachProtocolEleven socket = do
    lsq <- newLSQChannel 16
    submit <- newLTxSChannel 16
    withAsync
        (closedConnection =<< runNodeClient (NetworkMagic 42) socket lsq submit)
        $ \connection -> do
            link connection
            -- the harness reads its parameter fixture by a path relative to the working directory: the packaged one is supplied by name
            root <-
                lookupEnv "E2E_PV11_FIXTURE_ROOT"
                    >>= maybe
                        ( fail
                            "the protocol-11 transition needs E2E_PV11_FIXTURE_ROOT, the directory holding e2e-test/fixtures/pparams-pv11-mainnet.json"
                        )
                        pure
            withCurrentDirectory
                root
                (void (withStandardOutputOnError (ensurePV11 lsq submit)))

{- | Run an action whose progress lines go to standard output with that output on standard error instead: the first line of this program's
standard output is its settings, and the harness that enacts the transition prints its progress before them.
-}
withStandardOutputOnError :: IO a -> IO a
withStandardOutputOnError action = do
    hFlush stdout
    mode <- hGetBuffering stdout
    saved <- hDuplicate stdout
    hDuplicateTo stderr stdout
    -- restoring the handle resets its buffering to the default of its device, so the mode it had is set again: a settings line written
    -- afterwards must reach a reader while the process runs
    action
        `finally` ( hFlush stdout
                        >> hDuplicateTo saved stdout
                        >> hClose saved
                        >> hSetBuffering stdout mode
                  )

{- | Explicit test-only restart experiment. The outer node/genesis owner spans
sequential facade sessions. A numbered pause closes and joins HTTP, LSQ and
chain-sync before acknowledgement; resume replays the restarted node from
origin with the original checked genesis seed. Unexpected transport failures
still propagate through links. No detached watcher or exception retry exists.
The shell controller must join its replacement node before ending this owner.
-}
withRestartableGeneratedFacade
    :: GenesisFunding
    -> FilePath
    -> FilePath
    -> Int
    -> (Value -> IO ())
    -> (Integer -> Bool -> Facade -> IO ())
    -> IO ()
withRestartableGeneratedFacade funding genesisDirectory control resumeMicros observer action = do
    createDirectoryIfMissing True control
    existing <- listDirectory control
    unless (null existing) (fail "restart control directory is not fresh")
    unless
        (resumeMicros > 0)
        (fail "restart resume deadline must be positive")
    withCardanoNode genesisDirectory $ \socket startMs -> do
        let session number previous = do
                let first = number == (0 :: Int)
                (seed, ()) <-
                    withFacadeSession
                        ProtocolTen
                        (if first then funding else LeaveGenesis)
                        socket
                        observer
                        previous
                        $ \facade -> do
                            action startMs first facade
                            marker ("ready." <> show number)
                            request 900_000_000 ("pause." <> show (number + 1))
                -- withFacadeSession has returned: all its brackets are joined.
                marker ("paused." <> show (number + 1))
                request resumeMicros ("resume." <> show (number + 1))
                session (number + 1) (Just seed)
        session 0 Nothing
  where
    marker name = do
        let path = control </> name
        BS.writeFile (path <> ".tmp") (BC.pack (name <> "\n"))
        renameFile (path <> ".tmp") path
        observer
            (object ["kind" .= ("facade-control" :: Text), "transition" .= name])
    request deadline expected = do
        let await = do
                names <- listDirectory control
                let requests =
                        filter
                            (\name -> "pause." `isPrefixOf` name || "resume." `isPrefixOf` name)
                            names
                unless (all (== expected) requests) $
                    fail
                        ("stale, duplicate or out-of-order facade request: " <> show requests)
                if expected `elem` requests
                    then removeFile (control </> expected)
                    else threadDelay 20_000 >> await
        timeout deadline await
            >>= maybe (fail ("missing facade request: " <> expected)) pure

withFacadeSession
    :: ProtocolStart
    -> GenesisFunding
    -> FilePath
    -> (Value -> IO ())
    -> Maybe FacadeSeed
    -> (Facade -> IO a)
    -> IO (FacadeSeed, a)
withFacadeSession start funding socket observer previous action = do
    lsq <- newLSQChannel 16
    submit <- newLTxSChannel 16
    -- Real LSQ and full-block following must coexist with the HTTP server.
    -- This session owns both children; linked failure is fatal and each
    -- withAsync cancels and joins its child before the next session starts.
    withAsync
        (closedConnection =<< runNodeClient (NetworkMagic 42) socket lsq submit)
        $ \connection -> do
            link connection
            initial <- withinStartup (readLedgerSource lsq)
            seed <- case previous of
                Just checked -> pure checked
                Nothing -> do
                    genesis <-
                        BS.readFile (takeDirectory socket </> "shelley-genesis.json")
                    byron <- BS.readFile (takeDirectory socket </> "byron-genesis.json")
                    byronValue <- either fail pure (eitherDecodeStrict' byron)
                    security <-
                        parsed
                            ( withObject
                                "Byron genesis"
                                ( \value ->
                                    value .: "protocolConsts"
                                        >>= withObject "Byron protocol constants" (.: "k")
                                )
                            )
                            byronValue
                    unless
                        ( (security :: Integer) > 0
                            && security <= toInteger (maxBound :: Word64) `div` 10
                        )
                        (fail "private facade unsupported Byron security parameter")
                    let event =
                            object
                                [ "kind" .= ("initial-genesis-ledger" :: Text)
                                , "genesisBytes" .= hex genesis
                                , "byronGenesisBytes" .= hex byron
                                , "source" .= sourceValue initial
                                ]
                    observer event
                    validateGenesisUTxO genesis byron initial
                    pure
                        ( FacadeSeed
                            genesis
                            (EpochSlots (fromInteger (security * 10)))
                            (sourceOutputs initial)
                        )
            archive <- newIORef (emptyArchive (seedOutputs seed))
            let timeRoot = takeDirectory socket </> "facade-time"
                server =
                    Server
                        lsq
                        submit
                        archive
                        (seedGenesis seed)
                        (seedOutputs seed)
                        timeRoot
                        observer
            createDirectoryIfMissing True timeRoot
            void (publishTime timeRoot (seedGenesis seed) (timeFactsOf initial))
            withAsync
                ( closedConnection
                    =<< runChainSyncN2C
                        (seedEpochSlots seed)
                        (NetworkMagic 42)
                        socket
                        ( mkChainSyncN2C
                            nullTracer
                            nullTracer
                            (intersector server)
                            [Chain.GenesisPoint]
                        )
                )
                $ \follower -> do
                    link follower
                    withinStartup (awaitArchive server (sourcePoint initial))
                    when (funding == FundGenesis) (bootstrapGenesis server)
                    -- the genesis allocation was observed and validated above, before any transaction of a transition; the blocks of a
                    -- transition are replayed by the follower before the first external reader is told the chain is ready
                    when (start == ProtocolEleven) $ do
                        reachProtocolEleven socket
                        enacted <- withinStartup (readLedgerSource lsq)
                        -- the time source names the protocol version it was taken at, and a read of parameters of another version is refused:
                        -- the source of the chain at 11 replaces the one read before a transition
                        void (publishTime timeRoot (seedGenesis seed) (timeFactsOf enacted))
                        withinStartup (awaitArchive server (sourcePoint enacted))
                    result <- testWithApplication (pure (application server)) $ \port -> do
                        address <-
                            maybe
                                (fail "the facade's own address is not readable")
                                pure
                                ( providerAddress
                                    ("http://127.0.0.1:" <> show port <> "/api/v1")
                                )
                        action
                            Facade
                                { facadeSettings =
                                    ProviderSettings
                                        address
                                        42
                                        Nothing
                                        (Just (timeRoot </> "current"))
                                , facadeArchive = readIORef archive
                                , facadeSocket = socket
                                }
                    pure (seed, result)

-- | A node connection that ended is a failure of what owns it: the error it ended with, or the fact that it closed.
closedConnection :: (Exception e) => Either e a -> IO b
closedConnection =
    either
        throwIO
        (const (fail "private facade source connection closed"))

{- | The genesis allocation has no transaction CBOR. Convert it to actual
confirmed outputs before commands start, through an independent private
actor. The full-block follower observes this transaction itself; no fake
genesis transaction is inserted into tx_info or tx_cbor.
-}
bootstrapGenesis :: Server -> IO ()
bootstrapGenesis server = withinStartup $ do
    let owned =
            Map.filter
                ((== genesisAddr) . (^. addrTxOutL))
                (serverGenesisOutputs server)
        originals = Map.toAscList owned
        total =
            sum
                [ amount
                | (_, output) <- originals
                , let MaryValue (Coin amount) _ = output ^. valueTxOutL
                ]
        fee = 2_000_000
        half = (total - fee) `div` 2
        fundingOutput amount =
            mkBasicTxOut
                genesisAddr
                (MaryValue (Coin amount) (MultiAsset Map.empty))
        transaction =
            signedTx
                ( signTxWithKey
                    genesisSignKey
                    ( mkBasicTx
                        ( mkBasicTxBody
                            & inputsTxBodyL .~ Map.keysSet owned
                            & outputsTxBodyL
                                .~ Seq.fromList [fundingOutput half, fundingOutput (total - fee - half)]
                            & feeTxBodyL .~ Coin fee
                        )
                    )
                )
        identity = txIdTx transaction
    result <-
        Node.submitTx (mkN2CSubmitter (serverSubmit server)) transaction
    case result of
        Node.Rejected reason -> fail ("private genesis funding refused: " <> BC.unpack reason)
        Node.Submitted actual ->
            unless
                (actual == identity)
                (fail "private genesis funding identity mismatch")
    record
        server
        ( object
            [ "kind" .= ("independent-private-funding-actor" :: Text)
            , "transactionId" .= Codec.txIdHex identity
            , "transactionCBOR"
                .= hex (serialize' (eraProtVerHigh @ConwayEra) transaction)
            ]
        )
    let await = do
            archive <- readIORef (serverArchive server)
            current <- readLedgerSource (serverLSQ server)
            let recorded =
                    any
                        ((== identity) . archivedId)
                        [ tx | block <- archiveBlocks archive, tx <- archivedTransactions block
                        ]
                live =
                    all
                        (`Map.member` sourceOutputs current)
                        [TxIn identity (TxIx 0), TxIn identity (TxIx 1)]
            if recorded && live then pure () else threadDelay 20_000 >> await
    await

withinStartup :: IO a -> IO a
withinStartup action =
    timeout 300_000_000 action
        >>= maybe (fail "private facade startup bound expired") pure

{- | Wait until the archive holds a block at this ledger point or a later one.
A listing is read from the ledger and the bytes of the transactions from the
archive, which follows it: a client reads an output's creating transaction
right after seeing it listed.
-}
awaitArchive :: Server -> Chain.Point Block -> IO ()
awaitArchive server point = do
    blocks <- archiveBlocks <$> readIORef (serverArchive server)
    let wanted = case Chain.pointSlot point of
            Point.Origin -> SlotNo 0
            Point.At slot -> slot
    if any ((>= wanted) . archivedSlot) blocks
        then pure ()
        else threadDelay 20_000 >> awaitArchive server point

intersector :: Server -> Intersector HeaderPoint SlotNo Fetched
intersector server = scope
  where
    scope =
        Intersector
            { intersectFound = \point -> do
                updateArchive server (rollbackArchive point)
                pure follow
            , intersectNotFound = pure (scope, [Chain.GenesisPoint])
            }
    follow =
        Follower
            { rollForward = \fetched _ -> do
                updateArchive server (appendFetched fetched)
                blocks <- archiveBlocks <$> readIORef (serverArchive server)
                case reverse blocks of
                    block : _ -> do
                        value <- blockValue block
                        record
                            server
                            ( object
                                [ "kind" .= ("chain-sync-full-block" :: Text)
                                , "block" .= value
                                ]
                            )
                    [] -> fail "private facade: missing appended block"
                pure follow
            , rollBackward = \point -> do
                updateArchive server (rollbackArchive point)
                record
                    server
                    ( object
                        ["kind" .= ("chain-sync-rollback" :: Text), "point" .= show point]
                    )
                pure (Progress follow)
            }

updateArchive
    :: Server -> (Archive -> Either ArchiveFailure Archive) -> IO ()
updateArchive server change = do
    result <- atomicModifyIORef' (serverArchive server) $ \archive -> case change archive of
        Left failure -> (archive, Left failure)
        Right updated -> (updated, Right ())
    either throwIO pure result

-- The new private node admits no transaction until the HTTP callback starts.
-- Check the initial source against the generated genesis before following
-- from origin; a pre-spent or invented seed cannot enter this archive.
validateGenesisUTxO
    :: ByteString -> ByteString -> LedgerSource -> IO ()
validateGenesisUTxO genesis byron source = do
    value <- either fail pure (eitherDecodeStrict' genesis)
    shelleyFunds <-
        parsed (withObject "generated genesis" (.: "initialFunds")) value
    byronValue <- either fail pure (eitherDecodeStrict' byron)
    byronFunds <-
        parsed
            (withObject "generated Byron genesis" (.: "nonAvvmBalances"))
            byronValue
    initialByron <-
        traverse
            ( \(address, amount) -> do
                decoded <- either (fail . show) pure (decodeAddressBase58 address)
                quantity <-
                    maybe
                        (fail "invalid Byron genesis allocation")
                        pure
                        (readMaybe (Text.unpack amount))
                pure
                    ( hex (serialiseAddr (AddrBootstrap (BootstrapAddress decoded)))
                    , quantity
                    )
            )
            (Map.toAscList (byronFunds :: Map.Map Text Text))
    let expected =
            Map.union
                (shelleyFunds :: Map.Map Text Integer)
                (Map.fromList initialByron)
    let outputs = Map.elems (sourceOutputs source)
        actual =
            Map.fromList
                [ (hex (serialiseAddr (output ^. addrTxOutL)), amount)
                | output <- outputs
                , let MaryValue (Coin amount) _ = output ^. valueTxOutL
                ]
        plain output = case ( output ^. valueTxOutL
                            , output ^. datumTxOutL
                            , output ^. referenceScriptTxOutL
                            ) of
            (MaryValue _ (MultiAsset assets), NoDatum, SNothing) -> Map.null assets
            _ -> False
    unless
        ( actual == expected
            && length outputs == Map.size actual
            && all plain outputs
        )
        ( fail
            ( "private facade initial UTxO differs from generated genesis: expected="
                <> show expected
                <> "; actual="
                <> show actual
            )
        )

application :: Server -> Application
application server request reply = do
    body <- LBS.toStrict <$> strictRequestBody request
    outcome <- tryOutcome (answer server request body)
    let (status, headers, bytes, source) = case outcome of
            Right result -> result
            Left failure ->
                ( status400
                , []
                , encode (object ["sourceFailure" .= show failure])
                , Null
                )
        event =
            object
                [ "kind" .= ("http-ledger-exchange" :: Text)
                , "method" .= decodeUtf8 (requestMethod request)
                , "path" .= decodeUtf8 (rawPathInfo request)
                , "query" .= decodeUtf8 (rawQueryString request)
                , "publicRequestHeaders"
                    .= [ (decodeUtf8 (CI.original key), decodeUtf8 value)
                       | (key, value) <- requestHeaders request
                       , key `notElem` ["authorization", "cookie"]
                       ]
                , "requestBytes" .= hex body
                , "requestSha256" .= digest body
                , "status" .= statusCode status
                , "declaredResponseHeaders"
                    .= [ (decodeUtf8 (CI.original key), decodeUtf8 value)
                       | (key, value) <- ("content-type", "application/json") : headers
                       ]
                , "responseBytes" .= hex (LBS.toStrict bytes)
                , "responseSha256" .= digest (LBS.toStrict bytes)
                , "source" .= source
                , "sourceSha256" .= digest (LBS.toStrict (encode source))
                ]
    record server event
    reply
        ( responseLBS
            status
            (("content-type", "application/json") : headers)
            bytes
        )

answer
    :: Server
    -> Request
    -> ByteString
    -> IO (Status, [(HeaderName, ByteString)], LBS.ByteString, Value)
answer server request body
    | rawPathInfo request == "/api/v1/genesis"
    , requestMethod request == "GET" = do
        genesis <-
            either fail pure (eitherDecodeStrict' (serverGenesis server))
        magic <-
            parsed (withObject "generated genesis" (.: "networkMagic")) genesis
        let value = [object ["networkmagic" .= (magic :: Word64)]]
        pure (status200, [], encode value, genesis)
    | rawPathInfo request == "/api/v1/submittx"
    , requestMethod request == "POST" = do
        transaction <-
            either
                (fail . show)
                pure
                ( decodeFullAnnotator
                    (eraProtVerHigh @ConwayEra)
                    "private submitted Conway transaction"
                    decCBOR
                    (LBS.fromStrict body)
                    :: Either DecoderError ConwayTx
                )
        result <-
            Node.submitTx (mkN2CSubmitter (serverSubmit server)) transaction
        let (status, value) = case result of
                Node.Submitted identity -> (status200, toJSON (Codec.txIdHex identity))
                Node.Rejected reason ->
                    ( status400
                    , -- the submission API's own answer to a node's validation verdict, as
                      -- the Koios submitter classifies it (singular#883)
                      object
                        [ "tag" .= ("TxSubmitFail" :: Text)
                        , "contents"
                            .= object
                                [ "tag" .= ("TxCmdTxSubmitValidationError" :: Text)
                                , "contents" .= decodeUtf8 reason
                                ]
                        ]
                    )
        pure
            ( status
            , []
            , encode value
            , object
                [ "kind" .= ("actual-node-submission" :: Text)
                , "transactionId" .= Codec.txIdHex (txIdTx transaction)
                , "transactionCBOR" .= hex body
                , "result" .= value
                ]
            )
    | requestMethod request == "POST"
    , rawPathInfo request
        `elem` ["/api/v1/tx_info", "/api/v1/tx_cbor", "/api/v1/tx_status"] =
        answerArchive server request body
    | requestMethod request == "POST"
    , rawPathInfo request
        `elem` ["/api/v1/address_utxos", "/api/v1/asset_utxos"] =
        answerOutputs server request body
    | requestMethod request == "GET"
    , rawPathInfo request == "/api/v1/policy_asset_list" =
        answerPolicyAssets server request
    | requestMethod request == "POST"
    , rawPathInfo request
        `elem` ["/api/v1/reference_script_utxos", "/api/v1/utxo_info"] =
        answerCarriers server request body
    | requestMethod request == "POST"
    , rawPathInfo request == "/api/v1/asset_info" =
        answerAssetInfo server body
    | otherwise = do
        source <- readLedgerSource (serverLSQ server)
        -- Publish from the HTTP request's own fresh acquired ledger facts.
        -- This keeps time refresh out of the full-block follower's critical
        -- path: each block must not wait on a second multi-query LSQ session.
        void
            ( publishTime
                (serverTimeRoot server)
                (serverGenesis server)
                (timeFactsOf source)
            )
        archive <- readIORef (serverArchive server)
        context <- networkTimeFrom server (timeFactsOf source)
        let json value = pure (status200, [], encode value, sourceValue source)
            archiveRows blocks values = do
                blockValues <-
                    traverse
                        blockValue
                        ( Map.elems
                            (Map.fromList [(archivedHeight block, block) | block <- blocks])
                        )
                rowsFrom
                    ( object
                        [ "ledger" .= sourceValue source
                        , "blocks" .= blockValues
                        ]
                    )
                    values
            rowsFrom origin values = do
                (headers, value) <- paged request values
                pure
                    ( status200
                    , headers
                    , encode value
                    , origin
                    )
            material =
                [ (block, tx)
                | block <- archiveBlocks archive
                , tx <- archivedTransactions block
                ]
        case (requestMethod request, rawPathInfo request) of
            ("GET", "/api/v1/tip") -> case (sourcePoint source, sourceBlockNo source) of
                ( point@(Chain.BlockPoint slot _)
                    , Point.At (Chain.BlockNo height)
                    ) -> do
                        let EpochNo epoch = sourceEpoch source
                        header <- pointHash point
                        seconds <- slotSeconds context slot
                        json
                            ( toJSON
                                [ object
                                    [ "abs_slot" .= slot
                                    , "hash" .= header
                                    , "block_height" .= height
                                    , "epoch_no" .= epoch
                                    , "block_time" .= seconds
                                    ]
                                ]
                            )
                _ -> fail "private facade raw ledger has no actual block"
            ("GET", "/api/v1/cli_protocol_params") -> json (toJSON (sourceParameters source))
            ("GET", "/api/v1/epoch_params") -> do
                selected <- requiredQuery "_epoch_no" request
                let EpochNo epoch = sourceEpoch source
                unless
                    (readMaybe (Text.unpack selected) == Just epoch)
                    (fail "private facade has no historical epoch parameters")
                json (toJSON [epochParameters (sourceParameters source)])
            ("GET", "/api/v1/asset_txs") -> do
                policy <- requiredQuery "_asset_policy" request
                name <- requiredQuery "_asset_name" request
                values <-
                    traverse
                        ( \(block, tx) -> do
                            epoch <- epochFor context (archivedSlot block)
                            pure
                                ( object
                                    [ "tx_hash" .= Codec.txIdHex (archivedId tx)
                                    , "block_height" .= archivedHeight block
                                    , "epoch_no" .= epoch
                                    ]
                                )
                        )
                        ( sortOn
                            (\(block, tx) -> (archivedHeight block, Codec.txIdHex (archivedId tx)))
                            [ (block, tx)
                            | (block, tx) <- material
                            , any
                                (\output -> matchesAsset output [policy, name])
                                (Map.elems (archivedInputs tx) <> map snd (archivedBodyOutputs tx))
                            ]
                        )
                archiveRows (archiveBlocks archive) values
            ("POST", "/api/v1/account_info") -> do
                asked <- jsonField "_stake_addresses" body
                accounts <-
                    traverse
                        (either (fail . Text.unpack) pure . Codec.parseRewardAccount)
                        (asked :: [Text])
                (registrationPoint, registrations) <-
                    readRegistrations
                        (serverLSQ server)
                        ( Set.fromList
                            [credential | AccountAddress _ (AccountId credential) <- accounts]
                        )
                let value =
                        toJSON
                            [ object
                                [ "stake_address" .= Codec.renderRewardAccount account
                                , "status"
                                    .= ( if Map.member credential registrations
                                            then "registered"
                                            else "not registered" :: Text
                                       )
                                ]
                            | account@(AccountAddress _ (AccountId credential)) <- accounts
                            ]
                pure
                    ( status200
                    , []
                    , encode value
                    , object
                        [ "ledger" .= sourceValue source
                        , "registrationPoint" .= show registrationPoint
                        , "registrationCredentials"
                            .= [ show credential | AccountAddress _ (AccountId credential) <- accounts
                               ]
                        , "registrationRewards"
                            .= [ (show credential, reward)
                               | (credential, reward) <- Map.toAscList registrations
                               ]
                        ]
                    )
            _ ->
                pure
                    ( status404
                    , []
                    , encode ("private facade endpoint is not mapped" :: Text)
                    , Null
                    )

genesisReference :: TxIn -> Text
genesisReference (TxIn identity (TxIx index)) =
    Codec.txIdHex identity <> "#" <> Text.pack (show index)

{- | Reference-script carriers and output liveness from the whole current
UTxO at one acquired point. A carrier's hash is computed from the script it
carries; an output that is not current but was produced by an archived
transaction is reported spent.
-}
answerCarriers
    :: Server
    -> Request
    -> ByteString
    -> IO (Status, [(HeaderName, ByteString)], LBS.ByteString, Value)
answerCarriers server request body = do
    source <- readOutputSourceFacts (serverLSQ server)
    awaitArchive server (outputSourcePoint source)
    archive <- readIORef (serverArchive server)
    let current = outputSourceOutputs source
        origin extent =
            object
                [ "point" .= show (outputSourcePoint source)
                , "queriedExtent" .= extent
                ]
    case rawPathInfo request of
        "/api/v1/reference_script_utxos" -> do
            asked <- jsonField "_script_hashes" body
            let rows =
                    [ object
                        [ "script_hash"
                            .= Codec.policyHex (PolicyID (hashScript @ConwayEra script))
                        , "tx_hash" .= Codec.txIdHex identity
                        , "tx_index" .= index
                        ]
                    | (TxIn identity (TxIx index), output) <- Map.toAscList current
                    , SJust script <- [output ^. referenceScriptTxOutL]
                    , Codec.policyHex (PolicyID (hashScript @ConwayEra script))
                        `elem` (asked :: [Text])
                    ]
            (headers, value) <- paged request rows
            pure
                ( status200
                , headers
                , encode value
                , origin
                    (object ["query" .= ("GetUTxOWhole" :: Text), "scriptHashes" .= asked])
                )
        "/api/v1/utxo_info" -> do
            asked <- jsonField "_utxo_refs" body
            let byText pairs = Map.fromList [(genesisReference r, (r, o)) | (r, o) <- pairs]
                live = byText (Map.toAscList current)
                produced =
                    byText
                        [ pair
                        | block <- archiveBlocks archive
                        , tx <- archivedTransactions block
                        , pair <- archivedBodyOutputs tx
                        ]
                row named = case Map.lookup named live of
                    Just (reference, output) ->
                        Just (withSpent False (outputValue False reference output))
                    Nothing ->
                        ( \(reference, output) -> withSpent True (outputValue False reference output)
                        )
                            <$> Map.lookup named produced
            pure
                ( status200
                , []
                , encode (mapMaybe row (asked :: [Text]))
                , origin
                    (object ["query" .= ("GetUTxOWhole" :: Text), "references" .= asked])
                )
        _ -> fail "private facade carrier endpoint is not mapped"
  where
    withSpent spent value = case value of
        Object fields -> Object (KeyMap.insert "is_spent" (Bool spent) fields)
        other -> other

{- | An asset's mints and burns from the confirmed full-block archive: the
latest transaction that minted it, its supply, and the counts. No row for
an asset no archived transaction minted.
-}
answerAssetInfo
    :: Server
    -> ByteString
    -> IO (Status, [(HeaderName, ByteString)], LBS.ByteString, Value)
answerAssetInfo server body = do
    archive <- readIORef (serverArchive server)
    asked <- jsonField "_asset_list" body
    let changes =
            [ (archivedHeight block, archivedId tx, quantity)
            | block <- archiveBlocks archive
            , tx <- archivedTransactions block
            , archivedValid tx
            , let quantity = mintedOf (asked :: [[Text]]) tx
            , quantity /= 0
            ]
        minted = [(height, identity) | (height, identity, q) <- changes, q > 0]
        rows = case (asked, minted) of
            ([[policy, name]], _ : _) ->
                [ object
                    [ "policy_id" .= policy
                    , "asset_name" .= name
                    , "minting_tx_hash" .= Codec.txIdHex (snd (maximum minted))
                    , "total_supply" .= show (sum [q | (_, _, q) <- changes])
                    , "mint_cnt" .= length minted
                    , "burn_cnt" .= length [() | (_, _, q) <- changes, q < 0]
                    ]
                ]
            _ -> []
    pure
        ( status200
        , []
        , encode rows
        , object
            [ "blocks" .= map archivedHeight (archiveBlocks archive)
            , "asset" .= asked
            ]
        )
  where
    mintedOf asked tx = case asked of
        [[policy, name]] -> case decodeArchived tx of
            Right transaction ->
                let MultiAsset assets = transaction ^. bodyTxL . mintTxBodyL
                in  sum
                        [ quantity
                        | (actualPolicy, names) <- Map.toList assets
                        , Codec.policyHex actualPolicy == policy
                        , (actualName, quantity) <- Map.toList names
                        , Codec.assetNameHex actualName == name
                        ]
            Left _ -> 0
        _ -> 0
    decodeArchived tx =
        decodeFullAnnotator
            (eraProtVerHigh @ConwayEra)
            "private archived Conway transaction"
            decCBOR
            (LBS.fromStrict (archivedCBOR tx))
            :: Either DecoderError ConwayTx

{- | Names come from current and historical holdings; burned names remain
listed, as on Koios. The client asks only for asset_name, not supply.
-}
answerPolicyAssets
    :: Server
    -> Request
    -> IO (Status, [(HeaderName, ByteString)], LBS.ByteString, Value)
answerPolicyAssets server request = do
    policy <- requiredQuery "_asset_policy" request
    source <- readOutputSourceFacts (serverLSQ server)
    archive <- readIORef (serverArchive server)
    let historical =
            [ assets
            | block <- archiveBlocks archive
            , tx <- archivedTransactions block
            , archivedValid tx
            , (_, output) <- archivedBodyOutputs tx
            , let MaryValue _ (MultiAsset assets) = output ^. valueTxOutL
            ]
        held =
            [ assets
            | output <- Map.elems (outputSourceOutputs source)
            , let MaryValue _ (MultiAsset assets) = output ^. valueTxOutL
            ]
        names =
            Set.toAscList $
                Set.fromList
                    [ Codec.assetNameHex name
                    | assets <- historical <> held
                    , (actualPolicy, entries) <- Map.toList assets
                    , Codec.policyHex actualPolicy == policy
                    , (name, quantity) <- Map.toList entries
                    , quantity /= 0
                    ]
        origin =
            object
                [ "point" .= show (outputSourcePoint source)
                , "query"
                    .= ("policy names from current and full-block outputs" :: Text)
                , "blocks" .= map archivedHeight (archiveBlocks archive)
                , "outputsCBOR"
                    .= [ object
                            [ "reference" .= show reference
                            , "bytes" .= hex (serialize' (eraProtVerHigh @ConwayEra) output)
                            ]
                       | (reference, output) <- Map.toAscList (outputSourceOutputs source)
                       ]
                ]
    (headers, rows) <-
        paged request [object ["asset_name" .= name] | name <- names]
    pure (status200, headers, encode rows, origin)

-- | Keep current-output provenance to the actual acquired point and UTxO.
answerOutputs
    :: Server
    -> Request
    -> ByteString
    -> IO (Status, [(HeaderName, ByteString)], LBS.ByteString, Value)
answerOutputs server request body = do
    (source, extent) <- case rawPathInfo request of
        "/api/v1/address_utxos" -> do
            names <- jsonField "_addresses" body
            addresses <-
                traverse
                    (either (fail . Text.unpack) pure . Codec.parseAddress)
                    (names :: [Text])
            source <-
                readAddressOutputSourceFacts
                    (serverLSQ server)
                    (Set.fromList addresses)
            pure
                ( source
                , object ["query" .= ("GetUTxOByAddress" :: Text), "addresses" .= names]
                )
        "/api/v1/asset_utxos" -> do
            source <- readOutputSourceFacts (serverLSQ server)
            pure (source, object ["query" .= ("GetUTxOWhole" :: Text)])
        _ -> fail "private facade output endpoint is not mapped"
    awaitArchive server (outputSourcePoint source)
    let outputs = Map.toAscList (outputSourceOutputs source)
    selected <- case rawPathInfo request of
        "/api/v1/address_utxos" -> do
            addresses <- jsonField "_addresses" body
            pure
                [ (reference, output)
                | (reference, output) <- outputs
                , Codec.renderAddress (output ^. addrTxOutL)
                    `elem` (addresses :: [Text])
                ]
        "/api/v1/asset_utxos" -> do
            assets <- jsonField "_asset_list" body
            pure
                [ (reference, output)
                | (reference, output) <- outputs
                , any (matchesAsset output) (assets :: [[Text]])
                ]
        _ -> fail "private facade output endpoint is not mapped"
    let genesisOnly =
            [ reference
            | (reference, _) <- selected
            , Map.member reference (serverGenesisOutputs server)
            ]
        origin =
            object
                [ "point" .= show (outputSourcePoint source)
                , "queriedExtent" .= extent
                , "outputsCBOR"
                    .= [ object
                            [ "reference" .= show reference
                            , "bytes" .= hex (serialize' (eraProtVerHigh @ConwayEra) output)
                            ]
                       | (reference, output) <- outputs
                       ]
                , "unindexedGenesisReferences" .= map genesisReference genesisOnly
                ]
    if null genesisOnly
        then do
            (headers, value) <-
                paged
                    request
                    [outputValue False reference output | (reference, output) <- selected]
            pure (status200, headers, encode value, origin)
        else
            -- These are actual unspent genesis allocations, carried by no
            -- full block. Refuse their indexed coverage explicitly rather
            -- than fabricating transaction CBOR or silently returning empty.
            pure
                ( status400
                , []
                , encode
                    ( "(coverage-incomplete) genesis outputs have no indexed full-block transaction: "
                        <> Text.intercalate ", " (map genesisReference genesisOnly)
                    )
                , origin
                )

{- | These endpoints consume confirmed full-block material only. A fresh
acquisition contributes the time facts that place a block, and only when an
asked transaction is in the archive; it reads no UTxO. Current output
visibility is checked separately by address_utxos.
-}
answerArchive
    :: Server
    -> Request
    -> ByteString
    -> IO (Status, [(HeaderName, ByteString)], LBS.ByteString, Value)
answerArchive server request body = do
    archive <- readIORef (serverArchive server)
    archiveAnswer
        ( networkLocator
            <$> (readTimeSourceFacts (serverLSQ server) >>= networkTimeFrom server)
        )
        archive
        request
        body

{- | The network's own conversions for a slot of the generated chain, from the
time facts a fresh acquisition returned; no UTxO is read for them.
-}
networkTimeFrom :: Server -> TimeSourceFacts -> IO NetworkTime
networkTimeFrom server facts =
    either
        throwIO
        pure
        ( generatedNetworkTime
            42
            ( getVersion
                (pvMajor (timeSourceParameters facts ^. ppProtocolVersionL))
            )
            "private HTTP LSQ"
            (serverGenesis server)
            (timeSourceEraHistory facts)
        )

{- | Where a slot of the chain lies in time: the epoch it belongs to and the
second its slot starts, counted from the Unix epoch. A slot the network cannot
place has no answer.
-}
type SlotLocator = SlotNo -> IO (Word64, Integer)

networkLocator :: NetworkTime -> SlotLocator
networkLocator context slot = do
    epoch <- epochFor context slot
    seconds <- slotSeconds context slot
    pure (epoch, seconds)

{- | The answer of the archive endpoints for the archive and the locator they
are given. The locator is asked only by the endpoints whose rows place a block
in time.
-}
archiveAnswer
    :: IO SlotLocator
    -> Archive
    -> Request
    -> ByteString
    -> IO (Status, [(HeaderName, ByteString)], LBS.ByteString, Value)
archiveAnswer locator archive request body = do
    asked <- jsonField "_tx_hashes" body
    let material =
            [ (block, tx)
            | block <- archiveBlocks archive
            , tx <- archivedTransactions block
            , Codec.txIdHex (archivedId tx) `elem` (asked :: [Text])
            ]
        blocks = case rawPathInfo request of
            "/api/v1/tx_status" -> archiveBlocks archive
            _ -> map fst material
    originValues <-
        traverse
            blockValue
            ( Map.elems
                (Map.fromList [(archivedHeight block, block) | block <- blocks])
            )
    let origin = object ["blocks" .= originValues]
        rows values = do
            (headers, value) <- paged request values
            pure (status200, headers, encode value, origin)
    case rawPathInfo request of
        "/api/v1/tx_info" -> do
            placed <- placedBlocks locator material
            rows
                [ transactionValueWith
                    ["epoch_no" .= epoch, "tx_timestamp" .= seconds]
                    blockHashText
                    block
                    tx
                | ((block, tx), (blockHashText, epoch, seconds)) <- zip material placed
                ]
        "/api/v1/tx_cbor" -> do
            placed <- placedBlocks locator material
            rows
                [ object
                    [ "tx_hash" .= Codec.txIdHex (archivedId tx)
                    , "cbor" .= hex (archivedCBOR tx)
                    , "valid_contract" .= archivedValid tx
                    , "block_hash" .= blockHashText
                    , "block_height" .= archivedHeight block
                    , "epoch_no" .= epoch
                    , "absolute_slot" .= archivedSlot block
                    , "tx_timestamp" .= seconds
                    ]
                | ((block, tx), (blockHashText, epoch, seconds)) <- zip material placed
                ]
        "/api/v1/tx_status" -> do
            let latest = maximum (0 : map archivedHeight (archiveBlocks archive))
            pure
                ( status200
                , []
                , encode
                    [ object
                        [ "tx_hash" .= identity
                        , "num_confirmations" .= case [ latest - archivedHeight block + 1
                                                      | (block, tx) <- material
                                                      , Codec.txIdHex (archivedId tx) == identity
                                                      ] of
                            count : _ -> Just count
                            [] -> Nothing
                        ]
                    | identity <- asked
                    ]
                , origin
                )
        _ -> fail "private facade archive endpoint is not mapped"

-- | The second a slot starts, counted from the Unix epoch, as the network places it.
slotSeconds :: NetworkTime -> SlotNo -> IO Integer
slotSeconds context slot = do
    milliseconds <- either throwIO pure (slotStartMs context slot)
    pure (milliseconds `div` 1000)

epochFor :: NetworkTime -> SlotNo -> IO Word64
epochFor context slot = do
    EpochNo epoch <-
        either
            (fail . Text.unpack)
            pure
            (epochInfoEpoch (networkEpochInfo context) slot)
    pure epoch

record :: Server -> Value -> IO ()
record server value = do
    now <- getCurrentTime
    let observed = case value of
            Object fields -> Object (KeyMap.insert "observedAt" (toJSON now) fields)
            other -> other
    -- the launcher keeps nothing of what it records: the observer writes each event out as it happens, and holding them as well made its heap grow with
    -- the work done (a batch measurement of ten minutes recorded a gigabyte)
    serverObserver server observed

parsed :: (Value -> Parser a) -> Value -> IO a
parsed parser = either fail pure . parseEither parser

jsonField :: (FromJSON a) => Key -> ByteString -> IO a
jsonField field bytes =
    either fail pure (eitherDecodeStrict' bytes)
        >>= parsed (withObject "Koios request" (.: field))

requiredQuery :: Text -> Request -> IO Text
requiredQuery field request =
    maybe
        (fail ("missing query " <> Text.unpack field))
        pure
        (Control.Monad.join (lookup field (queryText request)))

queryText :: Request -> [(Text, Maybe Text)]
queryText = parseQueryText . rawQueryString

paged :: Request -> [Value] -> IO ([(HeaderName, ByteString)], Value)
paged request values = do
    let number field defaultValue = case Control.Monad.join (lookup field (queryText request)) of
            Nothing -> pure defaultValue
            Just text ->
                maybe (fail "invalid page extent") pure (readMaybe (Text.unpack text))
    offset <- number "offset" 0
    limit <- number "limit" (length values)
    unless (offset >= 0 && limit >= 0) (fail "negative page extent")
    let selected = take limit (drop offset values)
        spanText =
            if null selected
                then "*"
                else show offset <> "-" <> show (offset + length selected - 1)
    pure
        ( [("content-range", BC.pack (spanText <> "/" <> show (length values)))]
        , toJSON selected
        )

matchesAsset :: TxOut ConwayEra -> [Text] -> Bool
matchesAsset output [policy, name] = case output ^. valueTxOutL of
    MaryValue _ (MultiAsset assets) ->
        or
            [ Codec.policyHex actualPolicy == policy
                && Codec.assetNameHex actualName == name
                && quantity /= 0
            | (actualPolicy, names) <- Map.toList assets
            , (actualName, quantity) <- Map.toList names
            ]
matchesAsset _ _ = False

outputValue :: Bool -> TxIn -> TxOut ConwayEra -> Value
outputValue historical (TxIn identity (TxIx index)) output =
    object
        ( [ "tx_hash" .= Codec.txIdHex identity
          , "tx_index" .= index
          , "value" .= amount
          , "asset_list"
                .= [ object
                        [ "policy_id" .= Codec.policyHex policy
                        , "asset_name" .= Codec.assetNameHex name
                        , "quantity" .= quantity
                        ]
                   | (policy, names) <- Map.toAscList assets
                   , (name, quantity) <- Map.toAscList names
                   ]
          , "datum_hash" .= case output ^. datumTxOutL of
                DatumHash hashed -> toJSON hashed
                _ -> Null
          , "inline_datum" .= case output ^. datumTxOutL of
                Datum binary -> object ["bytes" .= hex (originalBytes (binaryDataToData binary))]
                _ -> Null
          , "reference_script" .= case output ^. referenceScriptTxOutL of
                SNothing -> Null
                SJust script -> case toPlutusScript script of
                    Nothing ->
                        object
                            [ "type" .= ("timelock" :: Text)
                            , "hash" .= hashScript @ConwayEra script
                            ]
                    Just plutus ->
                        let PlutusBinary bytes = plutusScriptBinary plutus
                        in  object
                                [ "type" .= case plutusScriptLanguage plutus of
                                    PlutusV1 -> ("plutusV1" :: Text)
                                    PlutusV2 -> "plutusV2"
                                    PlutusV3 -> "plutusV3"
                                    PlutusV4 -> "plutusV4"
                                , "bytes" .= hex (SBS.fromShort bytes)
                                , "hash" .= hashScript @ConwayEra script
                                ]
          ]
            <> if historical
                then
                    [ "payment_addr"
                        .= object ["bech32" .= Codec.renderAddress (output ^. addrTxOutL)]
                    ]
                else ["address" .= Codec.renderAddress (output ^. addrTxOutL)]
        )
  where
    MaryValue (Coin amount) (MultiAsset assets) = output ^. valueTxOutL

-- | The blocks of the rows, placed; the locator is asked only when there is a row.
placedBlocks
    :: IO SlotLocator
    -> [(ArchivedBlock, ArchivedTransaction)]
    -> IO [(Text, Word64, Integer)]
placedBlocks _ [] = pure []
placedBlocks locator material = do
    locate <- locator
    traverse (placeBlock locate . fst) material

{- | The hash of a block with the epoch and the second it starts in, which the
rows naming its transactions carry. A block the locator cannot place has no
answer.
-}
placeBlock
    :: SlotLocator -> ArchivedBlock -> IO (Text, Word64, Integer)
placeBlock locate block = do
    blockHashText <- archivedHash (archivedPoint block)
    (epoch, seconds) <- locate (archivedSlot block)
    pure (blockHashText, epoch, seconds)

-- | What the archive document of a followed block holds for a transaction.
transactionValue
    :: Text -> ArchivedBlock -> ArchivedTransaction -> Value
transactionValue = transactionValueWith []

-- | The transaction as a tx_info row, with the given keys besides its own.
transactionValueWith
    :: [(Key, Value)]
    -> Text
    -> ArchivedBlock
    -> ArchivedTransaction
    -> Value
transactionValueWith extra blockHashText block tx =
    object $
        extra
            <> [ "tx_hash" .= Codec.txIdHex (archivedId tx)
               , "block_height" .= archivedHeight block
               , "block_hash" .= blockHashText
               , "absolute_slot" .= archivedSlot block
               , "inputs"
                    .= [ outputValue True reference output
                       | (reference, output) <- Map.toAscList (archivedInputs tx)
                       ]
               , "reference_inputs"
                    .= [ outputValue True reference output
                       | (reference, output) <- Map.toAscList (archivedReferences tx)
                       ]
               , "outputs"
                    .= [ outputValue True reference output
                       | (reference, output) <- archivedBodyOutputs tx
                       ]
               , "valid_contract" .= archivedValid tx
               ]

blockValue :: ArchivedBlock -> IO Value
blockValue block = do
    blockHashText <- archivedHash (archivedPoint block)
    pure
        ( object
            [ "point" .= show (archivedPoint block)
            , "slot" .= archivedSlot block
            , "height" .= archivedHeight block
            , "block_hash" .= blockHashText
            , "transactions"
                .= [ object
                        [ "material" .= transactionValue blockHashText block tx
                        , "cbor" .= hex (archivedCBOR tx)
                        , "cborSha256" .= digest (archivedCBOR tx)
                        , "collateral"
                            .= [ outputValue True reference output
                               | (reference, output) <- Map.toAscList (archivedCollateral tx)
                               ]
                        ]
                   | tx <- archivedTransactions block
                   ]
            ]
        )

sourceValue :: LedgerSource -> Value
sourceValue source =
    object
        [ "point" .= show (sourcePoint source)
        , "blockNo" .= show (sourceBlockNo source)
        , "epoch" .= sourceEpoch source
        , "protocolParametersCBOR"
            .= hex (serialize' (eraProtVerHigh @ConwayEra) (sourceParameters source))
        , "outputsCBOR"
            .= [ object
                    [ "reference" .= show reference
                    , "bytes" .= hex (serialize' (eraProtVerHigh @ConwayEra) output)
                    ]
               | (reference, output) <- Map.toAscList (sourceOutputs source)
               ]
        , "systemStart" .= show (sourceSystemStart source)
        , "eraHistoryCBOR" .= hex (sourceEraHistory source)
        ]

pointHash :: Chain.Point Block -> IO Text
pointHash point = case point of
    Chain.GenesisPoint -> fail "private facade tip has no block hash"
    Chain.BlockPoint _ (OneEraHash header) -> pure (hex (SBS.fromShort header))

-- | The archived block's hash, as the recorded evidence spells it.
archivedHash :: HeaderPoint -> IO Text
archivedHash point = case point of
    Chain.GenesisPoint -> fail "an archived block has no hash"
    Chain.BlockPoint _ (OneEraHash header) -> pure (hex (SBS.fromShort header))

hex :: ByteString -> Text
hex = decodeUtf8 . B16.encode

digest :: ByteString -> Text
digest bytes = hex (convert (hash bytes :: Digest SHA256))
