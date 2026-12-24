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
import Singular.Registry.Wallet (Wallet (..), bech32Address)
import System.Directory (copyFile, listDirectory, removeFile)
import System.Exit (ExitCode (..))
import System.FilePath (takeFileName, (</>))
import Test.Hspec

spec :: Spec
spec = describe "one payment key, with and without a stake part" $ do
    describe "a write under an address that holds nothing" $
        it "says that the key's other addresses are not seen" $
            withRegistry $
                \rig token listed holding -> do
                    let empty = bech32Address (stakedAddress rig)
                        under verb flags = do
                            ran <-
                                runAt
                                    rig
                                    "proved"
                                    verb
                                    ( [verb]
                                        <> flags
                                        <> [ "--wallet-address"
                                           , empty
                                           , "--bundle"
                                           , rigDir rig </> (verb <> ".bundle")
                                           ]
                                    )
                            pure (verb, textAt "reason" (runReceipt ran))
                        on flags = ["--state-token", token] <> flags
                        payload = ["--payload", rigDir rig </> "payload.json"]
                    said <-
                        sequence
                            [ under "create" []
                            , under "insert" (on (["--key", "beta"] <> payload))
                            , under "fold" (on ["--pending", listed])
                            , under "reclaim" (on ["--pending", listed])
                            , under "cleanup" (on ["--pending", listed])
                            , under
                                "update"
                                (on (["--holding", holding] <> payload))
                            , under "terminate" (on ["--holding", holding])
                            ]
                    [ (verb, reason)
                      | (verb, reason) <- said
                      , not (saysNotSeen reason)
                      ]
                        `shouldBe` []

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
    saysNotSeen =
        maybe False $ \reason ->
            "only its own address was looked at, not the same key's address \
            \with another stake part or with none"
                `isInfixOf` T.unpack reason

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
    token <- succeeds "create" [] >>= field "stateToken"
    first <- book token "alpha" >>= field "pending"
    folded <- succeeds "fold" ["--state-token", token, "--pending", first]
    holding <- case reverse (submissionsOf (runReceipt folded)) of
        (_, tx, _, _) : _ -> pure (T.unpack tx <> "#1")
        [] -> fail "the fold submitted nothing"
    listed <- book token "gamma" >>= field "pending"
    use rig token listed holding

-- | The path of the bundle a staging saved.
savedBundle :: Run -> IO FilePath
savedBundle staged = case textAt "saved" =<< bundleOf staged of
    Just path -> pure (T.unpack path)
    Nothing ->
        fail
            ("the staging names no saved bundle: " <> show (runReceipt staged))
