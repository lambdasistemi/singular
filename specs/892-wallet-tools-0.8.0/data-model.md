# Data model

- `Bundle.bundleProducers` (cardano-wallet-tools v0.10.0): always `Just producers` for a bundle Singular builds.
- Producer set invariant: the set of producer identities equals the set of transaction ids named by the spending,
  collateral and reference inputs of the bundle's transactions, minus the bundle's own transaction ids; no repeats;
  each producer's identity is the hash of its body.
- Producer order: deterministic (the same run yields the same bytes).
