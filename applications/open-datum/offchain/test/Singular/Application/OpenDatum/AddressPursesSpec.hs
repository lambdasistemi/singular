{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Application.OpenDatum.AddressPursesSpec
Description : One payment key, two addresses
License     : Apache-2.0

A wallet's address with a stake part and its address without one hold
their funds apart and share one journal and one lock. These examples run
the commands on the rig's chain under both.
-}
module Singular.Application.OpenDatum.AddressPursesSpec (spec) where

import Cardano.Crypto.Hash.Class (hashFromBytes)
import Cardano.Ledger.Address (Addr (..))
import Cardano.Ledger.Api.Tx.Out (mkBasicTxOut)
import Cardano.Ledger.BaseTypes (Network (..))
import Cardano.Ledger.Coin (Coin (..))
import Cardano.Ledger.Credential
    ( Credential (..)
    , StakeReference (..)
    )
import Cardano.Ledger.Keys (KeyHash (..))
import Cardano.Ledger.Mary.Value (MaryValue (..))
import Control.Monad (void)
import Data.Aeson qualified as Aeson
import Data.Aeson.KeyMap qualified as KeyMap
import Data.ByteString qualified as BS
import Data.List (isInfixOf, isPrefixOf, nub)
import Data.Maybe (fromJust)
import Data.Text qualified as T
import Singular.Application.OpenDatum.CommandRunSpec
    ( Rig (..)
    , Run (..)
    , runAt
    , submissionsOf
    , syntheticBlueprint
    , textAt
    , withRigOf
    )
import Singular.Registry.RawChainFixture
    ( fundOutputs
    )
import Singular.Registry.Wallet
    ( Wallet (..)
    , bech32Address
    , loadWallet
    )
import System.Directory (copyFile, listDirectory, removeFile)
import System.Exit (ExitCode (..))
import System.FilePath (takeFileName, (</>))
import Test.Hspec

spec :: Spec
spec = describe "one payment key, with and without a stake part" $ do
    describe "a write with nothing to spend" $ do
        it
            "says only this address was looked at, for an address with a \
            \stake part"
            $ withRegistry
            $ \rig token listed holding -> do
                let empty = stakedAddress rig
                    payload = ["--payload", rigDir rig </> "payload.json"]
                said <-
                    refusals
                        rig
                        (staging rig empty)
                        ( anyoneWrites rig token listed
                            <> [ ("reclaim", on token ["--pending", listed])
                               ,
                                   ( "update"
                                   , on token (["--holding", holding] <> payload)
                                   )
                               , ("terminate", on token ["--holding", holding])
                               ]
                        )
                said `shouldBe` []
        it
            "says the same for an address without a stake part"
            $ withRegistry
            $ \rig token listed _ -> do
                other <- walletAddr <$> loadWallet 42 (otherKey rig)
                refusals
                    rig
                    (staging rig other)
                    (anyoneWrites rig token listed)
                    `shouldReturn` []
        it "says the same for a key file" $
            withRegistry $
                \rig token listed _ ->
                    refusals
                        rig{rigKey = otherKey rig}
                        (const [])
                        (anyoneWrites rig token listed)
                        `shouldReturn` []

    describe "a bundle staged under one of the two" $
        do
            it
                "stops the other's next write, naming the address it was \
                \staged for"
                $ withRegistry
                $ \rig token _ _ -> do
                    fund rig (stakedAddress rig)
                    stopped rig token (stakedAddress rig) Nothing
            it "does so in the other direction too" $
                withRegistry $
                    \rig token _ _ -> do
                        fund rig (stakedAddress rig)
                        stopped
                            rig
                            token
                            (walletAddr (rigWallet rig))
                            (Just (stakedAddress rig))
            it "stops as before when the saved bundle cannot be read" $
                withRegistry $
                    \rig token _ _ -> do
                        fund rig (stakedAddress rig)
                        stage rig token (stakedAddress rig) "first"
                            >>= savedBundle
                            >>= removeFile
                        ran <- insert rig token "second" []
                        runExit ran `shouldBe` ExitFailure 19
                        fmap T.unpack (textAt "reason" (runReceipt ran))
                            `shouldSatisfy` maybe False unnamed
            it "names no address when the saved bundle is not the journalled one" $
                withRegistry $
                    \rig token _ _ -> do
                        fund rig (stakedAddress rig)
                        saved <-
                            stage rig token (stakedAddress rig) "first"
                                >>= savedBundle
                        -- another valid bundle of the same key, staged elsewhere
                        withRegistry $ \other otherToken _ _ -> do
                            stage
                                other
                                otherToken
                                (walletAddr (rigWallet other))
                                "first"
                                >>= savedBundle
                                >>= (`copyFile` saved)
                        ran <- insert rig token "second" []
                        runExit ran `shouldBe` ExitFailure 19
                        fmap T.unpack (textAt "reason" (runReceipt ran))
                            `shouldSatisfy` maybe False unnamed
                        (KeyMap.lookup "signers" =<< objectAt "pendingBundle" (runReceipt ran))
                            `shouldBe` Nothing
  where
    unnamed reason =
        "the journal holds bundle " `isPrefixOf` reason
            && ", waiting for signatures: " `isInfixOf` reason

