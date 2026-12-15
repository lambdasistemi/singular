{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.CLI.WriteSubmit
Description : A registry write signs and submits through the wallet library
License     : Apache-2.0

A registry write that signs from a vault stages its run as one bundle, signs
every member with the wallet library's bundle signing and sends them with the
wallet library's submitter. This module is the seam: the settings of the write
become the library's provider settings, the library's receipt becomes the
fields of the write's receipt, and the library's exit status becomes the
write's outcome class. Nothing here signs or sends by itself.
-}
module Singular.CLI.WriteSubmit
    ( signBundle
    , submitSigned
    , submissionOf
    , endingClass
    , libraryProvider
    ) where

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
import Data.Aeson (Value, object, toJSON, (.=))
import Data.ByteString (ByteString)
import Data.ByteString.Base16 qualified as B16
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import System.Exit (ExitCode (..))

import Singular.CLI.Failure (failWith, failWithFields)
import Singular.CLI.Receipt (OutcomeClass (..))
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.Wallet (Wallet (..))

{- | The witness of every transaction of the bundle, in order, signed by the
wallet through the library's bundle signing; the first named refusal is a
client refusal.
-}
signBundle :: Wallet -> Bundle -> IO [DetachedWitness]
signBundle wallet bundle =
    bundleWitnesses signer bundle >>= \case
        Left refusal -> failWith ClientRefusal (renderSignRefusal refusal)
        Right witnesses -> pure (map snd witnesses)
  where
    signer =
        Signer $ \(TxBodyBytes body) ->
            let (key, signature) = walletSignBody wallet body
            in  pure (DetachedWitness key signature)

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
submitSigned settings _bundle bytes witnesses = do
    backend <- Lib.koiosChainBackend (libraryProvider settings)
    submitBundle backend terms bytes witnesses >>= \case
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

-- | The write's provider settings as the library reads them.
libraryProvider :: ProviderSettings -> Lib.ProviderSettings
libraryProvider settings =
    Lib.ProviderSettings
        { Lib.koiosUrl = providerUrl settings
        , Lib.koiosTokenFile = providerTokenFile settings
        , Lib.koiosNetworkTime = providerTimeDirectory settings
        , Lib.koiosMagic = providerMagic settings
        }

hex :: ByteString -> Text
hex = TE.decodeUtf8 . B16.encode
