{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.WriteSubmit
Description : A registry write signs and submits through the wallet library
License     : Apache-2.0

A registry write that signs from a vault stages its run as one bundle, signs
every member with the wallet library's bundle signing and sends them with the
wallet library's submitter. This module is the seam: the settings of the write
give the backend the library submits through, the library's receipt becomes the
fields of the write's receipt, and the library's exit status becomes the
write's outcome class. Nothing here signs or sends by itself.
-}
module Singular.CLI.WriteSubmit
    ( signBundle
    , signBundleWith
    , submitSigned
    , submitSignedTelling
    , submissionOf
    , endingClass
    ) where

import Cardano.Crypto.Hash.Blake2b (Blake2b_256)
import Cardano.Crypto.Hash.Class (hashToBytes, hashWith)
import Cardano.Ledger.Binary (decCBOR, decodeFullAnnotator)
import Cardano.Ledger.Core (eraProtVerHigh)
import Cardano.Tx.Ledger (ConwayTx)
import Cardano.Wallet.Tools.Ledger.Bundle (Bundle, bundleBytesHash)
import Cardano.Wallet.Tools.Ledger.SignBundle
    ( bundleWitnesses
    , renderSignRefusal
    )
import Cardano.Wallet.Tools.Sign
    ( DetachedWitness (..)
    , Signer (..)
    , TxBodyBytes (..)
    )
import Cardano.Wallet.Tools.Wallet.Backend qualified as Lib
import Cardano.Wallet.Tools.Wallet.Command.Submit
    ( SubmitTerms (..)
    , submitBundle
    )
import Cardano.Wallet.Tools.Wallet.Receipt
    ( Entry (..)
    , How (..)
    , Outcome (..)
    , Point (..)
    , Receipt (..)
    )
import Control.Exception
    ( SomeAsyncException
    , SomeException
    , catchJust
    , evaluate
    , fromException
    )
import Data.Aeson (Value, object, toJSON, (.=))
import Data.ByteString (ByteString)
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Lazy qualified as BL
import Data.Maybe (isJust)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Singular.Registry.Ledger (ConwayEra)
import System.Exit (ExitCode (..))

import Singular.CLI.Failure (failWithFields)
import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.Registry.LocknessKoios
    ( locknessKoiosBounded
    , tellingHandOver
    )
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.Wait (WaitFailure)
import Singular.Registry.Wallet (Wallet (..))

{- | The witness of every transaction of the bundle, in order, signed by the
wallet through the library's bundle signing; the first named refusal is a
client refusal.
-}
signBundle :: Wallet -> Bundle -> IO [DetachedWitness]
signBundle = signBundleWith (const id) []

{- | 'signBundle' with something done around each signature, told the
transaction's identity, and with what a refusal's receipt carries. A signature
that raises ends the same way, saying that signing failed and nothing of what
was raised; a cancellation, a timeout and any asynchronous exception pass.
-}
signBundleWith
    :: (Text -> IO DetachedWitness -> IO DetachedWitness)
    -> [(Text, Value)]
    -> Wallet
    -> Bundle
    -> IO [DetachedWitness]
signBundleWith around refused wallet bundle =
    bundleWitnesses signer bundle >>= \case
        Left refusal -> stop (renderSignRefusal refusal)
        Right witnesses -> pure (map snd witnesses)
  where
    stop why =
        failWithFields ClientRefusal (why <> "; nothing was sent") refused
    -- a signer's own text may carry anything: none of it is kept
    raised :: SomeException -> Maybe ()
    raised e
        | isJust (fromException e :: Maybe SomeAsyncException) = Nothing
        | isJust (fromException e :: Maybe WaitFailure) = Nothing
        | otherwise = Just ()
    signer =
        Signer $ \(TxBodyBytes body) ->
            around (hex (hashToBytes (hashWith @Blake2b_256 id body))) $ do
                -- forced here: a signature that raises does so before the
                -- caller takes it as made
                let (key, signature) = walletSignBody wallet body
                catchJust raised (evaluate (DetachedWitness key signature)) $
                    \() -> stop "signing failed"