{- | Stage under one address, then write under the other (the rig's key
when none is named).
-}
stopped :: Rig -> String -> Addr -> Maybe Addr -> IO ()
stopped rig token first second = do
    staged <- stage rig token first "first"
    -- a staged write leaves its bundle waiting for signatures
    runExit staged `shouldBe` ExitFailure 19
    (KeyMap.lookup "signers" =<< objectAt "bundle" (runReceipt staged))
        `shouldBe` Just (Aeson.toJSON [bech32Address first])
    ran <-
        insert rig token "second" $ case second of
            Nothing -> []
            Just address ->
                [ "--wallet-address"
                , bech32Address address
                , "--bundle"
                , rigDir rig </> "second.bundle"
                ]
    runExit ran `shouldBe` ExitFailure 19
    fmap T.unpack (textAt "reason" (runReceipt ran))
        `shouldSatisfy` maybe
            False
            (("staged for " <> bech32Address first) `isInfixOf`)
    (KeyMap.lookup "signers" =<< objectAt "pendingBundle" (runReceipt ran))
        `shouldBe` Just
            (Aeson.toJSON [bech32Address first])
    -- one wallet directory name holds the journal and the lock of both
    walletDirectories rig `shouldReturn` 1

{- | How many wallet directory names the rig's state directory holds, over
its networks and registries.
-}
walletDirectories :: Rig -> IO Int
walletDirectories rig = do
    let within dir = map (dir </>) <$> listDirectory dir
    networks <- within (rigDir rig </> "proved")
    registries <- concat <$> mapM within networks
    wallets <- mapM (\dir -> within (dir </> "wallets")) registries
    pure (length (nub (map takeFileName (concat wallets))))

stage :: Rig -> String -> Addr -> String -> IO Run
stage rig token address key =
    insert
        rig
        token
        key
        [ "--wallet-address"
        , bech32Address address
        , "--bundle"
        , rigDir rig </> (key <> ".bundle")
        ]

insert :: Rig -> String -> String -> [String] -> IO Run
insert rig token key signer =
    runAt
        rig
        "proved"
        "insert"
        ( [ "insert"
          , "--state-token"
          , token
          , "--key"
          , key
          , "--payload"
          , rigDir rig </> "payload.json"
          ]
            <> signer
        )

bundleOf :: Run -> Maybe Aeson.Value
bundleOf = fmap Aeson.Object . objectAt "bundle" . runReceipt

objectAt :: Aeson.Key -> Aeson.Value -> Maybe Aeson.Object
objectAt name = \case
    Aeson.Object receipt
        | Just (Aeson.Object found) <- KeyMap.lookup name receipt ->
            Just found
    _ -> Nothing

