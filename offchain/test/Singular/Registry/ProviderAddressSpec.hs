{- |
Module      : Singular.Registry.ProviderAddressSpec
Description : A provider's address is shown without its secret parts
License     : Apache-2.0
-}
module Singular.Registry.ProviderAddressSpec (spec) where

import Control.Monad (forM_)
import Data.List (isInfixOf)
import Data.Maybe (catMaybes, fromJust, fromMaybe, isNothing)
import Singular.Registry.ProviderAddress
    ( addressAsGiven
    , notAnAddress
    , providerAddress
    , shownAddress
    , shownWord
    )
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.Runner (runnerSettings)
import Test.Hspec
import Test.QuickCheck

spec :: Spec
spec = do
    it "shows no user, password, query or fragment, whatever holds it" $
        property $
            forAll genAddress $ \(secrets, given, plain) ->
                let address = fromJust (providerAddress given)
                    shows' =
                        [ show address
                        , show (Just [address])
                        , show (ProviderSettings address 1 Nothing Nothing)
                        ]
                in  conjoin
                        [ shownAddress address === plain
                        , addressAsGiven address === given
                        , show address === show plain
                        , counterexample (unwords shows') $
                            not
                                ( or
                                    [ secret `isInfixOf` shown
                                    | secret <- secrets
                                    , shown <- shows'
                                    ]
                                )
                        ]
    it "refuses an address whose password ends the host early" $
        forM_ ("/?#" :: String) $ \mark ->
            forM_ ["12", "ab", ""] $ \start ->
                providerAddress
                    ("http://user:" <> start <> [mark] <> "rest@host:9/api/v1")
                    `shouldSatisfy` isNothing
    it "refuses what is no http or https address"
        $ forM_
            [ ""
            , "host:9/api/v1"
            , "htp://host/api/v1"
            , "http:/host"
            , "http://host:port/api/v1"
            ]
        $ \given ->
            providerAddress given `shouldSatisfy` isNothing
    it "names the setting that gave a runner an address it cannot read" $ do
        let rest = ["--network-magic", "42", "--signing-key", "payment.skey"]
            unread = "htp://user:secret@host"
        runnerSettings rest [("SINGULAR_KOIOS_URL", unread)]
            `shouldBe` Left ("SINGULAR_KOIOS_URL " <> notAnAddress)
        runnerSettings ("--koios-url" : unread : rest) []
            `shouldBe` Left ("--koios-url " <> notAnAddress)
    it "names the setting that gave a runner an empty address" $ do
        let rest = ["--network-magic", "42", "--signing-key", "payment.skey"]
        runnerSettings rest [("SINGULAR_KOIOS_URL", "")]
            `shouldBe` Left "SINGULAR_KOIOS_URL needs a nonempty value"
        runnerSettings ("--koios-url" : "" : rest) []
            `shouldBe` Left "--koios-url needs a nonempty value"
    it "repeats no address given where a runner's network magic goes" $
        runnerSettings
            [ "--koios-url"
            , "http://host"
            , "--network-magic"
            , "http://user:secret@host"
            , "--signing-key"
            , "payment.skey"
            ]
            []
            `shouldBe` Left "network magic is not a number: http://host"
    it "repeats a word that is no address as it is" $
        forM_ ["inspect", "--network-magic", "a.json", "https", "httpd=1"] $ \word ->
            shownWord word `shouldBe` word
    it
        "does not repeat a word that reads as an address and cannot be read"
        $ forM_
            [ "htp://user:secret@host"
            , "user:secret@host"
            , "https:/host.invalid?token=secret"
            , "HTTP:host?token=secret"
            , "inspect=https:/host.invalid?token=secret"
            ]
        $ \word ->
            shownWord word `shouldBe` "(an address, not shown)"

{- | An address with each secret part present or absent: its secrets, the
text as given, and the text to show.
-}
genAddress :: Gen ([String], String, String)
genAddress = do
    scheme <- elements ["http", "https", "HTTPS"]
    host <- elements ["koios.example", "127.0.0.1:9", "[::1]:8080"]
    path <- elements ["", "/", "/api/v1", "/api/v1/"]
    user <- elements [Nothing, Just "USERMARK"]
    password <- elements [Nothing, Just "PASSMARK"]
    query <- elements [Nothing, Just "TOKENMARK"]
    fragment <- elements [Nothing, Just "FRAGMARK"]
    let userinfo = case (user, password) of
            (Nothing, Nothing) -> ""
            _ ->
                fromMaybe "" user <> maybe "" (':' :) password <> "@"
        given =
            scheme
                <> "://"
                <> userinfo
                <> host
                <> path
                <> maybe "" ("?token=" <>) query
                <> maybe "" ('#' :) fragment
    pure
        ( catMaybes [user, password, query, fragment]
        , given
        , scheme <> "://" <> host <> path
        )
