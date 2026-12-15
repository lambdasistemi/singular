# Functions model

Only changed signatures. Names are indicative; the commit owner fixes them.

- `singularWalletMount :: WalletMount`
- the root parser gains `wallet :: WalletCommand -> Command` built from
  `walletParser singularWalletMount`, run by `runWallet singularWalletMount`
  with `walletChainBackend`.
- registry commands obtain `network` and provider through `walletNetwork` /
  `withWalletSettings` (or the library's provider settings) of the same mount.
- registry write hooks: `signer` and `submitter` arguments supplied from the
  wallet library's signer and `submitBundle`.
