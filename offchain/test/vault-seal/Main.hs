{-# LANGUAGE LambdaCase #-}
{-# LANGUAGE OverloadedStrings #-}

{- |
Module      : Main
Description : A test-harness tool: seal a devnet key file into a wallet vault
License     : Apache-2.0

A tool for the packaged controls, never evidence of anything: the
devnet funds key files, and a control that signs from a vault needs that
same key sealed. It reads a key file (the hex or text-envelope spelling
the signing commands read) and a passphrase from standard input, one line,
and creates the vault with the wallet library's own sealing, the same the
mounted @wallet seal@ command uses: the file created exclusively with mode
0600. It prints nothing on success; a refusal is one line on standard
error, naming no secret, and exit 1.

usage: vault-seal KEY_FILE VAULT_FILE < passphrase
-}
module Main (main) where

import Cardano.Crypto.DSIGN (rawSerialiseSignKeyDSIGN)
import Cardano.Wallet.Tools.Vault.File
    ( createVaultFile
    , renderVaultRefusal
    )
import Cardano.Wallet.Tools.Vault.Passphrase
    ( mkPassphrase
    , renderPassphraseRefusal
    )
import Cardano.Wallet.Tools.Vault.Payload (parseSigningKeyEnvelope)
import Cardano.Wallet.Tools.Vault.Scrypt
    ( sealVault
    , vaultWorkFactorCap
    )
import Data.ByteString qualified as BS
import Data.ByteString.Base16 qualified as B16
import Data.ByteString.Char8 qualified as BC
import Data.Text qualified as T
import System.Environment (getArgs)
import System.Exit (exitFailure)
import System.IO (hPutStrLn, stderr)

import Singular.Registry.Wallet (parseSignKey)

main :: IO ()
main =
    getArgs >>= \case
        [keyPath, vaultPath] -> do
            raw <- BS.readFile keyPath
            signKey <-
                either
                    (const (refuse ("the key file " <> keyPath <> " is not a signing key")))
                    pure
                    (parseSignKey raw)
            key <-
                either
                    (const (refuse ("the key file " <> keyPath <> " is not a signing key")))
                    pure
                    ( parseSigningKeyEnvelope
                        ( "{\"type\":\"PaymentSigningKeyShelley_ed25519\",\"description\":\"\",\"cborHex\":\"5820"
                            <> B16.encode (rawSerialiseSignKeyDSIGN signKey)
                            <> "\"}"
                        )
                    )
            line <- BC.takeWhile (/= '\n') <$> BS.getContents
            passphrase <-
                either
                    (refuse . T.unpack . renderPassphraseRefusal)
                    pure
                    (mkPassphrase line)
            sealed <-
                sealVault vaultWorkFactorCap passphrase key
                    >>= either (refuse . T.unpack . renderVaultRefusal) pure
            createVaultFile vaultPath sealed
                >>= either (refuse . T.unpack . renderVaultRefusal) pure
        _ -> refuse "usage: vault-seal KEY_FILE VAULT_FILE < passphrase"
  where
    refuse why = hPutStrLn stderr ("vault-seal: " <> why) >> exitFailure
