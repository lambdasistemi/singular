{-# LANGUAGE LambdaCase #-}

{- |
Module      : Singular.State.Records
Description : The datum and the actions of the Singular state validator, as Plutus Data
License     : Apache-2.0

What the state validator reads and the builders write: the root-only state
datum, the actions of its mint and the redeemer of its spend, each in the
Plutus Data layout the validator decodes. The layout follows the validator's
types (@singular_state\/state@, @singular_state\/genesis@,
@singular_state\/fold@). The same functions decode a transaction's redeemers,
so a registry's history can be read with the bytes the builders wrote.
-}
module Singular.State.Records
    ( -- * The datums at the state script
      stateDatum
    , decodeStateDatum
    , locatorDatum
    , decodeLocatorDatum
    , configurationTerms

      -- * The mint
    , genesisRedeemer
    , decodeGenesisRedeemer
    , foldedRedeemer

      -- * The spend
    , Change (..)
    , foldRedeemer
    , decodeFoldRedeemer
    ) where

import Data.ByteString (ByteString)
import Data.Word (Word16)
import PlutusCore.Data qualified as PLC
import PlutusTx.Builtins.Internal (BuiltinData (..))
import PlutusTx.IsData.Class (FromData (..), ToData (..))

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Hashes (unsafeMakeSafeHash)
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))

import Singular.Registry.Types (ProofStep)
import Singular.State.Preimage (seedData)

-- | The datum of a state output: the root of the registry's trie (constructor 0).
stateDatum :: ByteString -> PLC.Data
stateDatum root = PLC.Constr 0 [PLC.B root]

-- | The root a state datum carries.
decodeStateDatum :: PLC.Data -> Maybe ByteString
decodeStateDatum = \case
    PLC.Constr 0 [PLC.B root] -> Just root
    _ -> Nothing

{- | The five terms of a configuration record, in the order of the record: the
registration cost, the minimum tip, the process time, the retract time and the
booking width. The record is constructor 0 holding one constructor 0 of five
integers; nothing else is a configuration record. The terms are returned as
they are on the wire, a signed integer, so that the reader can tell a record
with a negative term from a datum that is no record.
-}
configurationTerms :: PLC.Data -> Maybe [Integer]
configurationTerms = \case
    PLC.Constr 0 [PLC.Constr 0 terms]
        | length terms == 5 -> traverse integer terms
    _ -> Nothing
  where
    integer = \case
        PLC.I n -> Just n
        _ -> Nothing

{- | The datum of a locator output (constructor 1): the seed the registry was
created from and the application it was opened with.
-}
locatorDatum :: TxIn -> ByteString -> PLC.Data
locatorDatum seed application =
    PLC.Constr 1 [seedData seed, PLC.B application]

-- | The seed and the application a locator datum records.
decodeLocatorDatum :: PLC.Data -> Maybe (TxIn, ByteString)
decodeLocatorDatum = \case
    PLC.Constr 1 [seed, PLC.B application] ->
        (,) <$> decodeReference seed <*> pure application
    _ -> Nothing

{- | The redeemer of the state policy that creates the registry of a seed,
opened with an application.
-}
genesisRedeemer :: TxIn -> ByteString -> PLC.Data
genesisRedeemer seed application =
    PLC.Constr 0 [seedData seed, PLC.B application]

-- | The seed and the application a genesis redeemer names.
decodeGenesisRedeemer :: PLC.Data -> Maybe (TxIn, ByteString)
decodeGenesisRedeemer = \case
    PLC.Constr 0 [reference, PLC.B application] ->
        (,) <$> decodeReference reference <*> pure application
    _ -> Nothing

{- | The redeemer of a state policy mint that belongs to a fold: the spend of
the state output decides it.
-}
foldedRedeemer :: PLC.Data
foldedRedeemer = PLC.Constr 1 []

-- | One registration or termination change, in the validator's @Change@ order.
data Change
    = Register
        { changeRequest :: TxIn
        -- ^ The pending registration the change consumes
        , changeKey :: ByteString
        , changeHolding :: Integer
        -- ^ The index of the output that holds the key's token
        , changeDeposit :: Integer
        , changeProof :: [ProofStep]
        -- ^ The proof that the key was absent, read after its insertion
        }
    | Terminate
        { changeRequest :: TxIn
        , changeKey :: ByteString
        , changeProof :: [ProofStep]
        }
    deriving stock (Eq, Show)

{- | The redeemer of a state output: the seed and the application that open the
state name of the registry, and the changes.
-}
foldRedeemer :: TxIn -> ByteString -> [Change] -> PLC.Data
foldRedeemer seed application changes =
    PLC.Constr
        0
        [seedData seed, PLC.B application, PLC.List (map change changes)]
  where
    change = \case
        Register request key holding deposit proof ->
            PLC.Constr
                0
                [ seedData request
                , PLC.B key
                , PLC.I holding
                , PLC.I deposit
                , proofData proof
                ]
        Terminate request key proof ->
            PLC.Constr 1 [seedData request, PLC.B key, proofData proof]

-- | The seed, the application and the changes a fold redeemer carries.
decodeFoldRedeemer
    :: PLC.Data -> Maybe (TxIn, ByteString, [Change])
decodeFoldRedeemer = \case
    PLC.Constr 0 [seed, PLC.B application, PLC.List changes] ->
        (,,)
            <$> decodeReference seed
            <*> pure application
            <*> traverse change changes
    _ -> Nothing
  where
    change = \case
        PLC.Constr 0 [request, PLC.B key, PLC.I holding, PLC.I deposit, proof] ->
            Register
                <$> decodeReference request
                <*> pure key
                <*> pure holding
                <*> pure deposit
                <*> decodeProof proof
        PLC.Constr 1 [request, PLC.B key, proof] ->
            Terminate
                <$> decodeReference request
                <*> pure key
                <*> decodeProof proof
        _ -> Nothing

proofData :: [ProofStep] -> PLC.Data
proofData steps =
    PLC.List [d | step <- steps, let BuiltinData d = toBuiltinData step]

decodeProof :: PLC.Data -> Maybe [ProofStep]
decodeProof = \case
    PLC.List steps -> traverse (fromBuiltinData . BuiltinData) steps
    _ -> Nothing

{- | A reference to an output. The index is the ledger's 16-bit output index: a
wider number names no output and is never narrowed to one that does.
-}
decodeReference :: PLC.Data -> Maybe TxIn
decodeReference = \case
    PLC.Constr 0 [PLC.B bytes, PLC.I index]
        | index >= 0
        , index <= toInteger (maxBound :: Word16)
        , Just hash <- hashFromBytes bytes ->
            Just
                (TxIn (TxId (unsafeMakeSafeHash hash)) (TxIx (fromInteger index)))
    _ -> Nothing
