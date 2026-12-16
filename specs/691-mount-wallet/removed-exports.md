# Removed exports a downstream program imports (issue 691)

Searched: `git -C /code/cardano-keri` at origin/main f98ba515 (fetched), and the open-datum application of this repository. Names a downstream imports are listed with their replacement.

## Removed in the mount slice (Singular.CLI.Command, Singular.CLI)
| export | downstream import found |
|---|---|
| WalletArgs(..), SignArgs(..), SubmitArgs(..) | none in cardano-keri; open-datum: none after its tests were updated |
| walletCreateCommand(For), walletAddressCommand(For), walletSignCommand(For) | none |
| Command constructors WalletCreate, WalletAddress, WalletSign, SubmitBundle | none |
| the --witnesses and --out flags of the program's reader | none |

## Removed in the vault slice (checkpoint vault-settings)
| export | downstream import found |
|---|---|
| Singular.CLI.Vault (all: VaultRefusal, renderVaultRefusal, vaultWorkFactor, signKeyEnvelope, sealVault, openVault, freshSignKey, createVaultFile, withVaultFile, vaultPathTaken, readVaultFile); ioReason moved to Singular.CLI.Failure | cardano-keri: RegistryVaultSpec.hs, InstalledBookFold.hs, KeySource.hs (they follow the wallet library: Cardano.Wallet.Tools.Vault.File / Scrypt / Payload) |
| Singular.CLI.Passphrase (all: passphraseVariable = SINGULAR_PASSPHRASE, mkPassphrase, readPassphrase, sourceFor, publicNetworks ...) | cardano-keri: RegistrySingularSignerSpec.hs, RegistryVaultSpec.hs, InstalledBookFold.hs, KeySource.hs (library: Cardano.Wallet.Tools.Vault.Passphrase and Cardano.Wallet.Tools.Wallet.Passphrase; the variable is CWT_PASSPHRASE) |
| Singular.CLI.Declared.vault (flag --vault, SINGULAR_VAULT, key vault) | replaced by signingKeyVault (--signing-key-vault, CWT_SIGNING_KEY_VAULT) and vaultIdentity |
| Singular.CLI.FlagGroup.Signer: SignerVault gained a third field, the identity, and a fourth, the development passphrase the shared settings resolved (`Maybe DevelopmentPassphrase`, shown as a placeholder); `parseFlagGroup` takes the settings' environment before the flags | open-datum application and tests updated |
| Singular.Registry.Wallet.Wallet field walletSignKey | replaced by walletSignBody (the wallet signs body bytes; the key stays inside); callers use signTx wallet; harnesses with a bare key use signTxWithKey (Singular.Registry.Signing) |
| Singular.Registry.Signing.signTx takes a Wallet (was a bare key) | all call sites in this repository updated |
| Singular.CLI.Sign: signBundle, signBundleFor (the retired wallet sign command) | none |

