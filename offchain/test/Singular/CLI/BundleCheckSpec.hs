{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.BundleCheckSpec
Description : @bundle-check@: the command line, the reads through the provider, the report and the statuses
License     : Apache-2.0

The proofs of @singular bundle-check@ as the holder of an external wallet runs
it before signing: one row per promise the command makes.

* the command line takes the bundle, the node settings (from the line, the
environment or the configuration file) and a receipt file, and refuses a
wallet key, a vault and every flag of another command by name;
* every chain read goes through the ledger provider's session, once, and the
outputs an earlier transaction of the bundle creates are not read from the
chain;
* the report is one JSON value on standard output, written to the receipt file
too, and the status is 0 when every check passes, 1 when one fails and 2 when
no report can be made;
* nothing is submitted and no key is opened.

The chain is the raw chain fixture. The expectations are computed from the
transactions the cases build and from the transactions the fixture applied,
never from what the command prints.
-}
module Singular.CLI.BundleCheckSpec (spec) where

import Control.Exception (finally)
import Control.Monad (forM_)
import Data.Aeson qualified as Aeson
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.Either (isLeft)
import Data.Foldable (toList)
import Data.IORef (IORef, modifyIORef', newIORef, readIORef)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Map.Strict qualified as Map
import Data.Maybe (fromMaybe)
import Data.Sequence.Strict qualified as StrictSeq
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Data.Word (Word64)
import GHC.IO.Handle (hDuplicate, hDuplicateTo)
import Lens.Micro ((&), (.~), (^.))
import System.Directory (doesFileExist)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO
    ( Handle
    , IOMode (WriteMode)
    , hClose
    , hFlush
    , stderr
    , stdout
    , withFile
    )
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , rawDeserialiseSignKeyDSIGN
    )
import Cardano.Ledger.Api.Tx (bodyTxL, mkBasicTx, txIdTx)
import Cardano.Ledger.Api.Tx.Body
    ( ValidityInterval (..)
    , feeTxBodyL
    , inputsTxBodyL
    , mkBasicTxBody
    , outputsTxBodyL
    , vldtTxBodyL
    )
import Cardano.Ledger.Api.Tx.Out (TxOut, mkBasicTxOut)
import Cardano.Ledger.BaseTypes
    ( SlotNo (..)
    , StrictMaybe (..)
    , TxIx (..)
    )
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Ledger.Val (inject)
import Cardano.Tx.Ledger (ConwayTx)
import Control.Tracer (nullTracer)

import Singular.CLI (runCommand)
import Singular.CLI.Command
    ( BundleCheckArgs (..)
    , CLIError (..)
    , Command (..)
    , parseCommand
    , parseInvocationFrom
    , renderCLIError
    )
import Singular.CLI.Session (Env (..))
import Singular.CLI.Sources (Sources (..))
import Singular.Registry.Application (neutralApplication)
import Singular.Registry.Bundle
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Deployment (parseOutRef)
import Singular.Registry.Evidence (NoWitness, unverifiedVerifier)
import Singular.Registry.Ledger (Coin (..), ConwayEra)
import Singular.Registry.LedgerProvider qualified as Cage
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , RawChain
    , advanceChain
    , loseConnection
    , newRawChain
    , rawChainProvider
    , recordTransaction
    )
import Singular.Registry.SessionEvidence (observeProvider)
import Singular.Registry.SyntheticTime (syntheticTime)
import Singular.Registry.TxBuilder.BookingFixture (preprodParams)
import Singular.Registry.Wallet
    ( Wallet
    , bech32Address
    , walletAddr
    , walletFromSignKey
    )

spec :: Spec
spec = describe "checking an unsigned bundle" $ do
    theCommandLine
    theSettings
    theReads
    theReport
    theStatuses

-- ---------------------------------------------------------
-- The command line
-- ---------------------------------------------------------

