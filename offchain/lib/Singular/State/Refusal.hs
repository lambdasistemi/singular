{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.State.Refusal
Description : Why a builder of the Singular state declines to build a transaction
License     : Apache-2.0

A builder returns a 'Refusal' instead of a transaction it knows the Singular
state validator, the application's validator or the ledger would refuse. Every
refusal names a fact about the chain or the arguments that the caller can act
on. A failed read of the chain is not a refusal: it throws, as the other
builders' reads do.
-}
module Singular.State.Refusal
    ( Refusal (..)
    , CapacityLimit (..)
    , capacityMessage
    , Shortfall (..)
    , Missing (..)
    , missingLovelace
    , shortfallMessage
    , shortfallFields
    ) where

import Data.Aeson (Value, toJSON)
import Data.ByteString (ByteString)
import Data.List.NonEmpty (NonEmpty)
import Data.Text (Text)
import Data.Text qualified as Text

import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Hashes (ScriptHash)
import Cardano.Ledger.TxIn (TxIn)

import Singular.Registry.TrieState (RegistryIdentity, TrieFailure)

-- | Actual work or bytes exceeding the observed protocol limit: used, limit.
data CapacityLimit
    = TransactionSize Integer Integer
    | ExecutionMemory Integer Integer
    | ExecutionSteps Integer Integer
    deriving stock (Eq, Show)

-- | Name the actual protocol capacity, measured work and limit in plain text.
capacityMessage :: CapacityLimit -> Text
capacityMessage limit = Text.pack $ case limit of
    TransactionSize used allowed ->
        "the transaction size "
            <> show used
            <> " bytes exceeds the limit "
            <> show allowed
            <> " bytes"
    ExecutionMemory used allowed ->
        "the execution memory "
            <> show used
            <> " exceeds the limit "
            <> show allowed
    ExecutionSteps used allowed ->
        "the execution steps "
            <> show used
            <> " exceed the limit "
            <> show allowed

-- | A wallet the builder could not build a transaction from.
data Shortfall = Shortfall
    { shortWallet :: Text
    -- ^ The wallet's address
    , shortOutputs :: [Coin]
    -- ^ The lovelace of each ada-only output at the address
    , shortFunding :: [Coin]
    -- ^ The lovelace of each wallet output the transaction spends
    , shortMissing :: Missing
    -- ^ What the builder found missing
    }
    deriving stock (Eq, Show)

-- | What the one build that failed found missing.
data Missing
    = {- | The lovelace the outputs spent lack to pay for the outputs, the
      deposits, the donation and the fee
      -}
      PaymentShort Coin
    | -- | What the collateral output holds, and what is needed
      CollateralShort Coin Coin
    | -- | What the change would hold, and the least the ledger lets it hold
      ChangeShort Coin Coin
    deriving stock (Eq, Show)

-- | The lovelace to add, as far as the failed build tells.
missingLovelace :: Missing -> Integer
missingLovelace = \case
    PaymentShort (Coin short) -> short
    CollateralShort (Coin held) (Coin needed) -> needed - held
    ChangeShort (Coin held) (Coin least) -> least - held

-- | A shortfall in a sentence.
shortfallMessage :: Shortfall -> Text
shortfallMessage Shortfall{..} =
    Text.concat
        [ "the wallet at " <> shortWallet <> " is too small: "
        , lacking
        , ". It may spend "
        , counted (length shortOutputs)
        , " holding "
        , amount (sum held)
        , " lovelace together, the largest "
        , amount (maximum (0 : held))
        , ". Add at least "
        , amount add
        , " lovelace"
        , inOneOutput
        , lastClause
        ]
  where
    held = [c | Coin c <- shortOutputs]
    add = missingLovelace shortMissing
    amount :: (Show a) => a -> Text
    amount = Text.pack . show
    counted 1 = "1 ada-only output"
    counted n = amount n <> " ada-only outputs"
    lacking = case shortMissing of
        PaymentShort _ -> "the payment is " <> amount add <> " lovelace short"
        CollateralShort (Coin holds) (Coin needed) ->
            "the collateral is "
                <> amount add
                <> " lovelace short: it needs "
                <> amount needed
                <> " and the output securing it holds "
                <> amount holds
        ChangeShort (Coin holds) (Coin least) ->
            "the change would hold "
                <> amount holds
                <> " lovelace and the ledger needs at least "
                <> amount least
                <> " in it, "
                <> amount add
                <> " short"
    -- the builder checks the collateral before it looks at the payment
    lastClause = case shortMissing of
        CollateralShort _ _ ->
            "; this is for the collateral alone: the payment, its deposits \
            \and the fee may need more"
        _ -> "; the fee and the change may ask for a little more"
    -- a transaction funded from one output is not helped by a second one
    inOneOutput = case shortFunding of
        [Coin funding] ->
            ": a transaction is funded from one output, so send one holding \
            \at least "
                <> amount (funding + add)
        _ -> ""

