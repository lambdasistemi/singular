{- |
Module      : Singular.Registry.BundleInspection
Description : What a wallet owner checks in an unsigned bundle before signing it
License     : Apache-2.0

The ten checks of an unsigned bundle against the chain it is for. This
revision names the types and refuses every check, so that the proofs
that follow it fail for the absence of the checks.
-}
module Singular.Registry.BundleInspection
    ( ChainView (..)
    , Verdict (..)
    , Finding (..)
    , TransactionReport (..)
    , Report (..)
    , checkNames
    , inspectBundle
    , inspectDecoded
    , reportPasses
    , reportValue
    ) where

import Cardano.Ledger.Address (Addr)
import Cardano.Ledger.Api (PParams)
import Cardano.Ledger.Api.Tx.Out (TxOut)
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Slot (SlotNo)
import Cardano.Ledger.TxIn (TxIn)
import Cardano.Tx.Ledger (ConwayTx)
import Data.Aeson (Value (..))
import Data.Foldable (toList)
import Data.Map.Strict (Map)
import Data.Set (Set)
import Data.Text (Text)
import Data.Word (Word64)
import Singular.Registry.Bundle
    ( Bundle (..)
    , BundleTransaction (..)
    , decodeTransactionEnvelope
    )

-- | What the chain tells, read once before the inspection.
data ChainView = ChainView
    { viewParams :: PParams ConwayEra
    , viewTipSlot :: SlotNo
    , viewOutputs :: Map TxIn (TxOut ConwayEra)
    -- ^ the named outputs the chain holds as live
    , viewGone :: Set TxIn
    -- ^ the named outputs the chain no longer holds as live
    , viewPayers :: [Addr]
    -- ^ the addresses that must sign
    , viewReads :: [Text]
    -- ^ what was asked of the provider
    }

-- | The outcome of one check.
data Verdict = Passed | Failed
    deriving stock (Eq, Show)

-- | One check of one transaction.
data Finding = Finding
    { findingName :: Text
    , findingVerdict :: Verdict
    , findingDetail :: Text
    }
    deriving stock (Eq, Show)

-- | One transaction of the bundle with its findings.
data TransactionReport = TransactionReport
    { reportPosition :: Int
    , reportIdentity :: Text
    , reportFindings :: [Finding]
    }
    deriving stock (Eq, Show)

-- | The whole inspection.
data Report = Report
    { reportCommand :: Text
    , reportNetworkMagic :: Int
    , reportTipSlot :: SlotNo
    , reportReads :: [Text]
    , reportTransactions :: [TransactionReport]
    }
    deriving stock (Eq, Show)

-- | The names of the checks, in the order they are reported.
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

-- | Every transaction of the bundle against the chain view.
inspectBundle :: ChainView -> Bundle -> Report
inspectBundle chain bundle =
    Report
        { reportCommand = bundleCommand bundle
        , reportNetworkMagic = fromIntegral (bundleNetworkMagic bundle)
        , reportTipSlot = viewTipSlot chain
        , reportReads = viewReads chain
        , reportTransactions =
            inspectDecoded
                chain
                [ ( bundleTxDeadline entry
                  , decodeTransactionEnvelope (bundleTxEnvelope entry)
                  )
                | entry <- toList (bundleTransactions bundle)
                ]
        }

-- | The same, for transactions already decoded.
inspectDecoded
    :: ChainView
    -> [(Maybe Word64, Either String ConwayTx)]
    -> [TransactionReport]
inspectDecoded _ decoded =
    [ TransactionReport
        position
        "not inspected"
        [Finding name Failed "not implemented" | name <- checkNames]
    | (position, _) <- zip [1 ..] decoded
    ]

-- | Whether every check of every transaction passed.
reportPasses :: Report -> Bool
reportPasses _ = False

-- | The report as the one JSON value the command prints.
reportValue :: Report -> Value
reportValue _ = Null