-- | The rig's payment key with a stake key.
stakedAddress :: Rig -> Addr
stakedAddress rig = case walletAddr (rigWallet rig) of
    Addr _ payment _ ->
        Addr
            Testnet
            payment
            ( StakeRefBase
                (KeyHashObj (KeyHash (fromJust (hashFromBytes stakeBytes))))
            )
    bootstrap -> bootstrap
  where
    stakeBytes = BS.replicate 28 0x33

-- | Give the chain one funding output at an address.
fund :: Rig -> Addr -> IO ()
fund rig address =
    void $ fundOutputs (rigChain rig) 2 [out]
  where
    out = mkBasicTxOut address (MaryValue (Coin 2_000_000_000) mempty)

{- | A registry with one key folded and held, and another booked and
waiting, both written with the rig's key.
-}
withRegistry :: (Rig -> String -> String -> String -> IO a) -> IO a
withRegistry use = withRigOf syntheticBlueprint pure $ \rig -> do
    let succeeds verb flags = do
            ran <- runAt rig "proved" verb (verb : flags)
            (runExit ran, runReceipt ran)
                `shouldSatisfy` ((== ExitSuccess) . fst)
            pure ran
        field name ran =
            maybe
                (fail ("no " <> show name <> " in the receipt"))
                (pure . T.unpack)
                (textAt name (runReceipt ran))
        book token key =
            succeeds
                "insert"
                [ "--state-token"
                , token
                , "--key"
                , key
                , "--payload"
                , rigDir rig </> "payload.json"
                ]
    BS.writeFile (otherKey rig) (BS.replicate 64 0x35)
    token <- succeeds "create" [] >>= field "stateToken"
    first <- book token "alpha" >>= field "pending"
    folded <- succeeds "fold" ["--state-token", token, "--pending", first]
    holding <- case reverse (submissionsOf (runReceipt folded)) of
        (_, tx, _, _) : _ -> pure (T.unpack tx <> "#1")
        [] -> fail "the fold submitted nothing"
    listed <- book token "gamma" >>= field "pending"
    use rig token listed holding

-- | The commands any wallet may run here, each with its flags.
anyoneWrites :: Rig -> String -> String -> [(String, [String])]
anyoneWrites rig token listed =
    [ ("create", [])
    ,
        ( "insert"
        , on
            token
            ["--key", "beta", "--payload", rigDir rig </> "payload.json"]
        )
    , ("fold", on token ["--pending", listed])
    , ("cleanup", on token ["--pending", listed])
    ]

on :: String -> [String] -> [String]
on token flags = ["--state-token", token] <> flags

-- | The flags that stage a command for a signer at this address.
staging :: Rig -> Addr -> String -> [String]
staging rig address verb =
    [ "--wallet-address"
    , bech32Address address
    , "--bundle"
    , rigDir rig </> (verb <> ".bundle")
    ]

{- | The commands whose refusal does not say that only the signer's own
address was looked at, with what they said.
-}
refusals
    :: Rig
    -> (String -> [String])
    -> [(String, [String])]
    -> IO [(String, Maybe T.Text)]
refusals rig signer commands = do
    said <- mapM run commands
    pure [(verb, reason) | (verb, reason) <- said, not (saysWhere reason)]
  where
    run (verb, flags) = do
        ran <- runAt rig "proved" verb (verb : flags <> signer verb)
        pure (verb, textAt "reason" (runReceipt ran))
    saysWhere =
        maybe False $ \reason ->
            "only this address was looked at, not the other addresses of \
            \the same key"
                `isInfixOf` T.unpack reason

-- | A second payment key, which the chain has given nothing.
otherKey :: Rig -> FilePath
otherKey rig = rigDir rig </> "other.skey"

-- | The path of the bundle a staging saved.
savedBundle :: Run -> IO FilePath
savedBundle staged = case textAt "saved" =<< bundleOf staged of
    Just path -> pure (T.unpack path)
    Nothing ->
        fail
            ("the staging names no saved bundle: " <> show (runReceipt staged))
