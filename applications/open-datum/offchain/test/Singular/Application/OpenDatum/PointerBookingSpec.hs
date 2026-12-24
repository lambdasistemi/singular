{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE NumericUnderscores #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Application.OpenDatum.PointerBookingSpec
Description : A booking made with a pointer refund address is taken back
License     : Apache-2.0

An earlier release accepted a pointer address as the refund address of a
booking, and such a booking still waits on chain. No command takes a pointer
address any more, so these examples build the booking with the builders, as
that release did, and then run the commands: a fold, a reclaim by the refund
key and a cleanup read it back, and the reclaim and the cleanup pay the whole
refund address, pointer included.
-}
module Singular.Application.OpenDatum.PointerBookingSpec (spec) where

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , rawDeserialiseSignKeyDSIGN
    )
import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Api.Scripts (Script)
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body (outputsTxBodyL)
import Cardano.Ledger.Api.Tx.Out (TxOut, coinTxOutL, datumTxOutL)
import Cardano.Ledger.BaseTypes
    ( CertIx (..)
    , Network (..)
    , TxIx (..)
    )
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Credential
    ( Credential (..)
    , Ptr (..)
    , SlotNo32 (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Hashes (ScriptHash (..))
import Cardano.Ledger.Keys (KeyRole (..))
import Cardano.Ledger.Mary.Value (PolicyID (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Cardano.Slotting.Slot (SlotNo (..))
import Control.Monad (forM_)
import Data.ByteString qualified as BS
import Data.ByteString.Char8 qualified as BC
import Data.Foldable (toList)
import Data.Map.Strict qualified as Map
import Data.Maybe (fromJust, fromMaybe)
import Data.Text qualified as T
import Data.Word (Word16, Word32)
import Lens.Micro ((&), (.~), (^.))
import PlutusCore.Data qualified as PLC
import Singular.Application.OpenDatum.CommandRunSpec
    ( Rig (..)
    , Run (..)
    , capabilities
    , runAt
    , submissionsOf
    , syntheticBlueprint
    , textAt
    , withRigOf
    )
import Singular.Application.OpenDatum.Requests.Booking
    ( Booking (..)
    , buildBookRegistration
    )
import Singular.Application.OpenDatum.Requests.Records
    ( RegistrationData (..)
    , decodeRegistration
    , registrationDatum
    )
import Singular.Application.OpenDatum.Requests.Script
    ( RequestScript (..)
    , requestScriptFromBlueprint
    )
import Singular.Registry.Blueprint (loadBlueprint)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Deployment (parseOutRef, renderOutRef)
import Singular.Registry.Ledger (AssetName (..))
import Singular.Registry.LedgerProvider (OutputQuery (..))
import Singular.Registry.RawChainFixture
    ( ChainFacts (..)
    , advanceChain
    , jumpChainTo
    , rawChainProvider
    )
import Singular.Registry.SessionIO qualified as SessionIO
import Singular.Registry.Signing (signTx)
import Singular.Registry.StateToken (parseStateToken)
import Singular.Registry.TrieState
    ( RegistryIdentity (..)
    , StatePolicyId (..)
    )
import Singular.Registry.TxBuilder.Internal
    ( mkInlineDatum
    , scriptHashBytes
    )
import Singular.Registry.Wallet (Wallet (..), walletFromSignKey)
import Singular.State.Assemble (inlineDatumOf, readOutputs)
import Singular.State.Script
    ( ScriptSource (..)
    , StateScript (..)
    , stateScriptFromBlueprint
    , stateScriptHash
    )
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import Test.Hspec
import Test.Hspec.QuickCheck (prop)
import Test.QuickCheck (arbitraryBoundedIntegral, forAll)

spec :: Spec
spec = describe "a booking with a pointer refund address" $ do
    theRecord
    theCommands

-- ---------------------------------------------------------
-- The record
-- ---------------------------------------------------------

theRecord :: Spec
theRecord = describe "read from its datum" $ do
    prop "reads every pointer back as it was written" $
        forAll arbitraryBoundedIntegral $ \slot ->
            forAll arbitraryBoundedIntegral $ \tx ->
                forAll arbitraryBoundedIntegral $ \cert -> do
                    let record = registrationTo (pointerAddress slot tx cert)
                    (registrationDatum record >>= decodeRegistration Testnet)
                        `shouldBe` Just record
    forM_
        [ ("a slot", (2 ^ (32 :: Int), 0, 0))
        , ("a transaction index", (0, 2 ^ (16 :: Int), 0))
        , ("a certificate index", (0, 0, 2 ^ (16 :: Int)))
        , ("a negative slot", (-1, 0, 0))
        ]
        $ \(name, numbers) ->
            it ("does not read a pointer with " <> name <> " that does not fit") $
                decodeRegistration Testnet (withPointer numbers)
                    `shouldBe` Nothing

{- | The datum of a registration to a pointer address, with these three
numbers in its pointer.
-}
withPointer :: (Integer, Integer, Integer) -> PLC.Data
withPointer numbers =
    case registrationDatum (registrationTo (pointerAddress 1 2 3)) of
        Just datum -> renumbered numbers datum
        Nothing -> error "the address has no Plutus form"

{- | A pending registration's datum with its refund address's pointer given
these numbers, whether or not a ledger pointer can hold them.
-}
renumbered :: (Integer, Integer, Integer) -> PLC.Data -> PLC.Data
renumbered (slot, tx, cert) = \case
    PLC.Constr
        1
        [PLC.Constr 0 (registry : key : controller : refund : rest)] ->
            PLC.Constr
                1
                [ PLC.Constr
                    0
                    (registry : key : controller : pointed refund : rest)
                ]
    other -> error ("not a registration datum: " <> show other)
  where
    pointed = \case
        PLC.Constr c [payment, PLC.Constr 0 [PLC.Constr 1 _]] ->
            PLC.Constr
                c
                [ payment
                , PLC.Constr
                    0
                    [PLC.Constr 1 [PLC.I slot, PLC.I tx, PLC.I cert]]
                ]
        other -> error ("not a pointer address: " <> show other)

registrationTo :: Addr -> RegistrationData
registrationTo refund =
    RegistrationData
        { rdRegistry =
            RegistryIdentity
                (StatePolicyId (BS.replicate 28 0x11))
                (AssetName "state")
        , rdKey = "key"
        , rdController = BS.replicate 28 0x22
        , rdRefundAddress = refund
        , rdHoldingAddress =
            Addr Testnet (scriptCredential 0x33) StakeRefNull
        , rdInitialDatum = PLC.I 7
        , rdDeposit = 5_000_000
        , rdBookedAt = 1
        , rdProcessDeadline = 2
        , rdReclaimEnd = 3
        }

-- ---------------------------------------------------------
-- The addresses
-- ---------------------------------------------------------

keyOf :: Char -> SignKeyDSIGN Ed25519DSIGN
keyOf byte =
    fromMaybe
        (error "a 32-byte seed is a signing key")
        (rawDeserialiseSignKeyDSIGN (BC.replicate 32 byte))

paymentKeyOf :: Char -> Credential Payment
paymentKeyOf byte =
    case walletAddr (walletFromSignKey 42 (keyOf byte)) of
        Addr _ payment _ -> payment
        other -> error ("not a payment address: " <> show other)

scriptCredential :: Int -> Credential r
scriptCredential byte =
    ScriptHashObj
        ( ScriptHash
            (fromJust (hashFromBytes (BS.replicate 28 (fromIntegral byte))))
        )

pointerAddress :: Word32 -> Word16 -> Word16 -> Addr
pointerAddress slot tx cert =
    Addr
        Testnet
        (paymentKeyOf 'w')
        (StakeRefPtr (Ptr (SlotNo32 slot) (TxIx tx) (CertIx cert)))

-- ---------------------------------------------------------
-- The commands
-- ---------------------------------------------------------

-- | A booking waiting on the rig's chain.
data Booked = Booked
    { bookedRig :: Rig
    , bookedToken :: String
    , bookedRef :: String
    , bookedValue :: Coin
    , bookedProcessDeadline :: Integer
    , bookedReclaimEnd :: Integer
    }

theCommands :: Spec
theCommands = describe "waiting from an earlier release" $ do
    it "is folded" $
        withBooking (pointerTo (paymentKeyOf 'w')) $ \booked -> do
            _ <- command booked "fold" []
            pure ()
    it "is reclaimed: the whole request to the refund address" $
        withBooking (pointerTo (paymentKeyOf 'w')) $ \booked -> do
            reach booked (bookedProcessDeadline booked)
            _ <- command booked "reclaim" []
            heldAt booked (pointerTo (paymentKeyOf 'w'))
                `shouldReturn` [bookedValue booked]
    forM_
        [ ("another key", paymentKeyOf 'r')
        , ("a script", scriptCredential 0x44)
        ]
        $ \(name, payment) ->
            it ("is cleaned up: the deposit to the refund address of " <> name) $
                withBooking (pointerTo payment) $ \booked -> do
                    reach booked (bookedReclaimEnd booked)
                    _ <- command booked "cleanup" []
                    heldAt booked (pointerTo payment)
                        `shouldReturn` [Coin deposit]
    it "is named by fold, and not waited for, when it cannot be read" $
        withBooking (pointerTo (paymentKeyOf 'w')) $ \booked -> do
            spoil booked
            ran <-
                runAt
                    (bookedRig booked)
                    "pointer"
                    "fold"
                    ["fold", "--state-token", bookedToken booked]
            textAt "outcome" (runReceipt ran)
                `shouldBe` Just "client-refusal"
            textAt "reason" (runReceipt ran)
                `shouldBe` Just
                    ( T.pack
                        ( "there is nothing to fold: the output "
                            <> bookedRef booked
                            <> " holds an approval of this release and "
                            <> "cannot be read here, so it cannot be folded; "
                            <> "a request that is not listed yet is folded "
                            <> "by naming it with --pending"
                        )
                    )

    it "does not name a termination booked in another registry" $
        withRigOf syntheticBlueprint pure $ \rig -> do
            let succeeds dir args = do
                    ran <- runAt rig dir (unwords (take 1 args)) args
                    (runExit ran, runReceipt ran)
                        `shouldSatisfy` ((== ExitSuccess) . fst)
                    pure ran
                field name ran =
                    maybe
                        (fail ("no " <> show name <> " in the receipt"))
                        (pure . T.unpack)
                        (textAt name (runReceipt ran))
                on token verb flags =
                    [verb, "--state-token", token] <> flags
            empty <-
                succeeds "empty" ["create"] >>= field "stateToken"
            other <-
                succeeds "other" ["create"] >>= field "stateToken"
            booked <-
                succeeds "other" $
                    on
                        other
                        "insert"
                        [ "--key"
                        , "gamma"
                        , "--payload"
                        , rigDir rig </> "payload.json"
                        ]
            listed <- field "pending" booked
            folded <-
                succeeds "other" $
                    on other "fold" ["--pending", listed]
            holding <- case reverse (submissionsOf (runReceipt folded)) of
                (_, tx, _, _) : _ -> pure (T.unpack tx <> "#1")
                [] -> fail "the fold submitted nothing"
            _ <-
                succeeds "other" $
                    on other "terminate" ["--holding", holding]
            ran <-
                runAt rig "empty" "fold" (on empty "fold" [])
            textAt "reason" (runReceipt ran)
                `shouldBe` Just
                    "there is nothing to fold yet: Koios lists a new request \
                    \up to about two minutes after it is booked, so retry then \
                    \or name the request with --pending"

-- | Give the booking's pointer a slot no ledger pointer can hold.
spoil :: Booked -> IO ()
spoil booked = do
    ref <- either fail pure (parseOutRef (T.pack (bookedRef booked)))
    advanceChain (rigChain (bookedRig booked)) $ \facts ->
        facts{csUTxO = Map.adjust unreadable ref (csUTxO facts)}
  where
    unreadable output = case inlineDatumOf output of
        Just datum ->
            output
                & datumTxOutL
                    .~ mkInlineDatum (renumbered (2 ^ (32 :: Int), 0, 0) datum)
        Nothing -> error "the booking carries no datum"

deposit :: Integer
deposit = 5_000_000

pointerTo :: Credential Payment -> Addr
pointerTo payment =
    Addr
        Testnet
        payment
        (StakeRefPtr (Ptr (SlotNo32 2_498_243) (TxIx 27) (CertIx 3)))

-- | Run a command on the booking; it succeeds.
command :: Booked -> String -> [String] -> IO Run
command booked verb flags = do
    ran <-
        runAt
            (bookedRig booked)
            "pointer"
            verb
            ( [ verb
              , "--state-token"
              , bookedToken booked
              , "--pending"
              , bookedRef booked
              ]
                <> flags
            )
    (runExit ran, runReceipt ran)
        `shouldSatisfy` ((== ExitSuccess) . fst)
    pure ran

-- | The lovelace of each output the chain holds at an address.
heldAt :: Booked -> Addr -> IO [Coin]
heldAt booked address = do
    held <-
        SessionIO.withLatest
            (rawChainProvider (rigChain (bookedRig booked)))
            (`readOutputs` AtAddress address)
    either (fail . show) (pure . map ((^. coinTxOutL) . snd)) held

-- | Move the chain past a time, in milliseconds.
reach :: Booked -> Integer -> IO ()
reach booked ms = do
    let chain = rigChain (bookedRig booked)
    slot <-
        SessionIO.withLatest
            (rawChainProvider chain)
            (`SessionIO.ceilingSlot` ms)
    jumpChainTo chain (SlotNo (unSlotNo slot + 1))

{- | A registry on the rig's chain with one booking in it, to this refund
address, built and submitted by the builders.
-}
withBooking :: Addr -> (Booked -> IO a) -> IO a
withBooking refund use = withRigOf syntheticBlueprint pure $ \rig -> do
    created <- runAt rig "pointer" "create" ["create"]
    runExit created `shouldBe` ExitSuccess
    token <-
        maybe
            (fail "no state token")
            (pure . T.unpack)
            (textAt "stateToken" (runReceipt created))
    (PolicyID statePolicy, name) <-
        either (fail . T.unpack) pure (parseStateToken (T.pack token))
    script <- requestScriptOf rig
    built <-
        SessionIO.withLatest (rawChainProvider (rigChain rig)) $ \view ->
            buildBookRegistration
                view
                (RequestScript script Attached)
                Booking
                    { bookRegistry =
                        RegistryIdentity
                            (StatePolicyId (scriptHashBytes statePolicy))
                            name
                    , bookKey = "alpha"
                    , bookPayload = PLC.I 7
                    , bookDeposit = Coin deposit
                    , bookTip = Coin 1_000_000
                    , bookRefund = refund
                    }
                (walletAddr (rigWallet rig))
    tx <- either (fail . show) pure built
    _ <- capSubmit (capabilities rig) (signTx (rigWallet rig) tx)
    output <- case toList (tx ^. bodyTxL . outputsTxBodyL) of
        first : _ -> pure first
        [] -> fail "the booking creates no output"
    (processed, reclaimed) <- times output
    use
        Booked
            { bookedRig = rig
            , bookedToken = token
            , bookedRef = T.unpack (renderOutRef (TxIn (txIdTx tx) (TxIx 0)))
            , bookedValue = output ^. coinTxOutL
            , bookedProcessDeadline = processed
            , bookedReclaimEnd = reclaimed
            }

{- | The two times a pending registration's datum carries, read from its
fields and not by the reader under test.
-}
times :: TxOut ConwayEra -> IO (Integer, Integer)
times output = case inlineDatumOf output of
    Just
        ( PLC.Constr
                1
                [PLC.Constr 0 [_, _, _, _, _, _, _, _, PLC.I process, PLC.I reclaim]]
            ) -> pure (process, reclaim)
    other -> fail ("not a pending registration: " <> show other)

requestScriptOf :: Rig -> IO (Script ConwayEra)
requestScriptOf rig = do
    blueprint <- loadBlueprint (rigBlueprint rig) >>= either fail pure
    state <- either fail pure (stateScriptFromBlueprint blueprint)
    either
        fail
        pure
        ( requestScriptFromBlueprint
            blueprint
            (stateScriptHash (StateScript state Attached))
        )
