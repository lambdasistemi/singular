# Plan: mount the shared wallet command tree

## Dependencies

- lambdasistemi/cardano-wallet-tools, sublibrary `wallet`, pinned at main
  e8320035144ce46394e04e6329d6306b2f4ff6cd until the v0.2.0 tag exists; the
  final head pins the tag commit (nix32 `--sha256` comment).
- lambdasistemi/haskell-lockness at e53b1be890f8d980b26065ea82b6a697a9ee9dc5,
  the `ChainBackend` the wallet tree uses.
- Both enter `offchain/cabal.project` and every flake/haskell.nix project that
  builds Singular's packages (open-datum included).

## Strategy

One pull request, slices committed in this order, each building:

1. dependency-pins: add the two source packages; nothing else changes.
2. wallet-mount: mount `walletParser` under `singular wallet` with Singular's
   `WalletMount`; `--version` uses the wallet version text; delete top-level
   `submit`.
3. registry-on-shared-settings: registry commands take network, provider and
   vault from the wallet library's settings; removed names refused by name;
   registry writes sign and submit through the wallet library.
4. delete-replaced-code: remove the modules the issue names and their help,
   declarations, tests and inventory rows; bundle reader on profile v1.
5. devnet-send-leg and docs: hosted devnet leg for `wallet send`; generated
   wallet page; runbooks and agent skill rewritten.

The commit owner may merge or reorder slices when a slice cannot build alone.

## Live boundaries

The development chain the repository's journeys use, served through Singular's
devnet facade (the same Koios-shaped surface `cwt`'s devnet acceptance reads).
Throwaway keys only; no preprod.

## Constraints

- No Koios calls outside provider construction.
- Every new obligation-shaped check is wired to a hosted job in the same diff.
- No force push. Signed commits. No attribution trailers.
