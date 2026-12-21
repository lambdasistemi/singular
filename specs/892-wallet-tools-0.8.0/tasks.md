# Tasks

Issue: https://github.com/lambdasistemi/singular/issues/892

## wallet-tools-0.8.0

- [x] pin-move: both cabal projects pin cardano-wallet-tools v0.10.0 and cardano-ledger-rdf v0.6.6.0 by tag commit and hash; builds repaired
- [x] producers-fill: every bundle Singular builds is version 2 with complete and exact producers; unreachable producer refused by name
- [x] offline-bundle-check: hosted check runs the pinned `cwt bundle check --rules` offline on a Singular bundle, with the producers-stripped control
- [x] wallet-tree-equal: wallet help equality and wallet page checks green against v0.10.0
- [x] docs-wallet-version: pages naming the wallet release name v0.10.0
