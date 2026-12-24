{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}

{- |
Module      : Singular.CLI.SignerNetworkSpec
Description : An external signer's address is of the network the run is for
License     : Apache-2.0

An address given for a signer elsewhere pays to the network its own bytes
name. A run whose network magic is for the other network is refused before the
signer is accepted, by every way a signer is taken: the flag reader, the state
directory, the opened signer, the loaded signer, the write a program reaches
with a signer it built, and the check of a bundle. The accepted rows use the
same payment key, so a refusal is about the network and nothing else.
-}
module Singular.CLI.SignerNetworkSpec (spec) where

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , rawDeserialiseSignKeyDSIGN
    )
import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Api.Tx (mkBasicTx)
import Cardano.Ledger.Api.Tx.Body (mkBasicTxBody)
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Mary.Value (PolicyID (..))
import Cardano.Wallet.Tools.Ledger.Bundle
import Cardano.Wallet.Tools.Ledger.Envelope (transactionEnvelope)
import Control.Exception (finally, try)
import Control.Monad (forM_)
import Control.Tracer (nullTracer)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (isInfixOf)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Maybe (fromJust, fromMaybe)
import Data.Text qualified as T
import Data.Word (Word32)
import GHC.IO.Handle (hDuplicate, hDuplicateTo)
import Singular.CLI.BundleCheck (bundleCheck)
import Singular.CLI.Command (WriteSettings (..))
import Singular.CLI.FlagGroup
    ( Signer (..)
    , parseFlagGroup
    )
import Singular.CLI.ManagedState (resolveSignerDir)
import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.CLI.Session
    ( CommandFailure (..)
    , Env (..)
    , loadSignerWallet
    , openSigner
    , withWrite
    )
import Singular.Registry.Capabilities (Capabilities)
import Singular.Registry.Evidence (NoWitness)
import Singular.Registry.Ledger (AssetName (..))
import Singular.Registry.LedgerProvider (Asset)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , walletFromSignKey
    )
