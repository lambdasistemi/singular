{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Singular.Registry.LocknessKoiosSpec
Description : A provider the settings cannot give is refused in words that can be written
License     : Apache-2.0
-}
module Singular.Registry.LocknessKoiosSpec (spec) where

import Control.Exception (evaluate)
import Control.Monad (forM_, unless)
import Data.Maybe (fromJust)
import Data.Text qualified as T
import Singular.Registry.LocknessKoios (locknessKoios)
import Singular.Registry.ProviderAddress (providerAddress)
import Singular.Registry.ProviderSettings (ProviderSettings (..))
import Test.Hspec

spec :: Spec
spec =
    describe "a token file that cannot be read"
        $ forM_
            [ ("named by an empty path", "")
            , ("that is not there", "/nonexistent/SYNTHETIC-TOKEN-4f1c/token")
            ]
        $ \(which, path) ->
            it ("refuses the provider without writing the path, " <> which) $
                locknessKoios (settings path) >>= \case
                    Right _ -> expectationFailure "the provider was built"
                    Left reason -> do
                        -- evaluated whole, as whoever writes it does
                        _ <- evaluate (T.length reason)
                        reason `shouldSatisfy` T.isInfixOf "the token file"
                        unless (null path) $
                            reason
                                `shouldNotSatisfy` T.isInfixOf (T.pack path)
  where
    settings path =
        ProviderSettings
            { providerUrl = fromJust (providerAddress "http://127.0.0.1:1/api/v1")
            , providerMagic = 42
            , providerTokenFile = Just path
            , providerTimeDirectory = Nothing
            }
