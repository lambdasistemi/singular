{- |
Module      : Singular.Provider.Lockness.Fixtures
Description : What the specs of the adapter share
License     : Apache-2.0

The assets, scripts and addresses of the recordings, and the adapter built
over a provider with the pinned preprod time source and no submission.
-}
module Singular.Provider.Lockness.Fixtures
    ( network
    , otherNetwork
    , noSubmitter
    , adapter
    , observedAdapter
    , withAdapter
    , withSession
    , fact
    , registryToken
    , policy8ac9
    , mintedAsset
    , scriptC05d
    , scriptA93d
    , stakeScript
    , registeredScript
    , assetOfHex
    , scriptHash
    , expectedRefs
    , expectedEntries
    , textAt
    , lockInput
    ) where

import Cardano.Crypto.Hash (hashFromBytes)
import Cardano.Crypto.Hash.Class (hashToBytes)
import Cardano.Ledger.Api.Tx.Out (TxOut)
import Cardano.Ledger.BaseTypes (TxIx (..))
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Hashes (ScriptHash (..), extractHash)
import Cardano.Ledger.Mary.Value (AssetName (..), PolicyID (..))
import Cardano.Ledger.TxIn (TxId (..), TxIn (..))
import Codec.Binary.Bech32 qualified as Bech32
import Data.Aeson (Value (..))
import Data.Aeson.KeyMap qualified as KM
import Data.ByteString qualified as BS
import Data.ByteString.Short qualified as SBS
import Data.List (sort)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as Text
import Data.Vector qualified as V
import Lockness.Seam.Objects qualified as O
import Lockness.Seam.Provider (Provider)
import Lockness.Submit (Submitter (..))
import Singular.Provider.Lockness
    ( locknessLedgerProvider
    , locknessLedgerProviderObserved
    )
import Singular.Provider.Lockness.Operations (Operation)
import Singular.Provider.Lockness.Recorded
    ( Recording
    , expectedJson
    , recordedOutput
    , textAt
    , txIn
    , unhex
    )
import Singular.Registry.Evidence
    ( Evidenced (..)
    , NoWitness
    , SessionId
    )
import Singular.Registry.LedgerProvider
    ( Acquisition (..)
    , Asset
    , LedgerProvider (..)
    , Network (..)
    , ReadFailure
    , Session
    )
import Singular.Registry.TimeSource (loadPinnedSource)

network, otherNetwork :: Network
network = Network 1
otherNetwork = Network 42

-- | A submitter no read may reach.
noSubmitter :: Submitter
noSubmitter = Submitter (const (fail "no submission in this case"))

-- | The adapter over a provider, for preprod.
adapter :: Provider -> Submitter -> LedgerProvider NoWitness IO
adapter =
    locknessLedgerProvider network (loadPinnedSource 1 Nothing)

-- | The adapter reporting each operation it asks of the provider.
observedAdapter
    :: (SessionId -> Operation -> IO ())
    -> Provider
    -> LedgerProvider NoWitness IO
observedAdapter note provider =
    locknessLedgerProviderObserved
        note
        network
        (loadPinnedSource 1 Nothing)
        provider
        noSubmitter

withAdapter
    :: Provider -> (LedgerProvider NoWitness IO -> IO a) -> IO a
withAdapter p use = use (adapter p noSubmitter)

-- | A session at the tip of preprod.
withSession
    :: Provider -> (Session NoWitness IO -> IO a) -> IO a
withSession p use =
    withAdapter p $ \provider ->
        acquire provider (Latest network) use
            >>= either (fail . show) pure

-- | The value of a read that answered.
fact :: IO (Either ReadFailure (Evidenced NoWitness a)) -> IO a
fact action = action >>= either (fail . show) (pure . value)

scriptHash :: Text -> ScriptHash
scriptHash =
    ScriptHash
        . fromMaybe (error "not a script hash")
        . hashFromBytes
        . unhex

assetOfHex :: Text -> Text -> Asset
assetOfHex policy name =
    ( PolicyID (scriptHash policy)
    , AssetName (SBS.toShort (unhex name))
    )

policy8ac9 :: PolicyID
policy8ac9 =
    PolicyID $
        scriptHash
            "8ac9562f5fb6be9b9b913ae2ad2cc1d9e038f7f7039256f1ac9f7a62"

-- | The state token of the preprod registry.
registryToken :: Asset
registryToken =
    assetOfHex
        "8ac9562f5fb6be9b9b913ae2ad2cc1d9e038f7f7039256f1ac9f7a62"
        "bb41081f54d9c2cad883dbefe690affb0db49cff800e7574822fd1f57d76e778"

-- | The asset of the recorded mint record.
mintedAsset :: Asset
mintedAsset =
    assetOfHex
        "7c58a200ab88798562d98e3223dff44d27e2be29b18387c1b1bd450c"
        "1ffd2d0deb7896e08eda018f071f4fe15e542d3c603a430e974730358a1de516"

scriptC05d, scriptA93d :: ScriptHash
scriptC05d =
    scriptHash
        "7c58a200ab88798562d98e3223dff44d27e2be29b18387c1b1bd450c"
scriptA93d =
    scriptHash
        "4d31c0bffb84f13bc885c4ccd55e70eab8cdb0e9a36a64115eafd0e3"

-- | A script whose stake credential the recordings show registered.
registeredScript :: ScriptHash
registeredScript =
    stakeScript
        "stake_test17zy7ujlley7twgsnlqmpkue5338vgkqucz2uky864020czgktxcpl"

-- | The script of a stake address written in bech32.
stakeScript :: Text -> ScriptHash
stakeScript address = case Bech32.decodeLenient address of
    Right (_, part)
        | Just bytes <- Bech32.dataPartToBytes part ->
            ScriptHash
                . fromMaybe (error "not a script stake address")
                . hashFromBytes
                $ BS.drop 1 bytes
    _ -> error ("not a stake address: " <> Text.unpack address)

-- | The references of an @expected/@ outputs file, ascending.
expectedRefs :: FilePath -> IO [TxIn]
expectedRefs name = do
    value' <- expectedJson name
    case value' of
        Object o
            | Just (Array inputs) <- KM.lookup "inputs" o ->
                pure
                    . sort
                    $ [txIn t | String t <- V.toList inputs]
        _ -> fail (name <> " has no inputs")

{- | The outputs an @expected/@ file names, with the bytes the ledger reads in
the recorded transactions.
-}
expectedEntries
    :: [Recording]
    -> FilePath
    -> IO [(TxIn, TxOut ConwayEra)]
expectedEntries recordings name = do
    refs <- expectedRefs name
    pure [(r, recordedOutput recordings r) | r <- refs]

-- | A ledger reference as haskell-lockness writes it.
lockInput :: TxIn -> O.TxInput
lockInput (TxIn (TxId key) (TxIx index)) =
    O.TxInput
        (O.TxId (hashToBytes (extractHash key)))
        (fromIntegral index)