theCommandLine :: Spec
theCommandLine = describe "the command line" $ do
    it "takes the bundle, the node settings and a receipt file" $
        parseCommand
            ( ["bundle-check", "bundle.json", "--receipt", "report.json"]
                <> nodeSettings
            )
            `shouldBe` Right
                ( BundleCheck
                    BundleCheckArgs
                        { bundleCheckBundlePath = "bundle.json"
                        , bundleCheckProvider = settingsOf
                        , bundleCheckReceipt = Just "report.json"
                        }
                )
    it "takes no receipt file as none" $
        parseCommand (["bundle-check", "bundle.json"] <> nodeSettings)
            `shouldBe` Right
                ( BundleCheck
                    BundleCheckArgs
                        { bundleCheckBundlePath = "bundle.json"
                        , bundleCheckProvider = settingsOf
                        , bundleCheckReceipt = Nothing
                        }
                )
    it "needs the bundle" $
        parseCommand (["bundle-check"] <> nodeSettings)
            `shouldBe` Left (MissingFlag "BUNDLE")
    it "needs the chain url" $
        parseCommand ["bundle-check", "bundle.json", "--network-magic", "42"]
            `shouldBe` Left (MissingFlag "--koios-url")
    it "refuses a second bundle" $
        parseCommand (["bundle-check", "a.json", "b.json"] <> nodeSettings)
            `shouldSatisfy` isLeft
    it "refuses a signer and every flag of another command, naming it"
        $ forM_
            [ "--wallet-skey"
            , "--vault"
            , "--passphrase-fd"
            , "--witnesses"
            , "--blueprint"
            , "--state-dir"
            , "--wallet-address"
            , "--bundle"
            ]
        $ \flag ->
            case parseCommand
                (["bundle-check", "bundle.json", flag, "x"] <> nodeSettings) of
                Right parsed ->
                    expectationFailure (flag <> " was accepted: " <> show parsed)
                Left refusal -> renderCLIError refusal `shouldContain` flag
    it
        "reads no flag of its own: a report flag is not one of the settings"
        $ parseCommand
            ( ["bundle-check", "bundle.json", "--report", "report.json"]
                <> nodeSettings
            )
            `shouldSatisfy` isLeft

-- | The shared invocation reader gives the node settings from the environment and the configuration file.
theSettings :: Spec
theSettings = describe
    "the settings the environment and the configuration file give"
    $ do
        let line = ["bundle-check", "bundle.json"]
            wanted =
                Right
                    ( BundleCheck
                        BundleCheckArgs
                            { bundleCheckBundlePath = "bundle.json"
                            , bundleCheckProvider = settingsOf
                            , bundleCheckReceipt = Nothing
                            }
                    )
            commandOf sources = fmap fst (parseInvocationFrom sources line)
        it "are read from the environment variables" $
            commandOf
                ( Sources
                    [ ("SINGULAR_KOIOS_URL", fixtureUrl)
                    , ("SINGULAR_NETWORK_MAGIC", show (magic :: Int))
                    ]
                    (Right [])
                )
                `shouldBe` wanted
        it "are read from the keys of the configuration file" $
            commandOf
                ( Sources
                    []
                    ( Right
                        [("koios-url", fixtureUrl), ("network-magic", show (magic :: Int))]
                    )
                )
                `shouldBe` wanted
        it "give the line over the environment" $
            fmap
                fst
                ( parseInvocationFrom
                    ( Sources
                        [ ("SINGULAR_KOIOS_URL", "http://other.invalid")
                        , ("SINGULAR_NETWORK_MAGIC", show (magic :: Int))
                        ]
                        (Right [])
                    )
                    (line <> ["--koios-url", fixtureUrl])
                )
                `shouldBe` wanted

-- ---------------------------------------------------------
-- The reads
-- ---------------------------------------------------------

