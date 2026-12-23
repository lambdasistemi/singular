{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.RedirectSpec
Description : A redirect from the chain service is never followed
License     : Apache-2.0

The chain service is given a token from a file. A service that answers with a
redirect names a second place; nothing goes there, neither the token nor, for
a submission, the transaction, and a redirected submission is not known: it is
never reported accepted or refused. The control is a client that follows
redirects, against the same services: it does deliver the token to the second
place, so these rows can see what they say is absent.
-}
module Singular.Registry.RedirectSpec (spec) where

import Cardano.Crypto.DSIGN
    ( Ed25519DSIGN
    , SignKeyDSIGN
    , genKeyDSIGN
    )
import Cardano.Crypto.Seed (mkSeedFromBytes)
import Cardano.Ledger.Api.Tx (mkBasicTx)
import Cardano.Ledger.Api.Tx.Body (mkBasicTxBody)
import Cardano.Ledger.Binary (serialize')
import Cardano.Ledger.Conway (ConwayEra)
import Cardano.Ledger.Core (eraProtVerHigh)
import Control.Monad (forM_)
import Data.ByteString (ByteString)
import Data.ByteString qualified as BS
import Data.Either (fromRight)
import Data.Maybe (fromJust)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Encoding qualified as TE
import Network.HTTP.Client
    ( Request (..)
    , RequestBody (RequestBodyBS)
    , defaultManagerSettings
    , httpLbs
    , newManager
    , parseRequest
    )
import Singular.Registry.LedgerProvider
    ( Acquisition (..)
    , LedgerProvider (..)
    , Network (..)
    , Session (..)
    , SubmitResult (..)
    )
import Singular.Registry.LocknessKoios (withLocknessKoios)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Singular.Registry.Signing
    ( SignedTx
    , signTxWithKey
    , signedTx
    )
import Singular.Testing.FakeService
    ( Seen (..)
    , respond
    , withFakeService
    )
import System.FilePath ((</>))
import System.IO.Temp (withSystemTempDirectory)
import Test.Hspec

spec :: Spec
spec = describe "a redirect from the chain service" $
    forM_ [301, 302, 303, 307, 308] $ \status ->
        describe ("answered " <> show status) $
            forM_ places $ \place ->
                describe ("to " <> placeName place) $ do
                    it "leaves a submission not known, and sends it once" $
                        redirected status place $ \run -> do
                            result <- submitThrough run
                            result `shouldSatisfy` notKnown
                            expectOneRequest run "/submittx"
                    it "fails a read, and asks once" $
                        redirected status place $ \run -> do
                            readThrough run `shouldReturn` False
                            expectOneRequest run "/tip"
                    it
                        "control: a client that follows it delivers the token \
                        \to the second place"
                        $ redirected status place
                        $ \run -> do
                            followingSubmit run
                            arrived <- namedPlace run
                            map bearer arrived
                                `shouldBe` [Just ("Bearer " <> dummyToken)]

-- ---------------------------------------------------------
-- The two services
-- ---------------------------------------------------------

data Place = OwnPath | OtherPort | OtherHostName

places :: [Place]
places = [OwnPath, OtherPort, OtherHostName]

placeName :: Place -> String
placeName = \case
    OwnPath -> "another path of the service"
    OtherPort -> "another port"
    OtherHostName -> "another host name"

-- | A token nothing real reads.
dummyToken :: Text
dummyToken = "not-a-real-token-4f1c"

data Run = Run
    { runSettings :: ProviderSettings
    , runBase :: Text
    , firstRequests :: IO [Seen]
    , namedPlace :: IO [Seen]
    {- ^ what arrived at the place the redirect names: the path of the first
    service, or the second service
    -}
    }

{- | Run against a service that answers every request with this status,
naming the given place, and a second service that records what reaches it.
-}
redirected :: Int -> Place -> (Run -> IO a) -> IO a
redirected status place use =
    withFakeService (\_ _ -> respond 200 [] "{}") $ \elsewhere seenThere ->
        withFakeService (redirecting elsewhere) $ \base seenFirst ->
            withSystemTempDirectory "redirect" $ \dir -> do
                let tokenFile = dir </> "token"
                writeFile tokenFile (T.unpack dummyToken)
                use
                    Run
                        { runSettings =
                            ProviderSettings
                                (fromJust (providerAddress (T.unpack base)))
                                42
                                (Just tokenFile)
                                Nothing
                        , runBase = base
                        , firstRequests = seenFirst
                        , namedPlace = case place of
                            OwnPath ->
                                filter ((== "/elsewhere") . seenPath)
                                    <$> seenFirst
                            _ -> seenThere
                        }
  where
    redirecting elsewhere seen _
        | seenPath seen == "/elsewhere" = respond 200 [] "{}"
        | otherwise =
            respond status [("location", location elsewhere seen)] ""
    location elsewhere seen = case place of
        OwnPath ->
            "http://"
                <> fromJust (lookup "host" (seenHeaders seen))
                <> "/api/v1/elsewhere"
        OtherPort -> elsewhere <> "/elsewhere"
        OtherHostName ->
            T.replace "127.0.0.1" "localhost" elsewhere <> "/elsewhere"

-- ---------------------------------------------------------
-- What is asked of them
-- ---------------------------------------------------------

{- | The first service received exactly one request, with the token, and the
place it named received none.
-}
expectOneRequest :: Run -> Text -> Expectation
expectOneRequest run path = do
    first <- filter ((/= "/elsewhere") . seenPath) <$> firstRequests run
    map (\s -> (seenPath s, bearer s)) first
        `shouldBe` [(path, Just ("Bearer " <> dummyToken))]
    there <- namedPlace run
    map seenPath there `shouldBe` []

bearer :: Seen -> Maybe Text
bearer = lookup "authorization" . seenHeaders

notKnown :: SubmitResult -> Bool
notKnown = \case
    SubmitUncertain _ -> True
    _ -> False

submitThrough :: Run -> IO SubmitResult
submitThrough run =
    withLocknessKoios
        (runSettings run)
        (\ledger -> submitTx ledger (Network 42) transaction)
        >>= either (fail . T.unpack) pure

-- | Whether the tip was read.
readThrough :: Run -> IO Bool
readThrough run =
    withLocknessKoios
        (runSettings run)
        ( \ledger ->
            acquire
                ledger
                (Latest (Network 42))
                (fmap (either (const False) (const True)) . tipObservation)
        )
        >>= either (fail . T.unpack) (pure . fromRight False)

-- | The same submission by a client that follows redirects.
followingSubmit :: Run -> IO ()
followingSubmit run = do
    manager <- newManager defaultManagerSettings
    request <- parseRequest (T.unpack (runBase run) <> "/submittx")
    _ <-
        httpLbs
            request
                { method = "POST"
                , requestHeaders =
                    [("authorization", "Bearer " <> TE.encodeUtf8 dummyToken)]
                , requestBody = RequestBodyBS bytes
                }
            manager
    pure ()
  where
    bytes :: ByteString
    bytes = serialize' (eraProtVerHigh @ConwayEra) (signedTx transaction)

transaction :: SignedTx
transaction = signTxWithKey key (mkBasicTx mkBasicTxBody)

key :: SignKeyDSIGN Ed25519DSIGN
key = genKeyDSIGN (mkSeedFromBytes (BS.replicate 32 3))
