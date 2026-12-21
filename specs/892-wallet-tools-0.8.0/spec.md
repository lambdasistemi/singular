# Singular on cardano-wallet-tools v0.10.0, with version 2 bundles

Issue: https://github.com/lambdasistemi/singular/issues/892

This page is for the reviewers of the pull request and for the maintainers of programs that build on Singular.

## Story

As a signer who receives a bundle written by `singular` (a staged registry command ended with a bundle file), I
check it with `cwt bundle check --rules <package>` on a machine with no network, exactly as I check a bundle written
by `cwt send`. Today Singular writes version 1 bundles: they carry no producing transactions, so the rule checker
cannot see the outputs the transactions spend or reference, and a rule set refuses them. After this change every
bundle Singular writes is a version 2 bundle carrying the transactions that produced every output its transactions
spend, put up as collateral or read as reference inputs, other than outputs produced inside the same bundle.

As the maintainer of a program that builds on Singular (cardano-keri), I move to cardano-wallet-tools v0.10.0 and
cardano-ledger-rdf v0.6.6.0 and still build Singular, because Singular pins the same releases.

As an operator, `singular wallet` gives me the commands and help of `cwt` v0.10.0, unchanged, including the signer
view and the signer's own rule overlay.

```mermaid
flowchart LR
    R[staged registry run] -->|transactions in build order| B[bundle]
    S[session read: transactions by id] -->|producing transactions| B
    B -->|version 2 file| C[cwt bundle check --rules, offline]
    B -->|vault signer| V[sign and submit]
```

## Requirements

- **pinned-releases**: both cabal projects (`offchain/cabal.project`, `applications/open-datum/offchain/cabal.project`)
  pin cardano-wallet-tools at the commit of tag v0.10.0 (c33a70051c9026e4edb9b27916bacdbe944c0c3a) and
  cardano-ledger-rdf (subdirectories `tx-rdf-core` and `tx-rdf-rules`) at the commit of tag v0.6.6.0
  (85015fccf0ebd20bbc3c9a528dd904a874ebb79f), each with its nix32 hash, and the comment names the release. The
  issue asked for v0.8.0; v0.9.0, v0.9.1 and v0.10.0 were released during the work (the signer view, help of every
  command on one screen, `bundle check --local-overlay`), so the pull request targets v0.10.0; the mounted wallet
  tree renders its help through the wallet library's own renderer, as `cwt` does.
- **version-2-bundles**: every bundle Singular builds, written to a file or signed from the vault, records version 2
  and carries producers.
- **producers-complete-and-exact**: the producers are exactly the distinct transactions, other than the bundle's own,
  whose outputs the bundle's transactions spend, put up as collateral or read as reference inputs; each is read by its
  id through the session's existing transaction read, and its recorded identity is its body hash. cwt's resolution of
  the written bundle refuses nothing: no unresolved reference, no unused, repeated or mis-identified producer.
- **unreachable-producer-refused**: when the session cannot supply a producing transaction (not held by the provider's
  archive, or the read fails), the staged run ends with a named failure naming the transaction id; no bundle file is
  written and no partial version 1 bundle is produced.
- **offline-check-passes**: a bundle written by Singular's own staged-run code passes the pinned `cwt bundle check`,
  with a rule set package, with no network; the same bundle with its producers removed is refused by the same command.
- **wallet-tree-equal**: `singular wallet` commands and help equal those of the pinned `cwt` (the existing
  wallet help equality and wallet page checks keep passing against v0.10.0).
- **no-other-change**: no other behaviour changes; devnet journeys that sign through bundles pass.
- **docs-name-the-version**: every page that names the wallet release names v0.10.0.

## Rejection behaviour

| situation | outcome |
|---|---|
| a producing transaction the provider does not hold | named failure with the transaction id; no bundle written |
| the transaction read fails | the read failure, named; no bundle written |

## Success

`cwt bundle check --rules` run offline on a Singular bundle exits 0; hosted CI is green on the pull request head.