theReads :: Spec
theReads = describe "the reads go through the provider's session" $ do
    it
        "acquires one view, and asks the chain only for the outputs no earlier transaction of the bundle creates"
        $ withRig
        $ \rig -> do
            let bodies = chained 2 endsAt
            path <- writeBundle rig "bundle.json" (bundleOf bodies)
            (code, out, _) <- check rig [path]
            code `shouldBe` ExitSuccess
            readIORef (rigAcquisitions rig) `shouldReturn` 1
            -- the first body names the wallet's funding; the second names what the first creates
            queries <- readIORef (rigQueries rig)
            queries `shouldBe` [Cage.AtTxIn (fundingRef 1)]
            checksOf out `shouldBe` replicate 2 (map (,"passed") checkNames)
    it
        "names an output the chain no longer holds as live, and says the provider cannot tell spent from absent"
        $ withRig
        $ \rig -> do
            -- a transaction the chain holds, whose output a later one spent
            let earlier = payment [fundingRef 3] 2_000_000_000 1_000_000 endsAt
                later =
                    payment
                        [outputOf earlier]
                        (2_000_000_000 - 1_000_000)
                        1_000_000
                        endsAt
            land rig earlier
            land rig later
            path <-
                writeBundle
                    rig
                    "bundle.json"
                    ( bundleOf
                        [ payment
                            [outputOf earlier]
                            (2_000_000_000 - 1_000_000)
                            1_000_000
                            endsAt
                        ]
                    )
            (code, out, _) <- check rig [path]
            code `shouldBe` ExitFailure 1
            failedOf out
                `shouldBe` [
                               [ "inputs-resolved"
                               , "inputs-unspent"
                               , "minimum-fee"
                               , "script-integrity"
                               , "signed-size"
                               , "collateral"
                               , "balance"
                               , "payer"
                               ]
                           ]
            detailOf "inputs-unspent" out
                `shouldSatisfy` all (T.isInfixOf "no longer live")
            detailOf "inputs-unspent" out
                `shouldSatisfy` (not . any (T.isInfixOf "reports it spent"))
    it
        "refuses an output of a transaction the chain does not hold, saying so"
        $ withRig
        $ \rig -> do
            path <-
                writeBundle
                    rig
                    "bundle.json"
                    (bundleOf [payment [fundingRef 9] 2_000_000_000 1_000_000 endsAt])
            (code, out, _) <- check rig [path]
            code `shouldBe` ExitFailure 1
            concat (failedOf out) `shouldSatisfy` ("inputs-resolved" `elem`)
            detailOf "inputs-resolved" out
                `shouldSatisfy` all (T.isInfixOf "the chain holds no such transaction")

-- ---------------------------------------------------------
-- The report
-- ---------------------------------------------------------

