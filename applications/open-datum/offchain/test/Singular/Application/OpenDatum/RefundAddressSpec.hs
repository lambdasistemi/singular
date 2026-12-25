{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Application.OpenDatum.RefundAddressSpec
Description : Which addresses a booking's refund may name
License     : Apache-2.0

The refund address of a booking is where a reclaim or a cleanup pays back. An
address of another network than the write's magic is refused, and so is a
pointer address: by the flag reader, and where the booking uses the argument,
so that a program that builds the arguments itself cannot book one either, and
nothing is read from the chain, written or sent. The accepting rows offer the
right network, of a payment key and of a script.
-}
module Singular.Application.OpenDatum.RefundAddressSpec (spec) where

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , rawDeserialiseSignKeyDSIGN
    )
import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Api.Tx (bodyTxL)
import Cardano.Ledger.Api.Tx.Body (outputsTxBodyL)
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
import Control.Exception (try)
import Control.Monad (forM_)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.Foldable (toList)
import Data.IORef (IORef, newIORef, readIORef, writeIORef)
import Data.List (sort)
import Data.Maybe (fromJust, fromMaybe)
import Data.Text qualified as T
import Data.Word (Word32)
import Lens.Micro ((^.))
import Singular.Application.OpenDatum.Command
    ( BookArgs (..)
    , CLIError (..)
    , OpenDatumCommand (..)
    , ProviderSettings (..)
    , WriteSettings (..)
    , parseOpenDatumCommand
    )
import Singular.Application.OpenDatum.CommandRunSpec
    ( Rig (..)
    , Run (..)
    , envOf
    , runAt
    , syntheticBlueprint
    , textAt
    , withRigOf
    )
import Singular.Application.OpenDatum.Registration (runBook)
import Singular.Application.OpenDatum.Requests.Records
    ( RegistrationData (..)
    , decodeRegistration
    )
import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.CLI.Session (CommandFailure (..), Env (..))
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , walletFromSignKey
    )
import Singular.State.Assemble (inlineDatumOf)
import System.Directory (doesDirectoryExist, listDirectory)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec

spec :: Spec
spec = describe "a booking's refund address" $ do
    theFlagReader
    theBookingOfAProgram

-- ---------------------------------------------------------
-- The addresses
-- ---------------------------------------------------------

{- | A refund address, the magic of the write it is offered to, and what a
person is told when it is refused.
-}
data Offer = Offer
    { offerName :: String
    , offerMagic :: Word32
    , offerAddress :: String
    , offerSentence :: String
    }

testMagic, mainnetMagic :: Word32
testMagic = 42
mainnetMagic = 764_824_073

refundKey :: SignKeyDSIGN Ed25519DSIGN
refundKey =
    fromMaybe
        (error "a 32-byte seed is a signing key")
        (rawDeserialiseSignKeyDSIGN (BC.replicate 32 'r'))

ofKey :: Word32 -> String
ofKey magic =
    bech32Address (walletAddr (walletFromSignKey magic refundKey))

aScript :: Credential r
aScript =
    ScriptHashObj
        (ScriptHash (fromJust (hashFromBytes (BS.replicate 28 0x22))))

ofScript :: Network -> String
ofScript network =
    bech32Address (Addr network aScript StakeRefNull)

-- | A stake part held by a key, and one held by a script.
stakeKey, stakeScript :: StakeReference
stakeKey =
    StakeRefBase
        (KeyHashObj (KeyHash (fromJust (hashFromBytes (BS.replicate 28 0x33)))))
stakeScript = StakeRefBase aScript

-- | An address with a payment part and a stake part.
staked :: Network -> Credential Payment -> StakeReference -> String
staked network payment = bech32Address . Addr network payment

-- | The refund key's payment credential.
refundCredential :: Credential Payment
refundCredential =
    case walletAddr (walletFromSignKey testMagic refundKey) of
        Addr _ payment _ -> payment
        other -> error ("not a payment address: " <> show other)

-- | A pointer address: a payment part and a pointer to a registration.
pointerOn :: Network -> Credential Payment -> String
pointerOn network payment =
    bech32Address $
        Addr
            network
            payment
            (StakeRefPtr (Ptr (SlotNo32 2_498_243) (TxIx 27) (CertIx 3)))

