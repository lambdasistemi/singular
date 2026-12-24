{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : BookAnywhere
Description : Book a registration with any refund address
License     : Apache-2.0

The commands refuse a pointer refund address. Bookings made with one by an
earlier release still wait on chain, and their reclaim and clean-up have to
be run against them. @book@ makes such a booking on a development network,
with the builders the commands use, so the packaged commands can then take
it back.

It prints the pending reference, the refund address it wrote and the two
times of the booking's datum.
-}
module BookAnywhere (run) where

import Cardano.Ledger.Address (Addr, decodeAddrEither)
import Cardano.Ledger.Api.Tx (bodyTxL, txIdTx)
import Cardano.Ledger.Api.Tx.Body (outputsTxBodyL)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Core (hashScript)
import Cardano.Ledger.Mary.Value (PolicyID (..))
import Cardano.Ledger.TxIn (TxIn (..))
import Codec.Binary.Bech32 qualified as Bech32
import Control.Tracer (nullTracer)
import Data.Aeson (encode, object, (.=))
import Data.ByteString.Char8 qualified as BC
import Data.ByteString.Lazy.Char8 qualified as BL
import Data.Foldable (toList)
import Data.Text qualified as T
import Lens.Micro ((^.))
import PlutusCore.Data qualified as PLC
import System.Exit (die)
import System.IO (Handle, hFlush)
import Text.Read (readMaybe)

import Singular.Application.OpenDatum.Requests.Booking
    ( Booking (..)
    , buildBookRegistration
    )
import Singular.Application.OpenDatum.Requests.Script
    ( RequestScript (..)
    , requestScriptFromBlueprint
    )
import Singular.Registry.Blueprint (loadBlueprint)
import Singular.Registry.Capabilities (Capabilities (..))
import Singular.Registry.Deployment (renderOutRef)
import Singular.Registry.LedgerProvider (SubmitResult (..))
import Singular.Registry.ProviderAddress
    ( notAnAddress
    , providerAddress
    )
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.SessionIO qualified as Services
import Singular.Registry.Signing (signTx, signedTx)
import Singular.Registry.StateToken (parseStateToken)
import Singular.Registry.Terminal (withReads)
import Singular.Registry.TrieState
    ( RegistryIdentity (..)
    , StatePolicyId (..)
    )
import Singular.Registry.TxBuilder.Internal (scriptHashBytes)
import Singular.Registry.Wallet (Wallet (..), loadWallet)
import Singular.State.Assemble (inlineDatumOf)
import Singular.State.Script
    ( ScriptSource (..)
    , stateScriptFromBlueprint
    )

-- | Explicit development-network flags, matching the other test harnesses.
run :: Handle -> [String] -> IO ()
run out flags = do
    url <- need "--koios-url"
    timeDirectory <- need "--network-time"
    magic <- number "--network-magic"
    keyPath <- need "--signing-key"
    blueprintFile <- need "--blueprint"
    tokenText <- need "--state-token"
    key <- need "--key"
    refundText <- need "--refund-address"
    deposit <- number "--deposit"
    tip <- number "--tip"
    address <-
        maybe
            (die ("--koios-url " <> notAnAddress))
            pure
            (providerAddress url)
    refund <- either die pure (addressOf refundText)
    wallet <- loadWallet magic keyPath
    blueprint <- loadBlueprint blueprintFile >>= either die pure
    state <- either die pure (stateScriptFromBlueprint blueprint)
    request <-
        either
            die
            pure
            (requestScriptFromBlueprint blueprint (hashScript state))
    (PolicyID statePolicy, name) <-
        either (die . T.unpack) pure (parseStateToken (T.pack tokenText))
    let settings = ProviderSettings address magic Nothing (Just timeDirectory)
    withReads nullTracer nullTracer settings $ \caps -> do
        built <-
            Services.withLatest (capReads caps) $ \session ->
                buildBookRegistration
                    session
                    (RequestScript request Attached)
                    Booking
                        { bookRegistry =
                            RegistryIdentity
                                (StatePolicyId (scriptHashBytes statePolicy))
                                name
                        , bookKey = BC.pack key
                        , bookPayload = PLC.I 0
                        , bookDeposit = Coin deposit
                        , bookTip = Coin tip
                        , bookRefund = refund
                        }
                    (walletAddr wallet)
        tx <- either (die . show) pure built
        let signed = signTx wallet tx
        capSubmit caps signed >>= \case
            SubmitAccepted _ -> capConfirm caps (signedTx signed)
            other -> die ("the booking was not accepted: " <> show other)
        (processed, reclaimed) <- case toList (tx ^. bodyTxL . outputsTxBodyL) of
            first : _ -> times (inlineDatumOf first)
            [] -> die "the booking creates no output"
        BL.hPutStrLn out . encode $
            object
                [ "outcome" .= ("success" :: T.Text)
                , "pending" .= renderOutRef (TxIn (txIdTx tx) (TxIx 0))
                , "refundAddress" .= refundText
                , "processDeadline" .= processed
                , "reclaimEnd" .= reclaimed
                ]
        hFlush out
  where
    need flag = case dropWhile (/= flag) flags of
        _ : value : _ -> pure value
        _ -> die (flag <> " is required")
    number flag =
        need flag
            >>= maybe (die (flag <> " is not a number")) pure . readMaybe

{- | The ledger's reading of a bech32 address, which takes the address the
commands refuse.
-}
addressOf :: String -> Either String Addr
addressOf text = do
    (_, part) <-
        either (Left . show) Right (Bech32.decodeLenient (T.pack text))
    bytes <-
        maybe
            (Left "the address carries no bytes")
            Right
            (Bech32.dataPartToBytes part)
    decodeAddrEither bytes

{- | A pending registration's two times, read from its datum's fields and
not by the reader the commands use.
-}
times :: Maybe PLC.Data -> IO (Integer, Integer)
times = \case
    Just
        ( PLC.Constr
                1
                [PLC.Constr 0 [_, _, _, _, _, _, _, _, PLC.I process, PLC.I reclaim]]
            ) -> pure (process, reclaim)
    other -> die ("not a pending registration: " <> show other)
