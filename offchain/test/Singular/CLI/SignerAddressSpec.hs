{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE RankNTypes #-}

{- |
Module      : Singular.CLI.SignerAddressSpec
Description : Which addresses a signer elsewhere and a refund may name
License     : Apache-2.0

An address given for a signer elsewhere is refused before the signer is
accepted when it pays to another network than the run's magic is for, or when
it is a pointer address, by every way a signer is taken: the flag reader, the
state directory, the opened signer, the loaded signer, the write a program
reaches with a signer it built, and the check of a bundle. The accepted rows
use the same payment key, so a refusal is about the address and nothing else.
The reader of any other address refuses a pointer address too.
-}
module Singular.CLI.SignerAddressSpec (spec) where

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , rawDeserialiseSignKeyDSIGN
    )
import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Ledger.Address (Addr (..), decodeAddrEither)
import Cardano.Ledger.Api.Tx (mkBasicTx)
import Cardano.Ledger.Api.Tx.Body (mkBasicTxBody)
import Cardano.Ledger.BaseTypes
    ( CertIx (..)
    , Network (..)
    , TxIx (..)
    )
import Cardano.Ledger.Credential
    ( Credential (..)
    , Ptr (..)
    , SlotNo32 (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (KeyHash (..), ScriptHash (..))
import Cardano.Ledger.Keys (KeyRole (..))
import Cardano.Ledger.Mary.Value (PolicyID (..))
import Cardano.Wallet.Tools.Ledger.Bundle
import Cardano.Wallet.Tools.Ledger.Envelope (transactionEnvelope)
import Control.Exception (finally, try)
import Control.Monad (forM_)
import Control.Tracer (nullTracer)
import Data.Aeson qualified as Aeson
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (isInfixOf)
import Data.List.NonEmpty (NonEmpty ((:|)))
import Data.Maybe (fromJust, fromMaybe)
import Data.Text qualified as T
import Data.Word (Word32)
import GHC.IO.Handle (hDuplicate, hDuplicateTo)
import GHC.IO.Handle.Lock (LockMode (ExclusiveLock), hTryLock)
import Singular.CLI.BundleCheck (bundleCheck)
import Singular.CLI.Command (WriteSettings (..))
import Singular.CLI.FlagGroup
    ( Signer (..)
    , anyAddress
    , parseFlagGroup
    , signerAddress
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
import System.Directory (createDirectoryIfMissing, listDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO
    ( IOMode (ReadWriteMode, WriteMode)
    , hClose
    , hFlush
    , stderr
    , withFile
    )
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

spec :: Spec
spec = describe "an external signer's address" $ do
    theFlagReader
    theStateDirectory
    theOpenedSigner
    theLoadedSigner
    theWriteOfAProgram
    theBundleCheck
    theReaderOfAnyAddress
    theWordsKept

-- ---------------------------------------------------------
-- The addresses
-- ---------------------------------------------------------

{- | An address, the magic of the run it is offered to, and what a person is
told when it is refused.
-}
data Offer = Offer
    { offerName :: String
    , offerMagic :: Word32
    , offerAddress :: Addr
    , offerSentence :: String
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

-- | The payment key's hash.
paymentHash :: KeyHash Payment
paymentHash = case enterpriseOn testMagic of
    Addr _ (KeyHashObj h) _ -> h
    other -> error ("not a payment key address: " <> show other)

-- | A pointer address: a payment part and a pointer to a registration.
pointerOn :: Network -> Credential Payment -> Addr
pointerOn network payment =
    Addr
        network
        payment
        (StakeRefPtr (Ptr (SlotNo32 2_498_243) (TxIx 27) (CertIx 3)))

-- | A stake part held by a key that is not the payment key.
stakeKey :: StakeReference
stakeKey =
    StakeRefBase
        (KeyHashObj (KeyHash (fromJust (hashFromBytes (BS.replicate 28 0x33)))))

-- | A stake part held by a script.
stakeScript :: StakeReference
stakeScript = StakeRefBase aScript

aScript :: Credential r
aScript =
    ScriptHashObj
        (ScriptHash (fromJust (hashFromBytes (BS.replicate 28 0x22))))

-- | The payment key's address with this stake part.
stakedOn :: Network -> StakeReference -> Addr
stakedOn network = Addr network (KeyHashObj paymentHash)

-- | An offer whose sentence starts with the address as it is spelled.
offerOf :: String -> Word32 -> Addr -> String -> Offer
offerOf name magic address rest =
    Offer name magic address (bech32Address address <> rest)

-- | What a person is told of another network: the address and the magic.
otherNetwork :: String -> Word32 -> Addr -> Offer
otherNetwork name magic address =
    offerOf name magic address $
        ( if magic == mainnetMagic
            then
                " is a test network address, but network magic "
                    <> show magic
                    <> " is mainnet"
            else
                " is a mainnet address, but network magic "
                    <> show magic
                    <> " is for a test network"
        )
            <> ": name the signer's address on that network"

refused :: [Offer]
refused =
    [ otherNetwork
        "a mainnet address, on a test magic"
        testMagic
        (enterpriseOn mainnetMagic)
    , otherNetwork
        "a test address, on the mainnet magic"
        mainnetMagic
        (enterpriseOn testMagic)
    , otherNetwork
        "a mainnet address with a stake key, on a test magic"
        testMagic
        (stakedOn Mainnet stakeKey)
    , pointer "a pointer address, on a test magic" testMagic Testnet
    , pointer
        "a pointer address, on the mainnet magic"
        mainnetMagic
        Mainnet
    ]
  where
    pointer name magic network =
        offerOf
            name
            magic
            (pointerOn network (KeyHashObj paymentHash))
            " is a pointer address, which is not taken: name the signer's \
            \address with a stake key, a stake script or no stake part"

accepted :: [Offer]
accepted =
    [ offerOf
        "a test address, on a test magic"
        testMagic
        (enterpriseOn testMagic)
        ""
    , offerOf
        "a mainnet address, on the mainnet magic"
        mainnetMagic
        (enterpriseOn mainnetMagic)
        ""
    , offerOf
        "a test address with a stake key, on a test magic"
        testMagic
        (stakedOn Testnet stakeKey)
        ""
    , offerOf
        "a test address with a stake script, on a test magic"
        testMagic
        (stakedOn Testnet stakeScript)
        ""
    , offerOf
        "a mainnet address with a stake key, on the mainnet magic"
        mainnetMagic
        (stakedOn Mainnet stakeKey)
        ""
    ]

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
                `shouldBe` Left ("--wallet-address: " <> offerSentence offer)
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
                    `shouldBe` Just (ClientRefusal, offerSentence offer)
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
            opened `shouldBe` Left (offerSentence offer)
    forM_ accepted $ \offer ->
        it ("accepts " <> offerName offer) $ do
            opened <- openSigner (offerMagic offer) (external offer "b")
            opened `shouldBe` Right (external offer "b", offerAddress offer)

theLoadedSigner :: Spec
theLoadedSigner = describe "loading the signer's wallet" $ do
    forM_ refused $ \offer ->
        it ("refuses " <> offerName offer) $ do
            stopped <- try (load offer)
            refusalOf stopped `shouldBe` Just (ClientRefusal, offerSentence offer)
    forM_ accepted $ \offer ->
        it ("accepts " <> offerName offer) $ do
            (address, _) <- load offer
            address `shouldBe` offerAddress offer
  where
    load offer =
        loadSignerWallet (offerMagic offer) (external offer "b")

{- | The write a program reaches with a signer it built itself. A signer that
is refused leaves no state directory and no lock, and is refused for its
address even while another holds that directory's lock. A signer that is
accepted goes on to open the write side, which here only records that it was
reached, or stops on a held lock.
-}
theWriteOfAProgram :: Spec
theWriteOfAProgram = describe "a write with a signer built by a program" $ do
    forM_ refused $ \offer -> do
        it ("refuses " <> offerName offer <> ", and writes nothing") $
            withSystemTempDirectory "signer-network" $ \root -> do
                (stopped, reached) <- write root offer
                refusalOf stopped
                    `shouldBe` Just (ClientRefusal, offerSentence offer)
                reached `shouldBe` False
                listDirectory root `shouldReturn` []
        it ("refuses " <> offerName offer <> ", while the lock is held") $
            withSystemTempDirectory "signer-network" $ \root ->
                holdingTheLock (probe root) $ do
                    (stopped, reached) <- write root offer
                    refusalOf stopped
                        `shouldBe` Just (ClientRefusal, offerSentence offer)
                    reached `shouldBe` False
    forM_ accepted $ \offer -> do
        it ("accepts " <> offerName offer) $
            withSystemTempDirectory "signer-network" $ \root -> do
                (_, reached) <- write root offer
                reached `shouldBe` True
        it ("stops " <> offerName offer <> " on a held lock") $
            withSystemTempDirectory "signer-network" $ \root ->
                holdingTheLock (probe root) $ do
                    (stopped, reached) <- write root offer
                    fmap fst (refusalOf stopped)
                        `shouldBe` Just ConcurrentWriter
                    reached `shouldBe` False
  where
    probe root = root </> "probe"
    write
        :: FilePath
        -> Offer
        -> IO (Either CommandFailure Aeson.Value, Bool)
    write root offer = do
        reached <- newIORef False
        stopped <-
            try $
                withWrite
                    (envReaching reached)
                    (probe root)
                    "probe"
                    WriteSettings
                        { writeProvider = providerFor (offerMagic offer)
                        , writeSigner =
                            external offer (root </> "run.bundle")
                        , writeConfirmTimeout = Nothing
                        }
                    (\_ -> pure Aeson.Null)
        (,) stopped <$> readIORef reached

{- | Run the action while the directory's lock is held, through a handle lock
(an open file description lock), which a write's own lock on the same file
does not share.
-}
holdingTheLock :: FilePath -> IO a -> IO a
holdingTheLock dir action = do
    createDirectoryIfMissing True dir
    withFile (dir </> ".lock") ReadWriteMode $ \handle -> do
        hTryLock handle ExclusiveLock `shouldReturn` True
        action

theBundleCheck :: Spec
theBundleCheck = describe "checking a bundle for its signer" $ do
    forM_ refused $ \offer ->
        it ("refuses " <> offerName offer <> ", before the chain") $ do
            (status, said, reached) <- check offer
            said
                `shouldBe` "the bundle's signers cannot be read: "
                    <> offerSentence offer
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
        , envProgram = "singular registry"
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

-- | The reader of an address that is not the signer's: a refund address.
theReaderOfAnyAddress :: Spec
theReaderOfAnyAddress = describe "read as any other address" $ do
    forM_ pointers $ \(name, address) ->
        it ("refuses " <> name) $
            anyAddress testMagic (T.pack (bech32Address address))
                `shouldBe` Left
                    ( bech32Address address
                        <> " is a pointer address, which is not taken: name \
                           \an address with a stake key, a stake script or \
                           \no stake part"
                    )
    forM_ [("a stake key", stakeKey), ("a stake script", stakeScript)] $
        \(name, stake) ->
            forM_
                [("a payment key", KeyHashObj paymentHash), ("a script", aScript)]
                $ \(kind, payment) ->
                    it ("accepts an address of " <> kind <> " with " <> name) $ do
                        let address = Addr Testnet payment stake
                        anyAddress testMagic (T.pack (bech32Address address))
                            `shouldBe` Right address
    it "accepts an address with no stake part" $
        anyAddress testMagic (T.pack (bech32Address (enterpriseOn testMagic)))
            `shouldBe` Right (enterpriseOn testMagic)
  where
    pointers =
        [
            ( "a pointer address of a payment key"
            , pointerOn Testnet (KeyHashObj paymentHash)
            )
        ,
            ( "a pointer address of a script"
            , pointerOn
                Testnet
                ( ScriptHashObj
                    ( ScriptHash
                        (fromJust (hashFromBytes (BS.replicate 28 0x22)))
                    )
                )
            )
        ]

-- | The other refusals of an external signer keep their words.
theWordsKept :: Spec
theWordsKept = describe "any other address or word" $ do
    forM_
        [ ("no stake part", StakeRefNull)
        , ("a stake key", stakeKey)
        ]
        $ \(name, stake) ->
            it ("refuses an address that pays a script, with " <> name) $ do
                let word = bech32Address (Addr Testnet aScript stake)
                signerAddress testMagic (T.pack word)
                    `shouldBe` Left
                        ( word
                            <> " pays a script, not a payment key: the \
                               \bundle's signer must be a payment key"
                        )
    it "refuses a bootstrap address" $ do
        let word = bech32Address bootstrap
        signerAddress mainnetMagic (T.pack word)
            `shouldBe` Left
                ( word
                    <> " is a bootstrap address: the bundle's signer \
                       \must be a payment key"
                )
    forM_
        [ ("a word that is no address", "hello")
        , ("an address with a mistyped character", mistyped)
        ]
        $ \(name, word) -> it ("refuses " <> name) $ do
            signerAddress testMagic (T.pack word)
                `shouldBe` Left
                    ( word
                        <> " is not a bech32 address: name the signer's \
                           \own address"
                    )
            anyAddress testMagic (T.pack word)
                `shouldBe` Left (word <> " is not a bech32 address")
  where
    -- The last character of a long address changed, so that its checksum
    -- no longer holds.
    mistyped =
        let word = bech32Address (stakedOn Testnet stakeKey)
        in  init word <> if last word == 'q' then "p" else "q"
    -- The Byron address of the public test phrase "abandon ... about".
    bootstrap =
        either (error . show) id $
            B16.decode
                "82d818584283581c20a9f3cab435d3b6a8f8925cec54bd0e57246f\
                \b65d159843a5b4e4d2a101581e581c0bd5a2556447b20ca7d65794\
                \56828387fd4e523c2cb44d56e8895628001a64aca6d9"
                >>= decodeAddrEither
