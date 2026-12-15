{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Main
Description : Prints the documentation page of the mounted wallet tree
License     : Apache-2.0

The wallet page of the documentation is the page cardano-wallet-tools renders
for its own tree, with the words @singular wallet@ for the invocation. This
program prints that page; the committed @docs/wallet.md@ must equal it.
-}
module Main (main) where

import Cardano.Wallet.Tools.Wallet.Docs (walletDocs)
import Data.Text.IO qualified as T

main :: IO ()
main = T.putStr (walletDocs "singular wallet")