theReport :: Spec
theReport = describe "the report" $ do
    it
        "is one JSON value on standard output, and the file asked for holds the same bytes"
        $ withRig
        $ \rig -> do
            let bodies = chained 2 endsAt
                reportPath = rigDir rig </> "report.json"
            path <- writeBundle rig "bundle.json" (bundleOf bodies)
            (code, out, _) <- check rig [path, "--receipt", reportPath]
            code `shouldBe` ExitSuccess
            BS.readFile reportPath `shouldReturn` out
            value <- either fail pure (Aeson.eitherDecodeStrict out)
            fieldAt "passed" value `shouldBe` Just (Aeson.Bool True)
            textAt "command" value `shouldBe` Just "insert"
            fieldAt "network-magic" value `shouldBe` Just (Aeson.Number magic)
            map (textAt "identity") (transactionsOf value)
                `shouldBe` map (Just . hexText' . bodyIdentity) bodies
            map (integerAt "position") (transactionsOf value)
                `shouldBe` [Just 1, Just 2]
            case fieldAt "provider-reads" value of
                Just (Aeson.Array reads') -> length reads' `shouldSatisfy` (> 0)
                other -> expectationFailure ("no provider-reads: " <> show other)
    it "carries the numbers behind a check, not only its verdict" $
        withRig $ \rig -> do
            path <- writeBundle rig "bundle.json" (bundleOf (chained 1 endsAt))
            (_, out, _) <- check rig [path]
            detailOf "minimum-fee" out `shouldSatisfy` all (T.isInfixOf "minimum")
            detailOf "validity" out `shouldSatisfy` all (T.isInfixOf "tip slot")

-- ---------------------------------------------------------
-- The statuses and what is never done
-- ---------------------------------------------------------

theStatuses :: Spec
theStatuses = describe "the statuses" $ do
    it "is 0 when every check of every transaction passes" $
        withRig $ \rig -> do
            path <- writeBundle rig "bundle.json" (bundleOf (chained 2 endsAt))
            (code, _, _) <- check rig [path]
            code `shouldBe` ExitSuccess
    it
        "is 1 when one check of one transaction fails, the report naming it and the others passing"
        $ withRig
        $ \rig -> do
            let first = payment [fundingRef 1] 2_000_000_000 1_000_000 endsAt
                -- the second body pays a fee below the minimum, its outputs paying the difference
                lowFee = payment [outputOf first] (2_000_000_000 - 1_000_000) 1 endsAt
            path <- writeBundle rig "bundle.json" (bundleOf [first, lowFee])
            (code, out, _) <- check rig [path]
            code `shouldBe` ExitFailure 1
            failedOf out `shouldBe` [[], ["minimum-fee"]]
            let report = Aeson.eitherDecodeStrict out :: Either String Aeson.Value
            fmap (fieldAt "passed") report
                `shouldBe` Right (Just (Aeson.Bool False))
    it
        "is 2 for a bundle file that cannot be read, printing no report and not reading the chain"
        $ withRig
        $ \rig -> do
            (code, out, err) <- check rig [rigDir rig </> "absent.json"]
            code `shouldBe` ExitFailure 2
            out `shouldBe` ""
            BS.length err `shouldSatisfy` (> 0)
            readIORef (rigAcquisitions rig) `shouldReturn` 0
    it
        "is 2 for a file that is not a bundle, printing no report and not reading the chain"
        $ withRig
        $ \rig -> do
            let path = rigDir rig </> "not-a-bundle.json"
            BS.writeFile path "{\"hello\": 1}"
            (code, out, _) <- check rig [path]
            code `shouldBe` ExitFailure 2
            out `shouldBe` ""
            readIORef (rigAcquisitions rig) `shouldReturn` 0
    it
        "is 2 for a transaction whose envelope does not decode, printing no report and not reading the chain"
        $ withRig
        $ \rig -> do
            let good = bundleOf (chained 1 endsAt)
                garble t = t{bundleTxEnvelope = (bundleTxEnvelope t){envelopeCborHex = "00"}}
                broken = good{bundleTransactions = fmap garble (bundleTransactions good)}
            path <- writeBundle rig "broken.json" broken
            (code, out, _) <- check rig [path]
            code `shouldBe` ExitFailure 2
            out `shouldBe` ""
            readIORef (rigAcquisitions rig) `shouldReturn` 0
    it
        "keeps the report's status when the receipt file cannot be written, saying so in one line on standard error as every command does"
        $ withRig
        $ \rig -> do
            let unwritable = rigDir rig </> "no-such-directory" </> "receipt.json"
                lowFee = payment [fundingRef 1] 2_000_000_000 1 endsAt
            passing <-
                writeBundle rig "passing.json" (bundleOf (chained 1 endsAt))
            failing <- writeBundle rig "failing.json" (bundleOf [lowFee])
            forM_ [(passing, ExitSuccess), (failing, ExitFailure 1)] $ \(path, expected) -> do
                (code, out, err) <- check rig [path, "--receipt", unwritable]
                code `shouldBe` expected
                BS.length out `shouldSatisfy` (> 0)
                map (BC.take 44) (BC.lines err)
                    `shouldBe` ["singular: the receipt could not be written: "]
                doesFileExist unwritable `shouldReturn` False
    it "is 2 when the chain cannot be read, printing no report" $
        withRig $ \rig -> do
            path <- writeBundle rig "bundle.json" (bundleOf (chained 1 endsAt))
            loseConnection (rigChain rig)
            (code, out, err) <- check rig [path]
            code `shouldBe` ExitFailure 2
            out `shouldBe` ""
            BS.length err `shouldSatisfy` (> 0)
    it "sends nothing and opens no write side, whatever the verdict" $
        withRig $ \rig -> do
            path <- writeBundle rig "bundle.json" (bundleOf (chained 2 endsAt))
            -- the environment's submission and write side stop the run if they are touched
            (code, _, _) <- check rig [path]
            code `shouldBe` ExitSuccess

-- ---------------------------------------------------------
-- The rig: a raw chain that records what is asked of it
-- ---------------------------------------------------------

data Rig = Rig
    { rigDir :: FilePath
    , rigChain :: RawChain
    , rigAcquisitions :: IORef Int
    -- ^ how many views of the chain the command acquired
    , rigQueries :: IORef [Cage.OutputQuery]
    -- ^ every output query asked through a session, in order
    }

withRig :: (Rig -> IO a) -> IO a
withRig use = withSystemTempDirectory "bundle-check" $ \dir -> do
    chain <-
        newRawChain
            ChainFacts
                { csNetwork = magic
                , csTip = Nothing
                , csPParams = preprodParams
                , csUTxO =
                    Map.fromList
                        [ ( fundingRef n
                          , mkBasicTxOut (walletAddr wallet) (inject (Coin 2_000_000_000))
                          )
                        | n <- [1 .. 3]
                        ]
                , csRegistered = Set.empty
                , csNetworkTime = syntheticTime
                }
    advanceChain chain id
    rig <- Rig dir chain <$> newIORef 0 <*> newIORef []
    use rig

-- | The slot the bodies end at: well after the tip, so that validity is not what a case is about.
endsAt :: Word64
endsAt = 1_000

-- | The command's environment: the rig's reads, and a submission and write side that stop the run.
envOf :: Rig -> Env
envOf rig =
    Env
        { envTracer = nullTracer
        , envSource = "fixture"
        , envReads = \_ k -> k (capabilitiesOf rig)
        , envReaderReads = \_ k -> k (capabilitiesOf rig)
        , envWrites = \_ _ -> fail "bundle-check opened the write side"
        }

capabilitiesOf :: Rig -> Capabilities NoWitness IO
capabilitiesOf rig =
    Capabilities
        { capReads =
            let (network, provider) = rawChainProvider (rigChain rig)
                counting =
                    provider
                        { Cage.acquire = \requested action -> do
                            modifyIORef' (rigAcquisitions rig) (+ 1)
                            Cage.acquire
                                provider
                                requested
                                ( \session ->
                                    action
                                        session
                                            { Cage.outputs = \query -> do
                                                modifyIORef' (rigQueries rig) (<> [query])
                                                Cage.outputs session query
                                            }
                                )
                        }
            in  (network, observeProvider unverifiedVerifier (\_ -> pure ()) counting)
        , capSubmit = \_ -> fail "bundle-check submitted a transaction"
        , capConfirm = \_ -> pure ()
        , capFacts = pure []
        , capTrace = pure []
        }

-- | A transaction the chain holds and has applied: recorded, its inputs spent, its outputs live.
land :: Rig -> ConwayTx -> IO ()
land rig tx = do
    recordTransaction (rigChain rig) tx
    advanceChain (rigChain rig) $ \facts ->
        facts
            { csUTxO =
                Map.union
                    (outputsOfBody tx)
                    ( foldr
                        Map.delete
                        (csUTxO facts)
                        (Set.toList (tx ^. bodyTxL . inputsTxBodyL))
                    )
            }

outputsOfBody :: ConwayTx -> Map.Map TxIn (TxOut ConwayEra)
outputsOfBody tx =
    Map.fromList
        [ (TxIn (txIdTx tx) (TxIx ix), out)
        | (ix, out) <- zip [0 ..] (toList (tx ^. bodyTxL . outputsTxBodyL))
        ]

-- | Run @singular bundle-check@ in process: its status, standard output and standard error.
check :: Rig -> [String] -> IO (ExitCode, ByteString, ByteString)
check rig args = do
    command <-
        either (fail . renderCLIError) pure $
            parseCommand (["bundle-check"] <> args <> nodeSettings)
    ((code, err), out) <-
        capturing stdout (rigDir rig </> "stdout") $
            capturing stderr (rigDir rig </> "stderr") $
                runCommand neutralApplication (envOf rig) command
    pure (code, out, err)

-- | What an action writes to a handle of the process, held in a file while it runs.
capturing :: Handle -> FilePath -> IO a -> IO (a, ByteString)
capturing handle path action = do
    hFlush handle
    saved <- hDuplicate handle
    a <-
        withFile path WriteMode (\file -> hDuplicateTo file handle >> action)
            `finally` (hFlush handle >> hDuplicateTo saved handle >> hClose saved)
    (,) a <$> BS.readFile path

-- ---------------------------------------------------------
-- The bundle and its transactions
-- ---------------------------------------------------------

{- | A payment of the wallet to itself: it spends the outputs named, worth
@inValue@ together, pays all of it but the fee back to the wallet, and ends at
the slot given.
-}
payment :: [TxIn] -> Integer -> Integer -> Word64 -> ConwayTx
payment spends inValue fee upper =
    mkBasicTx
        ( mkBasicTxBody
            & inputsTxBodyL .~ Set.fromList spends
            & outputsTxBodyL
                .~ StrictSeq.singleton
                    (mkBasicTxOut (walletAddr wallet) (inject (Coin (inValue - fee))))
            & feeTxBodyL .~ Coin fee
            & vldtTxBodyL .~ ValidityInterval SNothing (SJust (SlotNo upper))
        )

-- | The only output of a payment.
outputOf :: ConwayTx -> TxIn
outputOf tx = TxIn (txIdTx tx) (TxIx 0)

{- | Chained payments: the first spends the wallet's funding, each later one
the output before it, every fee well above the minimum.
-}
chained :: Int -> Word64 -> [ConwayTx]
chained count upper = go count (fundingRef 1) 2_000_000_000
  where
    fee = 1_000_000
    go 0 _ _ = []
    go n spent value =
        let body = payment [spent] value fee upper
        in  body : go (n - 1 :: Int) (outputOf body) (value - fee)

bundleOf :: [ConwayTx] -> Bundle
bundleOf bodies =
    Bundle
        { bundleCommand = "insert"
        , bundleNetworkMagic = magic
        , bundleStateToken = Nothing
        , bundleSigners = walletText :| []
        , bundleTransactions =
            case [ BundleTransaction
                    { bundleTxIdentity = bodyIdentity body
                    , bundleTxEnvelope = transactionEnvelope body
                    , bundleTxDeadline = bodyDeadline body
                    , bundleTxEffects = ["pays the wallet"]
                    }
                 | body <- bodies
                 ] of
                t : ts -> t :| ts
                [] -> error "a bundle needs a transaction"
        }

writeBundle :: Rig -> FilePath -> Bundle -> IO FilePath
writeBundle rig name bundle = do
    let path = rigDir rig </> name
    BS.writeFile path (encodeBundle bundle)
    pure path

-- ---------------------------------------------------------
-- Keys, addresses and spellings
-- ---------------------------------------------------------

magic :: (Num a) => a
magic = 42

fixtureUrl :: String
fixtureUrl = "http://fixture.invalid"

nodeSettings :: [String]
nodeSettings = ["--koios-url", fixtureUrl, "--network-magic", show (magic :: Int)]

settingsOf :: ProviderSettings
settingsOf =
    ProviderSettings
        { providerUrl = fixtureUrl
        , providerMagic = magic
        , providerTokenFile = Nothing
        , providerTimeDirectory = Nothing
        }

walletKey :: SignKeyDSIGN Ed25519DSIGN
walletKey =
    fromMaybe
        (error "a 32-byte seed is a signing key")
        (rawDeserialiseSignKeyDSIGN (BC.replicate 32 'b'))

wallet :: Wallet
wallet = walletFromSignKey magic walletKey

walletText :: Text
walletText = T.pack (bech32Address (walletAddr wallet))

fundingRef :: Int -> TxIn
fundingRef n =
    either
        (error . ("fundingRef: " <>))
        id
        (parseOutRef (T.pack (replicate 63 'e' <> show n <> "#0")))

hexText' :: ByteString -> Text
hexText' = TE.decodeUtf8 . B16.encode

-- ---------------------------------------------------------
-- Reading the report
-- ---------------------------------------------------------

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

transactionsOf :: Aeson.Value -> [Aeson.Value]
transactionsOf v = case fieldAt "transactions" v of
    Just (Aeson.Array xs) -> toList xs
    _ -> []

-- | Every transaction's checks: the name and the verdict, in the report's order.
checksOf :: ByteString -> [[(Text, Text)]]
checksOf out =
    [ [ (fromMaybe "" (textAt "check" c), fromMaybe "" (textAt "verdict" c))
      | c <- checksIn t
      ]
    | t <- either (const []) transactionsOf (Aeson.eitherDecodeStrict out)
    ]

checksIn :: Aeson.Value -> [Aeson.Value]
checksIn t = case fieldAt "checks" t of
    Just (Aeson.Array xs) -> toList xs
    _ -> []

-- | For each transaction, the names of the checks that failed.
failedOf :: ByteString -> [[Text]]
failedOf out =
    [ [name | (name, verdict) <- cs, verdict == "failed"]
    | cs <- checksOf out
    ]

-- | What the named check says, for each transaction.
detailOf :: Text -> ByteString -> [Text]
detailOf name out =
    [ fromMaybe "" (textAt "detail" c)
    | t <- either (const []) transactionsOf (Aeson.eitherDecodeStrict out)
    , c <- checksIn t
    , textAt "check" c == Just name
    ]

checkNames :: [Text]
checkNames =
    [ "inputs-resolved"
    , "inputs-unspent"
    , "minimum-fee"
    , "script-integrity"
    , "signed-size"
    , "execution-budget"
    , "collateral"
    , "balance"
    , "payer"
    , "validity"
    ]
