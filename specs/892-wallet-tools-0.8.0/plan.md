# Plan

Issue: https://github.com/lambdasistemi/singular/issues/892

## Strategy

1. Move both pins (cardano-wallet-tools v0.10.0; add cardano-ledger-rdf v0.6.6.0 `tx-rdf-core tx-rdf-rules`), with
   whatever index-state or constraint the solver needs, and repair every compile break the new release causes.
2. Fill `bundleProducers` where Singular builds a bundle: at the end of a staged run, read the producing
   transactions through the session's `transactions` read (added by #852) and build each producer from the
   archived transaction bytes. Outputs produced inside the bundle are not producers.
3. Add one hosted check that runs the pinned `cwt bundle check --rules` with no network on a bundle written by
   Singular's staged-run code, plus its negative control (producers stripped).
4. Keep the wallet help equality and wallet page checks green; regenerate the wallet page if the mounted tree's help
   changed.
5. Update the pages that name the wallet release.

## Constraints

- No other behaviour change; Lean is untouched (the bundle format is a wallet-library boundary, not registry law).
- Live boundary: the transaction read of the Koios provider and of the development network's facade; devnet journeys
  that end with a bundle or sign from the vault exercise it.
- One heavy build at a time on the shared host.

## Slices

One slice, bisect-safe commits chosen by the commit owner: the pin move and compile repair must land together with
the producers fill, because v0.8.0 and later do not compile without the new field.