-- | What a person is told of another network: the address and the magic.
otherNetwork :: String -> Word32 -> String -> Offer
otherNetwork name magic address =
    Offer name magic address $
        address
            <> ( if magic == mainnetMagic
                    then
                        " is a test network address, but network magic "
                            <> show magic
                            <> " is mainnet"
                    else
                        " is a mainnet address, but network magic "
                            <> show magic
                            <> " is for a test network"
               )
            <> ": name an address on that network"

-- | What a person is told of a pointer address.
pointer :: String -> Word32 -> String -> Offer
pointer name magic address =
    Offer name magic address $
        address
            <> " is a pointer address, which is not taken: name an address \
               \with a stake key, a stake script or no stake part"

-- | Refused on the test magic: the only magic the flag reader admits.
refusedOnTest :: [Offer]
refusedOnTest =
    [ otherNetwork
        "a mainnet address of a payment key, on a test magic"
        testMagic
        (ofKey mainnetMagic)
    , otherNetwork
        "a mainnet address of a script, on a test magic"
        testMagic
        (ofScript Mainnet)
    , otherNetwork
        "a mainnet address of a payment key with a stake key, on a test magic"
        testMagic
        (staked Mainnet refundCredential stakeKey)
    , pointer
        "a pointer address of a payment key, on a test magic"
        testMagic
        (pointerOn Testnet refundCredential)
    , pointer
        "a pointer address of a script, on a test magic"
        testMagic
        (pointerOn Testnet aScript)
    ]

refusedOnMainnet :: [Offer]
refusedOnMainnet =
    [ otherNetwork
        "a test address of a payment key, on the mainnet magic"
        mainnetMagic
        (ofKey testMagic)
    , otherNetwork
        "a test address of a script, on the mainnet magic"
        mainnetMagic
        (ofScript Testnet)
    , pointer
        "a pointer address of a payment key, on the mainnet magic"
        mainnetMagic
        (pointerOn Mainnet refundCredential)
    ]

accepted :: [Offer]
accepted =
    [ Offer
        "a test address of a payment key, on a test magic"
        testMagic
        (ofKey testMagic)
        ""
    , Offer
        "a test address of a script, on a test magic"
        testMagic
        (ofScript Testnet)
        ""
    , Offer
        "a test address of a payment key with a stake key, on a test magic"
        testMagic
        (staked Testnet refundCredential stakeKey)
        ""
    , Offer
        "a test address of a payment key with a stake script, on a test magic"
        testMagic
        (staked Testnet refundCredential stakeScript)
        ""
    , Offer
        "a test address of a script with a stake key, on a test magic"
        testMagic
        (staked Testnet aScript stakeKey)
        ""
    ]

-- ---------------------------------------------------------
-- The flag reader
-- ---------------------------------------------------------

theFlagReader :: Spec
theFlagReader = describe "read from the command line" $ do
    forM_ refusedOnTest $ \offer ->
        it ("refuses " <> offerName offer) $
            parseOpenDatumCommand (line "r" "s" "k" "p" "t" offer)
                `shouldBe` Left
                    (BadValue "--refund-address" (offerSentence offer))
    forM_ accepted $ \offer ->
        it ("accepts " <> offerName offer) $
            case parseOpenDatumCommand (line "r" "s" "k" "p" "t" offer) of
                Right (OpenRegistrationBook args) ->
                    bookArgsRefund args `shouldBe` Just (offerAddress offer)
                other ->
                    expectationFailure ("not read as a booking: " <> show other)

-- | An @insert@ naming this refund address.
line
    :: FilePath
    -> FilePath
    -> FilePath
    -> FilePath
    -> String
    -> Offer
    -> [String]
line stateDir blueprint key payload token offer =
    [ "insert"
    , "--state-token"
    , if token == "t"
        then replicate 56 'a' <> "." <> replicate 64 'b'
        else token
    , "--key"
    , "alpha"
    , "--payload"
    , payload
    , "--deposit"
    , "5000000"
    , "--tip"
    , "1000000"
    , "--refund-address"
    , offerAddress offer
    , "--state-dir"
    , stateDir
    , "--blueprint"
    , blueprint
    , "--koios-url"
    , "http://fixture.invalid"
    , "--network-magic"
    , show (offerMagic offer)
    , "--signing-key"
    , key
    ]

-- ---------------------------------------------------------
-- A booking a program builds
-- ---------------------------------------------------------

