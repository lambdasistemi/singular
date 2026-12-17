# Replaying the preprod registry: base and candidate agree

Requirement: replaying the preprod registry named in `docs/preprod.json` through the adapter gives the same registry
state as the replay at the base. Read-only: public preprod service, no key, no signing, no submission.

## What is compared

The registry is the state token of the manifest: policy `depStatePolicy`
(`8ac9562f5fb6be9b9b913ae2ad2cc1d9e038f7f7039256f1ac9f7a62`), name `depCageToken`
(`bb41081f54d9c2cad883dbefe690affb0db49cff800e7574822fd1f57d76e778`). No shipped command reads it: `singular registry
inspect --state-token` refuses its policy as unknown to the release table (checked on the base binary, answer
`unknown-state-policy`), and the historical `deployment` program no longer exists. The comparison therefore calls the
library function that every replay starts from, `publicHistory` (the token's whole history, outputs resolved and transactions
oldest first, checked against what the provider claims). The replay of the registry state from those two values is code this
change does not touch: `git diff d38aca66e..HEAD` over `offchain/lib/Singular/State` and `offchain/lib/Singular/Registry/TrieState`
shows only `TrieState/Lineage.hs`, where `publicHistory` reads the path instead of the history stream.

Two small programs print the same summary, one linked against the base (`d38aca66e`, the Koios client) and one against the
candidate (`688e921c0`, the haskell-lockness adapter): `replay-compare-base.hs.txt` and `replay-compare-candidate.hs.txt` beside
this file (renamed so no formatter picks them up). Each builds its provider the way the shipped command does (the base's
`newCapabilities`, the candidate's `withLocknessKoios`), opens a session at the latest point on network 1 and prints the
number of resolved outputs, the transaction ids and a SHA-256 of the shown outputs and of the shown transactions.

## Commands and output

```
cd offchain && nix develop -c cabal exec -O0 -- ghc -O0 -XGHC2021 -XPackageImports -o compare-candidate CompareCandidate.hs
cd <base worktree>/offchain && nix develop -c cabal exec -O0 -- ghc -O0 -XGHC2021 -XPackageImports -o compare-base CompareBase.hs
POL=8ac9562f5fb6be9b9b913ae2ad2cc1d9e038f7f7039256f1ac9f7a62
NAME=bb41081f54d9c2cad883dbefe690affb0db49cff800e7574822fd1f57d76e778
./compare-base      https://preprod.koios.rest/api/v1 $POL $NAME    # 2026-12-17T23:16:15Z
./compare-candidate https://preprod.koios.rest/api/v1 $POL $NAME    # 2026-12-17T23:16:22Z
```

Output of the base:

```
resolved outputs: 32
transactions: 5
  transaction TxId {unTxId = SafeHash "6222eea4cbfc7b7a4882d13caba5d12a1963c32b08a2220b81526882ab1f1920"}
  transaction TxId {unTxId = SafeHash "03933597c0fd71f289af95320a0215e2594e12fc56223c1fde386749d39b8ecf"}
  transaction TxId {unTxId = SafeHash "c978a48652debfcf6de08739ba4beafae0bd979fa654d4f234e7cba3d67e459c"}
  transaction TxId {unTxId = SafeHash "33279a6d1268819b20991e251de2733c64db7aa9664ae38aea4ef9558a3400ad"}
  transaction TxId {unTxId = SafeHash "c8c5be03023b828cffd1dc623b345c3ef061f73b0d7ddb1b8b4d924d2a1c57a3"}
outputs digest (sha256 of the shown map): 090b05c95c818fd5a73de4f7ff99b62a99936d6f615522a47b2a51a92ee280b6
transactions digest (sha256 of the shown list): 131e4375608e27397a152898837f88362c8097340bad7364f3c719f4a45436c2
```

Output of the candidate:

```
resolved outputs: 32
transactions: 5
  transaction TxId {unTxId = SafeHash "6222eea4cbfc7b7a4882d13caba5d12a1963c32b08a2220b81526882ab1f1920"}
  transaction TxId {unTxId = SafeHash "03933597c0fd71f289af95320a0215e2594e12fc56223c1fde386749d39b8ecf"}
  transaction TxId {unTxId = SafeHash "c978a48652debfcf6de08739ba4beafae0bd979fa654d4f234e7cba3d67e459c"}
  transaction TxId {unTxId = SafeHash "33279a6d1268819b20991e251de2733c64db7aa9664ae38aea4ef9558a3400ad"}
  transaction TxId {unTxId = SafeHash "c8c5be03023b828cffd1dc623b345c3ef061f73b0d7ddb1b8b4d924d2a1c57a3"}
outputs digest (sha256 of the shown map): 090b05c95c818fd5a73de4f7ff99b62a99936d6f615522a47b2a51a92ee280b6
transactions digest (sha256 of the shown list): 131e4375608e27397a152898837f88362c8097340bad7364f3c719f4a45436c2
```

`cmp` of the two outputs: identical (32 resolved outputs, 5 transactions, the same ids and both digests equal).

## Control: the comparison can show a difference

The same two programs with the last digit of the token name changed (`...e779`), a token no output holds:

| | answer |
|---|---|
| base | `resolved outputs: 0`, `transactions: 0` (an empty history, with its own digest) |
| candidate | `replay refused: HistoryIncomplete ... (ProviderHistoryFailure (HistoryWalkRefused "no live output holds the token"))` |

So the two programs do differ where the two providers differ. The candidate refuses by name a token nothing holds; the base
answered an empty history, which the registry replay then refuses for its missing creation (`HistoryIncomplete ... MissingTransaction`).
Both end in a refusal; the reason differs.

## Not covered

- The registry state after the replay is not printed; it is the unchanged function of the values compared.
- The comparison reads one moment (seven seconds apart); the token's history is immutable, so a later fold would add a
  transaction to both.
- Reads other than the history (outputs, protocol parameters, tip) are covered by the adapter's recorded exchanges and the
  development-network journeys, not by this comparison.
