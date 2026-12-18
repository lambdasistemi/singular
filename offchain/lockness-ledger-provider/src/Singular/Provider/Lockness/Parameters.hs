{- |
Module      : Singular.Provider.Lockness.Parameters
Description : haskell-lockness protocol parameters as the ledger's
License     : Apache-2.0

Every Conway parameter is set from the answer; a value the ledger cannot
hold refuses the whole set by the parameter's name.
-}
module Singular.Provider.Lockness.Parameters
    ( ledgerParameters
    ) where

import Cardano.Ledger.Api.PParams
import Cardano.Ledger.BaseTypes
    ( BoundedRational (..)
    , EpochInterval (..)
    , ProtVer (..)
    , mkVersion64
    )
import Cardano.Ledger.Coin (Coin (..), CompactForm (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Conway.PParams
    ( DRepVotingThresholds (..)
    , PoolVotingThresholds (..)
    , ppCommitteeMaxTermLengthL
    , ppCommitteeMinSizeL
    , ppDRepActivityL
    , ppDRepDepositL
    , ppDRepVotingThresholdsL
    , ppGovActionDepositL
    , ppGovActionLifetimeL
    , ppMinFeeRefScriptCostPerByteL
    , ppPoolVotingThresholdsL
    )
import Cardano.Ledger.Plutus.CostModels
    ( CostModels
    , mkCostModel
    , mkCostModels
    )
import Cardano.Ledger.Plutus.ExUnits (ExUnits (..), Prices (..))
import Cardano.Ledger.Plutus.Language (Language (..))
import Data.Map.Strict qualified as Map
import Data.Ratio ((%))
import Data.Text (Text)
import Data.Text qualified as Text
import Lens.Micro ((&), (.~))
import Lockness.Seam.Objects qualified as O

-- | The ledger parameters of a provider's answer.
ledgerParameters
    :: O.ProtocolParameters -> Either Text (PParams ConwayEra)
ledgerParameters O.ProtocolParameters{..} = do
    major <-
        maybe
            (bad "protocol major version")
            Right
            (mkVersion64 (O.versionMajor ppProtocolVersion))
    influence <- ratio "pool pledge influence" ppPoolPledgeInfluence
    expansion <- ratio "monetary expansion" ppExpansionRate
    treasury <- ratio "treasury growth" ppTreasuryGrowthRate
    costModels <- languages ppCostModels
    memoryPrice <- ratio "memory price" (O.priceMem ppExecutionPrices)
    stepPrice <- ratio "step price" (O.priceSteps ppExecutionPrices)
    pool <- poolThresholds ppPoolVotingThresholds
    representative <- drepThresholds ppDrepVotingThresholds
    referenceScript <-
        ratio
            "reference script fee per byte"
            ppMinFeeRefScriptCostPerByte
    pure $
        emptyPParams
            & ppTxFeePerByteL .~ CoinPerByte (CompactCoin ppMinFeeA)
            & ppTxFeeFixedL .~ coin ppMinFeeB
            & ppMaxBBSizeL .~ ppMaxBlockBodySize
            & ppMaxTxSizeL .~ ppMaxTxSize
            & ppMaxBHSizeL .~ ppMaxBlockHeaderSize
            & ppKeyDepositL .~ coin ppKeyDeposit
            & ppPoolDepositL .~ coin ppPoolDeposit
            & ppEMaxL .~ EpochInterval ppMaxEpoch
            & ppNOptL .~ ppNOpt
            & ppA0L .~ influence
            & ppRhoL .~ expansion
            & ppTauL .~ treasury
            & ppProtocolVersionL
                .~ ProtVer major (fromIntegral (O.versionMinor ppProtocolVersion))
            & ppMinPoolCostL .~ coin ppMinPoolCost
            & ppCoinsPerUTxOByteL
                .~ CoinPerByte (CompactCoin ppCoinsPerUtxoByte)
            & ppCostModelsL .~ costModels
            & ppPricesL .~ Prices memoryPrice stepPrice
            & ppMaxTxExUnitsL .~ units ppMaxTxExUnits
            & ppMaxBlockExUnitsL .~ units ppMaxBlockExUnits
            & ppMaxValSizeL .~ fromIntegral ppMaxValueSize
            & ppCollateralPercentageL .~ fromIntegral ppCollateralPercentage
            & ppMaxCollateralInputsL .~ fromIntegral ppMaxCollateralInputs
            & ppPoolVotingThresholdsL .~ pool
            & ppDRepVotingThresholdsL .~ representative
            & ppCommitteeMinSizeL .~ fromIntegral ppMinCommitteeSize
            & ppCommitteeMaxTermLengthL .~ EpochInterval ppCommitteeTermLimit
            & ppGovActionLifetimeL .~ EpochInterval ppGovActionValidityPeriod
            & ppGovActionDepositL .~ coin ppGovActionDeposit
            & ppDRepDepositL .~ coin ppDrepDeposit
            & ppDRepActivityL .~ EpochInterval ppDrepInactivityPeriod
            & ppMinFeeRefScriptCostPerByteL .~ referenceScript
  where
    coin = Coin . toInteger
    units (O.ExUnits memory steps) =
        ExUnits (fromIntegral memory) (fromIntegral steps)

bad :: Text -> Either Text a
bad name =
    Left ("the provider's " <> name <> " is not one the ledger holds")

ratio :: (BoundedRational r) => Text -> O.Ratio -> Either Text r
ratio name (O.Ratio numerator denominator)
    | denominator == 0 = bad name
    | otherwise =
        maybe
            (bad name)
            Right
            ( boundRational
                (toInteger numerator % toInteger denominator)
            )

languages :: O.CostModels -> Either Text CostModels
languages (O.CostModels one two three) = do
    models <-
        traverse
            model
            [ (PlutusV1, one)
            , (PlutusV2, two)
            , (PlutusV3, three)
            ]
    pure (mkCostModels (Map.fromList (concat models)))
  where
    model (language, values)
        | null values = Right []
        | otherwise =
            either
                (Left . Text.pack . show)
                (\built -> Right [(language, built)])
                (mkCostModel language values)

poolThresholds
    :: O.PoolVotingThresholds -> Either Text PoolVotingThresholds
poolThresholds O.PoolVotingThresholds{..} =
    PoolVotingThresholds
        <$> ratio "pool vote threshold" poolMotionNoConfidence
        <*> ratio "pool vote threshold" poolCommitteeNormal
        <*> ratio "pool vote threshold" poolCommitteeNoConfidence
        <*> ratio "pool vote threshold" poolHardForkInitiation
        <*> ratio "pool vote threshold" poolSecurityRelevantParameter

drepThresholds
    :: O.DrepVotingThresholds -> Either Text DRepVotingThresholds
drepThresholds O.DrepVotingThresholds{..} =
    DRepVotingThresholds
        <$> threshold drepMotionNoConfidence
        <*> threshold drepCommitteeNormal
        <*> threshold drepCommitteeNoConfidence
        <*> threshold drepUpdateConstitution
        <*> threshold drepHardForkInitiation
        <*> threshold drepPpNetworkGroup
        <*> threshold drepPpEconomicGroup
        <*> threshold drepPpTechnicalGroup
        <*> threshold drepPpGovernanceGroup
        <*> threshold drepTreasuryWithdrawal
  where
    threshold
        :: (BoundedRational r) => O.Ratio -> Either Text r
    threshold = ratio "representative vote threshold"