import System.Directory (listDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO
    ( IOMode (WriteMode)
    , hClose
    , hFlush
    , stderr
    , withFile
    )
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

spec :: Spec
spec = describe "an external signer's address and the network magic" $ do
    theFlagReader
    theStateDirectory
    theOpenedSigner
    theLoadedSigner
    theWriteOfAProgram
    theBundleCheck

-- ---------------------------------------------------------
-- The addresses
-- ---------------------------------------------------------

-- | An address and the magic of the run it is offered to.
data Offer = Offer
    { offerName :: String
    , offerMagic :: Word32
    , offerAddress :: Addr
    }

testMagic, mainnetMagic :: Word32
testMagic = 42
mainnetMagic = 764_824_073

paymentKey :: SignKeyDSIGN Ed25519DSIGN
paymentKey =
    fromMaybe
        (error "a 32-byte seed is a signing key")
        (rawDeserialiseSignKeyDSIGN (BC.replicate 32 'n'))

enterpriseOn :: Word32 -> Addr
enterpriseOn magic = walletAddr (walletFromSignKey magic paymentKey)

refused :: [Offer]
refused =
    [ Offer
        "a mainnet address, on a test magic"
        testMagic
        (enterpriseOn mainnetMagic)
    , Offer
        "a test address, on the mainnet magic"
        mainnetMagic
        (enterpriseOn testMagic)
    ]

accepted :: [Offer]
accepted =
    [ Offer
        "a test address, on a test magic"
        testMagic
        (enterpriseOn testMagic)
    , Offer
        "a mainnet address, on the mainnet magic"
        mainnetMagic
        (enterpriseOn mainnetMagic)
    ]

-- | What a person is told: the address, its network and the magic.
sentence :: Offer -> String
sentence offer =
    bech32Address (offerAddress offer)
        <> ( if offerMagic offer == mainnetMagic
                then
                    " is a test network address, but network magic "
                        <> show (offerMagic offer)
                        <> " is mainnet"
                else
                    " is a mainnet address, but network magic "
                        <> show (offerMagic offer)
                        <> " is for a test network"
           )
        <> ": name the signer's address on that network"

spelled :: Offer -> String
spelled = bech32Address . offerAddress

external :: Offer -> FilePath -> Signer
external offer = SignerExternal (T.pack (spelled offer))

-- | How a run of the command ended: its refusal, if it was one.
refusalOf :: Either CommandFailure a -> Maybe (OutcomeClass, String)
refusalOf = \case
    Left (CommandFailure c why _) -> Just (c, why)
    Right _ -> Nothing

providerFor :: Word32 -> ProviderSettings
providerFor magic =
    ProviderSettings
        (fromJust (providerAddress "http://127.0.0.1:1"))
        magic
        Nothing
        Nothing

-- ---------------------------------------------------------
-- The ways a signer is taken
-- ---------------------------------------------------------

{- | The flag reader takes no mainnet magic at all, so it is offered the test
magic alone.
-}
theFlagReader :: Spec
theFlagReader = describe "read from the command line" $ do
    forM_ (filter onTest refused) $ \offer ->
        it ("refuses " <> offerName offer) $
            readFlags offer
                `shouldBe` Left ("--wallet-address: " <> sentence offer)
    forM_ (filter onTest accepted) $ \offer ->
        it ("accepts " <> offerName offer) $
            readFlags offer `shouldBe` Right (external offer "run.bundle")
  where
    onTest = (== testMagic) . offerMagic
    readFlags offer =
        parseFlagGroup
            ("missing " <>)
            (\name why -> name <> ": " <> why)
            id
            (\_ signer _ -> signer)
            []
            [ ("--koios-url", Just "http://127.0.0.1:1")
            , ("--network-magic", Just (show (offerMagic offer)))
            , ("--wallet-address", Just (spelled offer))
            , ("--bundle", Just "run.bundle")
            ]

theStateDirectory :: Spec
theStateDirectory = describe "resolving the state directory" $ do
    forM_ refused $ \offer ->
        it ("refuses " <> offerName offer <> ", and creates nothing") $
            withSystemTempDirectory "signer-network" $ \root -> do
                stopped <- try (resolve root offer)
                refusalOf stopped
                    `shouldBe` Just (ClientRefusal, sentence offer)
                listDirectory root `shouldReturn` []
    forM_ accepted $ \offer ->
        it ("accepts " <> offerName offer) $
            withSystemTempDirectory "signer-network" $ \root ->
                resolve root offer
                    >>= (`shouldSatisfy` isInfixOf (root </> "net-"))
  where
    resolve root offer =
        resolveSignerDir
            (Just root)
            (offerMagic offer)
            token
            (external offer (root </> "run.bundle"))

token :: Asset
token =
    ( PolicyID
        (ScriptHash (fromJust (hashFromBytes (BS.replicate 28 0x11))))
    , AssetName "state"
    )

theOpenedSigner :: Spec
theOpenedSigner = describe "opening the signer" $ do
    forM_ refused $ \offer ->
        it ("refuses " <> offerName offer) $ do
            opened <- openSigner (offerMagic offer) (external offer "b")
            opened `shouldBe` Left (sentence offer)
    forM_ accepted $ \offer ->
        it ("accepts " <> offerName offer) $ do
            opened <- openSigner (offerMagic offer) (external offer "b")
            opened `shouldBe` Right (external offer "b", offerAddress offer)

theLoadedSigner :: Spec
theLoadedSigner = describe "loading the signer's wallet" $ do
    forM_ refused $ \offer ->
        it ("refuses " <> offerName offer) $ do
            stopped <- try (load offer)
            refusalOf stopped `shouldBe` Just (ClientRefusal, sentence offer)
    forM_ accepted $ \offer ->
        it ("accepts " <> offerName offer) $ do
            (address, _) <- load offer
            address `shouldBe` offerAddress offer
  where
    load offer =
        loadSignerWallet (offerMagic offer) (external offer "b")

{- | The write a program reaches with a signer it built itself. A signer that
is accepted goes on to open the write side, which here only records that it
was reached.
-}
theWriteOfAProgram :: Spec
theWriteOfAProgram = describe "a write with a signer built by a program" $ do
    forM_ refused $ \offer ->
        it ("refuses " <> offerName offer <> ", before the chain") $ do
            (stopped, reached) <- write offer
            refusalOf stopped `shouldBe` Just (ClientRefusal, sentence offer)
            reached `shouldBe` False
    forM_ accepted $ \offer ->
        it ("accepts " <> offerName offer) $ do
            (_, reached) <- write offer
            reached `shouldBe` True
  where
    write :: Offer -> IO (Either CommandFailure Aeson.Value, Bool)
    write offer =
        withSystemTempDirectory "signer-network" $ \root -> do
            reached <- newIORef False
            stopped <-
                try $
                    withWrite
                        (envReaching reached)
                        (root </> "probe")
                        "probe"
                        WriteSettings
                            { writeProvider = providerFor (offerMagic offer)
                            , writeSigner =
                                external offer (root </> "run.bundle")
                            , writeConfirmTimeout = Nothing
                            }
                        (\_ -> pure Aeson.Null)
            (,) stopped <$> readIORef reached

theBundleCheck :: Spec
theBundleCheck = describe "checking a bundle for its signer" $ do
    forM_ refused $ \offer ->
        it ("refuses " <> offerName offer <> ", before the chain") $ do
            (status, said, reached) <- check offer
            said
                `shouldBe` "the bundle's signers cannot be read: "
                    <> sentence offer
                    <> "\n"
            status `shouldBe` ExitFailure 2
            reached `shouldBe` False
    forM_ accepted $ \offer ->
        it ("accepts " <> offerName offer) $ do
            (_, _, reached) <- check offer
            reached `shouldBe` True
  where
    check offer =
        withSystemTempDirectory "signer-network" $ \root -> do
            let bundlePath = root </> "run.bundle"
            BS.writeFile bundlePath (encodeBundle (bundleFor offer))
            reached <- newIORef False
            (status, said) <-
                capturingErrors (root </> "errors") $
                    bundleCheck
                        "bundle-check"
                        (envReaching reached)
                        (providerFor (offerMagic offer))
                        bundlePath
                        Nothing
            (,,) status said <$> readIORef reached

bundleFor :: Offer -> Bundle
bundleFor offer =
    Bundle
        { bundleCommand = "insert"
        , bundleNetworkMagic = offerMagic offer
        , bundleStateToken = Nothing
        , bundleSigners = T.pack (spelled offer) :| []
        , bundleTransactions =
            BundleTransaction
                { bundleTxIdentity = bodyIdentity body
                , bundleTxEnvelope = transactionEnvelope body
                , bundleTxDeadline = bodyDeadline body
                , bundleTxEffects = ["pays the wallet"]
                }
                :| []
        , bundleProducers = Nothing
        }
  where
    body = mkBasicTx mkBasicTxBody

-- | Stands for the chain: it records that it was reached and fails.
reaching
    :: IORef Bool
    -> ProviderSettings
    -> (Capabilities NoWitness IO -> IO a)
    -> IO a
reaching reached _ _ = writeIORef reached True >> fail "no chain here"

envReaching :: IORef Bool -> Env
envReaching reached =
    Env
        { envTracer = nullTracer
        , envSigningNotice = \_ -> pure ()
        , envSource = "fixture"
        , envReads = reaching reached
        , envReaderReads = reaching reached
        , envWrites = reaching reached
        }

-- | Run the action with standard error in a file, and give what it wrote.
capturingErrors :: FilePath -> IO a -> IO (a, String)
capturingErrors path action = do
    hFlush stderr
    saved <- hDuplicate stderr
    result <-
        withFile path WriteMode (\file -> hDuplicateTo file stderr >> action)
            `finally` ( hFlush stderr
                            >> hDuplicateTo saved stderr
                            >> hClose saved
                      )
    (,) result . BC.unpack <$> BS.readFile path