theBookingOfAProgram :: Spec
theBookingOfAProgram = describe "used by a booking a program built" $ do
    forM_ (refusedOnTest <> refusedOnMainnet) $ \offer ->
        it ("refuses " <> offerName offer <> ", before the chain") $
            withRegistry $ \rig args -> do
                earlier <- length <$> readIORef (rigSubmitted rig)
                disk <- filesUnder (rigDir rig)
                reached <- newIORef False
                stopped <-
                    try $
                        runBook
                            (recording reached rig)
                            (naming offer args)
                case stopped of
                    Left (CommandFailure outcome why _) ->
                        (outcome, why)
                            `shouldBe` (ClientRefusal, offerSentence offer)
                    Right receipt ->
                        expectationFailure ("booked: " <> show receipt)
                readIORef reached `shouldReturn` False
                length
                    <$> readIORef (rigSubmitted rig)
                    `shouldReturn` earlier
                filesUnder (rigDir rig) `shouldReturn` disk
    forM_ accepted $ \offer ->
        it ("books with " <> offerName offer) $
            withRegistry $ \rig args -> do
                earlier <- length <$> readIORef (rigSubmitted rig)
                disk <- filesUnder (rigDir rig)
                reached <- newIORef False
                _ <- runBook (recording reached rig) (naming offer args)
                readIORef reached `shouldReturn` True
                later <- length <$> readIORef (rigSubmitted rig)
                later `shouldSatisfy` (> earlier)
                refunds <- bookedRefunds rig
                refunds `shouldBe` [offerAddress offer]
                written <- filesUnder (rigDir rig)
                written `shouldNotBe` disk
  where
    naming offer args =
        args
            { bookArgsRefund = Just (offerAddress offer)
            , bookArgsWrite =
                (bookArgsWrite args)
                    { writeProvider =
                        (writeProvider (bookArgsWrite args))
                            { providerMagic = offerMagic offer
                            }
                    }
            }

{- | A registry on the rig's chain, and the arguments of a booking in it as
the flag reader gives them.
-}
withRegistry :: (Rig -> BookArgs -> IO a) -> IO a
withRegistry use = withRigOf syntheticBlueprint pure $ \rig -> do
    created <- runAt rig "refund" "create" ["create"]
    runExit created `shouldBe` ExitSuccess
    token <-
        maybe
            (fail "no state token")
            pure
            (textAt "stateToken" (runReceipt created))
    let right =
            Offer "of the refund key" testMagic (ofKey testMagic) ""
    case parseOpenDatumCommand
        ( line
            (rigDir rig </> "refund")
            (rigBlueprint rig)
            (rigKey rig)
            (rigDir rig </> "payload.json")
            (T.unpack token)
            right
        ) of
        Right (OpenRegistrationBook args) -> use rig args
        other -> fail ("not read as a booking: " <> show other)

-- | An environment that records that the chain was asked for.
recording :: IORef Bool -> Rig -> Env
recording reached rig =
    (envOf rig)
        { envReads = \settings k -> seen >> envReads (envOf rig) settings k
        , envReaderReads = \settings k ->
            seen >> envReaderReads (envOf rig) settings k
        , envWrites = \settings k -> seen >> envWrites (envOf rig) settings k
        }
  where
    seen = writeIORef reached True

{- | Every directory and file below this one, each file with its bytes: a
lock taken, a directory made or a journal line written changes it.
-}
filesUnder :: FilePath -> IO [(FilePath, BS.ByteString)]
filesUnder root = do
    names <- sort <$> listDirectory root
    concat <$> mapM below names
  where
    below name = do
        let path = root </> name
        directory <- doesDirectoryExist path
        if directory
            then ((path, "") :) <$> filesUnder path
            else do
                bytes <- BS.readFile path
                pure [(path, bytes)]

-- | The refund address each registration booked in the last transaction names.
bookedRefunds :: Rig -> IO [String]
bookedRefunds rig = do
    submitted <- readIORef (rigSubmitted rig)
    pure
        [ bech32Address (rdRefundAddress registration)
        | tx <- take 1 (reverse submitted)
        , output <- toList (tx ^. bodyTxL . outputsTxBodyL)
        , Just datum <- [inlineDatumOf output]
        , Just registration <- [decodeRegistration Testnet datum]
        ]