-- | A shortfall's amounts, as the fields of a receipt.
shortfallFields :: Shortfall -> [(Text, Value)]
shortfallFields Shortfall{..} =
    [ ("walletAddress", toJSON shortWallet)
    , ("walletOutputs", toJSON (length held))
    , ("walletLovelace", toJSON (sum held))
    , ("walletLargestLovelace", toJSON (maximum (0 : held)))
    , ("fundingLovelace", toJSON (sum [c | Coin c <- shortFunding]))
    , ("shortfallLovelace", toJSON (missingLovelace shortMissing))
    ]
        <> case shortMissing of
            PaymentShort _ -> [("shortfall", "payment")]
            CollateralShort (Coin holds) (Coin needed) ->
                [ ("shortfall", "collateral")
                , ("collateralLovelace", toJSON holds)
                , ("requiredCollateralLovelace", toJSON needed)
                ]
            ChangeShort (Coin holds) (Coin least) ->
                [ ("shortfall", "change")
                , ("changeLovelace", toJSON holds)
                , ("leastChangeLovelace", toJSON least)
                ]
  where
    held = [c | Coin c <- shortOutputs]

-- | Why a builder declined.
data Refusal
    = -- | The payer's address holds no ADA-only output for fee and collateral.
      PayerHasNoFunding
    | -- | The payer's payment credential is a script, which cannot sign.
      PayerIsNotAKey
    | -- | The seed is not an unspent output of the payer.
      SeedNotAtPayer TxIn
    | -- | The reference output named for a script is not on the chain.
      ReferenceScriptMissing TxIn
    | {- | The reference output carries no script, or another one: the hash it
      carries, when it carries a script, and the expected hash.
      -}
      ReferenceScriptMismatch TxIn (Maybe ScriptHash) ScriptHash
    | -- | No output holds the state token of the registry.
      NoRegistryState RegistryIdentity
    | -- | Several outputs hold the state token; the count found.
      AmbiguousRegistryState Int
    | -- | The output that holds the state token is not a state of the registry.
      NotARegistryState TxIn
    | -- | The registry's public history cannot be replayed into its trie.
      TrieRefused TrieFailure
    | -- | There is nothing to fold.
      NothingToFold
    | {- | There is nothing to fold, and these outputs hold an approval with a
      datum that cannot be read.
      -}
      NothingReadable (NonEmpty TxIn)
    | -- | The same pending registration is named twice.
      DuplicateRequest TxIn
    | -- | Two pending registrations name the same key.
      DuplicateKey ByteString
    | -- | The key is already registered: its leaf is not unknown.
      KeyAlreadyRegistered ByteString
    | -- | A termination can only consume an active key.
      KeyNotActive ByteString
    | -- | The output to fold is not on the chain.
      PendingNotFound TxIn
    | {- | The output is not a pending registration the application decodes and
      authenticates: it holds no approval, or another, than the registration
      it carries commits.
      -}
      NotAPendingRegistration TxIn
    | -- | The pending registration belongs to another registry.
      PendingOfAnotherRegistry TxIn
    | {- | The deposit is below the minimum ADA of the holding it commits, so
      no fold could ever deliver it; the deposit and that minimum.
      -}
      DepositBelowHolding TxIn Coin Coin
    | -- | No validity interval at the tip ends before every processing deadline.
      ProcessingWindowClosed
    | -- | The transaction builder itself failed; its message.
      BuildFailed Text
    | -- | The actual built transaction exceeds this protocol capacity.
      CapacityExceeded CapacityLimit
    | -- | The wallet cannot carry the transaction.
      WalletTooSmall Shortfall
    deriving stock (Eq, Show)