## Replacements for what cardano-keri uses (repair of vault-settings, commit-owner-3)
Hook for a program that carries a registry write's reads and submission itself (cardano-keri RegistryRuntime partSign):
`signTx :: Wallet -> ConwayTx -> SignedTx` (Singular.Registry.Signing, documented there); the signed `ConwayTx` a hook such as `partSign :: ConwayTx -> IO (Either e ConwayTx)` returns is `signedTx (signTx wallet tx)` (`signedTx :: SignedTx -> ConwayTx`, same module). Wallet from a key file: `loadWallet magic path`; from an opened vault: `SignerVaultOpened (OpenedVault wallet)` or, from a library key, `walletOfOpenedKey magic openedKey` (Singular.CLI.Session). The wallet signs body bytes inside itself.
| removed or changed | replacement |
|---|---|
| walletSignKey (field of Wallet) | none exposed on purpose: `signTx wallet tx`; a bare-key harness uses `signTxWithKey key tx` |
| `signWithSignKey key tx` (cardano-keri's own function over a bare key) and `signTx` on a bare key | `signedTx (signTx wallet tx)` with a `Wallet`, or `signedTx (signTxWithKey key tx)` for a harness key; both give a `ConwayTx` |
| `SignerVault path fd` (two fields) | `SignerVault path fd identity` (third field: Maybe Text identity); cardano-keri's key-source passes Nothing. Then a fourth: `SignerVault path fd identity development`, where `development` is `Maybe DevelopmentPassphrase` (Singular.CLI.FlagGroup), the UTF-8 bytes of the resolved `CWT_PASSPHRASE`; `openSigner` reads no environment, and a program that embeds Singular passes the value it resolved (`developmentPassphraseIn environment` gives it from a settings environment). `parseFlagGroup` gains an environment argument, `[(String, String)]`, before the flags |
| Singular.CLI.Passphrase | the library's Cardano.Wallet.Tools.Wallet.Passphrase (CWT_PASSPHRASE) |
| Singular.CLI.Vault (sealVault, openVault, createVaultFile, ...) | the library's Cardano.Wallet.Tools.Vault.* (cardano-wallet-tools lib) |
| `sourceFor magic descriptor` (Singular.CLI.Passphrase) | `passphraseSourceFor magic (PassphraseChoice descriptor variable)` (Cardano.Wallet.Tools.Wallet.Passphrase); it also takes the variable's value, which the caller reads from `passphraseVariable` (CWT_PASSPHRASE), and reads nothing itself |
| `readVaultFile` (Singular.CLI.Vault) | no replacement, on purpose: the library opens a vault by path in `Cardano.Wallet.Tools.Wallet.Signer.openSigner` (after `resolveSigner`), and `openVault` / `openVaultIdentity` (Cardano.Wallet.Tools.Vault.Scrypt) take the vault's bytes, which a caller reads with `Data.ByteString.readFile` |
| `vaultWorkFactor` (Singular.CLI.Vault, scrypt work factor 18) | `vaultWorkFactorCap` (Cardano.Wallet.Tools.Vault.Scrypt, the same 18) |

## Removed with the bundle, submit and sign code (checkpoint green-submit)
Singular.Registry.Bundle, Singular.Registry.Submit, Singular.CLI.Submit and Singular.CLI.Sign are deleted; `detachedWitness`, `assembleSigned` and the export of `walletWitness` leave Singular.Registry.Signing.
| cardano-keri importer (origin/main f98ba515) | removed import | replacement |
|---|---|---|
| offchain/bundle-staging/Cardano/KERI/Deployment/BundleControl.hs:54 | Singular.Registry.Bundle (Bundle (..), BundleTransaction (..), decodeTransactionEnvelope, transactionEnvelope) | Cardano.Wallet.Tools.Ledger.Bundle (Bundle (..), BundleTransaction (..)) and Cardano.Wallet.Tools.Ledger.Envelope (decodeTransactionEnvelope, transactionEnvelope), package `cardano-wallet-tools:ledger` |
| offchain/bundle-staging/bundle-control/Main.hs:21 | Singular.Registry.Bundle (decodeBundle, encodeBundle, renderBundleRefusal) | Cardano.Wallet.Tools.Ledger.Bundle (decodeBundle, encodeBundle, renderBundleRefusal) |
| offchain/bundle-staging-test/Cardano/KERI/Deployment/StagingWindowSpec.hs:73 | Singular.Registry.Bundle (Bundle (..), BundleTransaction (..), bodyDeadline, bodyIdentity, decodeBundle, ...) | Cardano.Wallet.Tools.Ledger.Bundle (same names; the transaction envelope functions are in Cardano.Wallet.Tools.Ledger.Envelope) |
| offchain/bundle-staging-test/.../StagingWindowSpec.hs:74 | Singular.Registry.BundleInspection | same module name; it now belongs to the `registry-cli` library (`singular-registry:registry-cli`) instead of the main `singular-registry` library, and reads the library's Bundle types |
| offchain/e2e/E2E/Registry/InstalledBookFold.hs:135 | Singular.Registry.Bundle (Bundle (..), BundleTransaction (..), checkBundle, decodeBundle, decodeTransactionEnvelope) | Cardano.Wallet.Tools.Ledger.Bundle (Bundle (..), BundleTransaction (..), checkBundle, decodeBundle) and Cardano.Wallet.Tools.Ledger.Envelope (decodeTransactionEnvelope) |
| offchain/deployment-test/.../KoiosRegistryRuntimeSpec.hs:66 | Singular.Registry.Signing (signTx) on a bare key | `signTxWithKey key tx` for a harness key, or `signTx wallet tx` with a `Wallet` (see the signing hook above) |
The library's bundle types have the same fields as Singular's had (command, network magic, state token, signers, transactions with identity, envelope, deadline, effects); `checkBundle :: Bundle -> Either BundleRefusal ()` refuses with the library's `BundleRefusal`.
Not replaced, on purpose: `Singular.Registry.Submit` (the planner and `submitInMemory`) and `Singular.CLI.Sign`: the library's `Cardano.Wallet.Tools.Wallet.Command.Submit.submitBundle` and `Cardano.Wallet.Tools.Ledger.SignBundle.bundleWitnesses` do those jobs; no cardano-keri code imports them.

## The vault-opening flow of cardano-keri's key source (KeySource.hs:102-122 at f98ba515)
It is `sourceFor magic descriptor` (choose where the passphrase comes from), `readVaultFile vault`, `readPassphrase AskOnce source`, `openVault passphrase bytes`, then `walletFromSignKey magic key`. The library does the four steps in one call, and the replacement is that call:
1. `Cardano.Wallet.Tools.Wallet.Signer.resolveSigner magic (SignerVault vault (PassphraseChoice descriptor variable) identity)` (`PassphraseChoice` from Cardano.Wallet.Tools.Wallet.Passphrase; `variable` is the value of `CWT_PASSPHRASE` or nothing);
2. `Cardano.Wallet.Tools.Wallet.Signer.openSigner resolved`, giving the library's `OpenedKey` or a refusal sentence;
3. `Singular.CLI.Session.walletOfOpenedKey magic openedKey`, giving the `Wallet` that `signTx` takes.
Steps that were separate and are separate still, where a caller needs them alone: `passphraseSourceFor magic choice` gives a `ReadFrom`; `readPassphrase AskOnce source` becomes `readPassphraseFrom AskOnce readFrom` (Cardano.Wallet.Tools.Wallet.Passphrase; `Confirmation (AskOnce)` and `PassphraseRefusal` are in Cardano.Wallet.Tools.Vault.Passphrase); `openVault passphrase bytes` is `openVault` of Cardano.Wallet.Tools.Vault.Scrypt.

## The payment key flag (breaking change for downstream programs; cardano-keri#740 follows)
`--wallet-skey` is refused by name, in the command line and as the key `wallet-skey` of singular.json; the key file is the wallet library's shared setting `--signing-key FILE` (`CWT_SIGNING_KEY`, or the key `signing-key` of the wallet configuration file). Every registry transaction is signed with the library's signer from that key and sent, one at a time, with the library's submitter (haskell-lockness); the per-step receipt still says `case: included` only for a transaction on the chain.
| removed or changed | replacement |
|---|---|
| `Singular.CLI.Declared.walletSkey` (flag `--wallet-skey`) | `Singular.CLI.Declared.signingKey` (flag `--signing-key`, shared setting) |
| `loadWallet` on the key file of a write, in `Singular.CLI.Session` | `Singular.CLI.Session.openKeyFileWallet magic path` (`Either String Wallet`), `loadKeyFileWallet` (refusal as a client refusal); the three spellings of a key file are still read |
| `capSubmit` of `Singular.Registry.Terminal.newCapabilities` sending with Singular's Koios provider | the library's submitter, through `Singular.Registry.LibrarySubmit.librarySubmission`; `submitResultOf` maps its answers: a ledger verdict is `SubmitRefused`, an accepted transaction is `SubmitAccepted` only under its own identity, any other answer is `SubmitUncertain` |
