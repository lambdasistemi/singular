{- |
Module      : Singular.Provider.Lockness.Verdict
Description : What is said of a submission in words that are Singular's own
License     : Apache-2.0

A service that answers a submission does so with bytes of its own choosing:
a refusal carries the node's verdict in words, with addresses, amounts and
script output in it, and a failure to answer carries whatever the transport
or the service said. What a command says, records and traces is made here:
the class of the outcome, the status, and names of ledger failures Singular
knows.
-}
module Singular.Provider.Lockness.Verdict
    ( refusalText
    , unknownText
    , unreadText
    , boundedAnswers
    ) where

import Control.Exception
    ( SomeAsyncException (..)
    , SomeException
    , fromException
    , throwIO
    , try
    )
import Control.Monad (guard)
import Data.Aeson (Value (Array, Object, String), decodeStrict')
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString (ByteString)
import Data.Char (isAlphaNum, isDigit, isSpace)
import Data.Containers.ListUtils (nubOrd)
import Data.Foldable (toList)
import Data.Set (Set)
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Text.Encoding (encodeUtf8)
import Lockness.Submit (SubmitResult (..), Submitter (..))

{- | The same submitter, whose answers carry no text of the service's: for a
submitter handed to code that publishes what it answers. A refusal carries
'refusalText', an outcome not known 'unknownText', and a submission that
throws is an outcome not known.
-}
boundedAnswers :: Submitter -> Submitter
boundedAnswers (Submitter send) = Submitter $ \transaction ->
    try (send transaction) >>= \case
        Left (e :: SomeException)
            | Just (SomeAsyncException _) <- fromException e -> throwIO e
            | otherwise -> pure (NotKnown unreadText)
        Right (Rejected body) ->
            pure (Rejected (encodeUtf8 (refusalText body)))
        Right (NotKnown why) -> pure (NotKnown (unknownText why))
        Right accepted -> pure accepted

{- | What is said of a submission whose outcome is not known: that the service
gave no answer, or the status it answered with, named as a redirect when it is
one. The library's reason can carry the transport's words, and none of them is
repeated.
-}
unknownText :: Text -> Text
unknownText reason
    | any
        (`Text.isPrefixOf` reason)
        ["no answer", "the transport failed"] =
        "the service gave no answer"
    | Just status <- statusAfter "status " = answered status
    | Just status <- statusAfter "a redirect (status " =
        "the service answered with a redirect (status "
            <> status
            <> "), which is not followed and says nothing about the \
               \transaction"
    | otherwise =
        "the service's answer names no outcome for this transaction"
  where
    -- the status only where the library's own words put it: a transport's
    -- failure can hold those words anywhere else
    statusAfter lead = do
        rest <- Text.stripPrefix lead reason
        let digits = Text.takeWhile isDigit (Text.take 3 rest)
        guard (not (Text.null digits))
        pure digits
    answered status =
        "the service answered with status "
            <> status
            <> ", which says nothing about the transaction"

-- | What is said of a submission that threw before an answer was read.
unreadText :: Text
unreadText = "the submission failed before any answer was read"

{- | What is said of a refused submission: that the ledger refused it, the
status, the kind of verdict when the body is the node's, and the failures the
verdict names, at most 'mostNames' of them. No byte of the body is repeated.
The submitter reports a refusal only for status 400.
-}
refusalText :: ByteString -> Text
refusalText body = case verdictOf body of
    Nothing -> refused "status 400" <> unnamed
    Just verdict ->
        let says = refused "TxCmdTxSubmitValidationError, status 400"
        in  case take mostNames (failuresIn verdict) of
                [] -> says <> unnamed
                names -> says <> ": " <> Text.unwords names
  where
    refused detail =
        "the ledger refused the transaction (" <> detail <> ")"
    unnamed = "; its answer names no failure Singular knows"

-- | The most failure names one refusal carries.
mostNames :: Int
mostNames = 8

-- | What the node said, when the body is its verdict on the transaction.
verdictOf :: ByteString -> Maybe Value
verdictOf body = case decodeStrict' body of
    Just (Object failure)
        | Just (String "TxSubmitFail") <- KeyMap.lookup "tag" failure
        , Just (Object command) <- KeyMap.lookup "contents" failure
        , Just (String "TxCmdTxSubmitValidationError") <-
            KeyMap.lookup "tag" command ->
            KeyMap.lookup "contents" command
    _ -> Nothing

{- | The known failure names in the verdict, each once, in their order: read
from the node's list of errors, or from the one reason a submission service
gives in words, and from nowhere else in it.
-}
failuresIn :: Value -> [Text]
failuresIn verdict =
    nubOrd (concatMap (namesIn True) (errorTexts verdict))

errorTexts :: Value -> [Text]
errorTexts = \case
    String said -> [said]
    Object verdict
        | Just (Object ledger) <- KeyMap.lookup "contents" verdict
        , Just (Array errors) <- KeyMap.lookup "error" ledger ->
            [said | String said <- toList errors]
    _ -> []

{- | The known names standing where the ledger's words put a constructor: at
the start, after an opening parenthesis or bracket or a comma, and after
another such name. Nothing inside quotes is read: that is where the ledger
repeats messages and script output. The first argument says whether a
constructor may stand here.
-}
namesIn :: Bool -> Text -> [Text]
namesIn here text = case Text.uncons text of
    Nothing -> []
    Just (c, rest)
        | c == '"' -> namesIn False (afterQuoted rest)
        | c == '(' || c == '[' || c == ',' -> namesIn True rest
        | isSpace c -> namesIn here rest
        | isAlphaNum c ->
            let (word, after) = Text.span isAlphaNum text
            in  if here && word `Set.member` knownFailures
                    then word : namesIn True after
                    else namesIn False after
        | otherwise -> namesIn False rest

-- | What follows a quoted text whose opening quote has been read.
afterQuoted :: Text -> Text
afterQuoted text =
    case Text.uncons (Text.dropWhile (\c -> c /= '"' && c /= '\\') text) of
        Just ('\\', escaped) -> afterQuoted (Text.drop 1 escaped)
        Just (_, after) -> after
        Nothing -> Text.empty

-- | The failure constructors of the ledger's submission rules, by name.
knownFailures :: Set Text
knownFailures =
    Set.fromList . Text.words $
        "ConwayUtxowFailure ConwayCertsFailure ConwayGovFailure \
        \ConwayWdrlNotDelegatedToDRep ConwayTreasuryValueMismatch \
        \ConwayTxRefScriptsSizeTooBig ConwayMempoolFailure \
        \ConwayWithdrawalsMissingAccounts ConwayIncompleteWithdrawals \
        \UtxoFailure InvalidWitnessesUTXOW MissingVKeyWitnessesUTXOW \
        \MissingScriptWitnessesUTXOW ScriptWitnessNotValidatingUTXOW \
        \MissingTxBodyMetadataHash MissingTxMetadata ConflictingMetadataHash \
        \InvalidMetadata ExtraneousScriptWitnessesUTXOW MissingRedeemers \
        \MissingRequiredDatums NotAllowedSupplementalDatums \
        \PPViewHashesDontMatch UnspendableUTxONoDatumHash ExtraRedeemers \
        \MalformedScriptWitnesses MalformedReferenceScripts \
        \ScriptIntegrityHashMismatch UtxosFailure BadInputsUTxO \
        \OutsideValidityIntervalUTxO MaxTxSizeUTxO InputSetEmptyUTxO \
        \FeeTooSmallUTxO ValueNotConservedUTxO WrongNetwork \
        \WrongNetworkWithdrawal OutputTooSmallUTxO OutputBootAddrAttrsTooBig \
        \OutputTooBigUTxO InsufficientCollateral ScriptsNotPaidUTxO \
        \ExUnitsTooBigUTxO CollateralContainsNonADA WrongNetworkInTxBody \
        \OutsideForecast TooManyCollateralInputs NoCollateralInputs \
        \IncorrectTotalCollateralField BabbageOutputTooSmallUTxO \
        \BabbageNonDisjointRefInputs ValidationTagMismatch CollectErrors \
        \NoRedeemer NoWitness NoCostModel BadTranslation PassedUnexpectedly \
        \FailedUnexpectedly PlutusFailure WithdrawalsNotInRewardsCERTS \
        \CertFailure DelegFailure PoolFailure GovCertFailure \
        \IncorrectDepositDELEG StakeKeyRegisteredDELEG \
        \StakeKeyNotRegisteredDELEG StakeKeyHasNonZeroAccountBalanceDELEG \
        \DelegateeDRepNotRegisteredDELEG DelegateeStakePoolNotRegisteredDELEG \
        \DepositIncorrectDELEG RefundIncorrectDELEG \
        \ConwayDRepAlreadyRegistered ConwayDRepNotRegistered \
        \ConwayDRepIncorrectDeposit ConwayCommitteeHasPreviouslyResigned \
        \ConwayDRepIncorrectRefund ConwayCommitteeIsUnknown \
        \StakePoolNotRegisteredOnKeyPOOL StakePoolRetirementWrongEpochPOOL \
        \StakePoolCostTooLowPOOL WrongNetworkPOOL PoolMedataHashTooBig \
        \VRFKeyHashAlreadyRegistered GovActionsDoNotExist MalformedProposal \
        \ProposalProcedureNetworkIdMismatch \
        \TreasuryWithdrawalsNetworkIdMismatch ProposalDepositIncorrect \
        \DisallowedVoters ConflictingCommitteeUpdate ExpirationEpochTooSmall \
        \InvalidPrevGovActionId VotingOnExpiredGovAction ProposalCantFollow \
        \InvalidGuardrailsScriptHash DisallowedProposalDuringBootstrap \
        \DisallowedVotesDuringBootstrap VotersDoNotExist \
        \ZeroTreasuryWithdrawals ProposalReturnAccountDoesNotExist \
        \TreasuryWithdrawalReturnAccountsDoNotExist UnelectedCommitteeVoters"