{- | Send the signed bundle with the library's submitter, in the order of the
bundle, each member seen on the chain before the next. The fields the write's
receipt carries are the bundle's hash and one submission per transaction; a
run that did not send everything is the failure of its class, carrying the same
fields.
-}
submitSigned
    :: ProviderSettings
    -> Bundle
    -> ByteString
    -> [DetachedWitness]
    -> IO [(Text, Value)]
submitSigned = submitSignedTelling (\_ -> pure (pure ()))

{- | 'submitSigned', telling this each signed transaction just before it
goes to the provider. The action it gives is run where the ledger refused
the transaction. Nothing of what is sent, or when, changes.
-}
submitSignedTelling
    :: (ConwayTx -> IO (IO ()))
    -> ProviderSettings
    -> Bundle
    -> ByteString
    -> [DetachedWitness]
    -> IO [(Text, Value)]
submitSignedTelling handOver settings _bundle bytes witnesses = do
    -- a configuration that cannot be built is the library's unavailable
    -- backend, as the library's own construction answers it
    backend <-
        either Lib.unavailableChainBackend (uncurry Lib.ChainBackend)
            <$> locknessKoiosBounded settings
    submitBundle (telling backend) terms bytes witnesses >>= \case
        Left why ->
            failWithFields
                ClientRefusal
                why
                [ ("cause", toJSON ("bundle-refused" :: Text))
                , ("submissions", toJSON ([] :: [Value]))
                ]
        Right (receipt, code) -> do
            let fields =
                    [ ("bundleHash", toJSON (hex (bundleBytesHash bytes)))
                    , ("submissions", toJSON (map submissionOf (receiptEntries receipt)))
                    ]
            case code of
                ExitSuccess -> pure fields
                _ ->
                    failWithFields
                        (endingClass code)
                        ( maybe
                            (T.unpack (receiptOutcome receipt))
                            T.unpack
                            (receiptReason receipt)
                        )
                        (("cause", toJSON (receiptOutcome receipt)) : fields)
  where
    telling backend =
        backend
            { Lib.chainSubmitter =
                tellingHandOver
                    ( \sent -> case decodeSent sent of
                        Right tx -> handOver tx
                        Left _ -> pure (pure ())
                    )
                    (Lib.chainSubmitter backend)
            }
    decodeSent =
        decodeFullAnnotator (eraProtVerHigh @ConwayEra) "transaction" decCBOR
            . BL.fromStrict
    terms =
        SubmitTerms
            { termsMagic = providerMagic settings
            , termsConfirmSeconds = 600
            }

-- | One transaction of the library's receipt as a submission of the write's receipt.
submissionOf :: Entry -> Value
submissionOf entry =
    object $
        [ "identity" .= hex (entryIdentity entry)
        , "how" .= how
        ]
            <> extra
            <> ["claims" .= entryClaims entry]
  where
    (how, extra) = case entryOutcome entry of
        Confirmed done point ->
            ( case done of Sent -> "sent"; Found -> "found" :: Text
            , maybe [] pointFields point
            )
        SentUnknown -> ("sent-unknown", [])
        NotSent -> ("not-sent", [])
        Refused answer -> ("submission-refused", ["ledgerAnswer" .= answer])
    pointFields point =
        [ "chainPoint"
            .= object
                [ "slot" .= pointSlot point
                , "blockHash" .= hex (pointBlockHash point)
                ]
        , "confirmations" .= pointConfirmations point
        ]

-- | The outcome class a library exit status stands for.
endingClass :: ExitCode -> OutcomeClass
endingClass = \case
    ExitSuccess -> Success
    ExitFailure 10 -> ClientRefusal
    ExitFailure 11 -> LedgerRefusal
    ExitFailure 12 -> NodeUnavailable
    ExitFailure 13 -> Timeout
    ExitFailure 14 -> StaleState
    ExitFailure 16 -> ConcurrentWriter
    ExitFailure _ -> Partial

hex :: ByteString -> Text
hex = TE.decodeUtf8 . B16.encode
