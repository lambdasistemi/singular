# Plan: the ledger provider over haskell-lockness

Issue: https://github.com/lambdasistemi/singular/issues/880

## Inputs

- haskell-lockness at e53b1be890f8d980b26065ea82b6a697a9ee9dc5, already pinned in `offchain/cabal.project` for the
  wallet library. One build carries one haskell-lockness; this change adds no second pin.
- The model position is below the Lean model: the change replaces the transport under the reads Singular already makes.
  The replayed registry state, the transactions built and the submission outcomes are the observable effects that must
  not move.

## Strategy

The adapter is a new package outside Singular's core, `offchain/lockness-ledger-provider`, bound for haskell-lockness.
It turns a haskell-lockness `Provider` and `Submitter` into Singular's `LedgerProvider`. The core keeps its interface
and gains no backend.

The asset history read of a session is replaced by a walk capability: the session answers the state token's path from
its live output back to a checkpoint or the mint, each transaction with the outputs its inputs and reference inputs
name. The registry replay, the staged-transaction view and the evidence and trace wrappers consume it.

Every construction site that builds Singular's Koios provider builds the adapter over haskell-lockness's Koios provider
and submitter instead. The development network keeps reading through its Koios facade; any endpoint or field the
haskell-lockness Koios provider asks for and the facade does not answer is added to the facade.

## Live boundaries

- Koios on preprod, read only, for the replay comparison: no key, no signing, no submission.
- The development network's Koios facade, for every devnet journey.
- The haskell-lockness submitter, through the facade, for the registry write and the wallet submission.

## Slices, in order

1. **adapter-package**: the adapter package with its recorded-exchange tests: reads at the tip and at a point, the
   expired-view mapping, the refusal mapping, submission, and the walk capability with checkpoint and no-intersection
   cases. Additive: nothing uses it yet, everything builds.
2. **cutover**: the session's history read becomes the walk capability; replay, the staged view, the wrappers, the
   test stubs and every construction site move to the adapter; the facade answers what the adapter asks; Singular's
   Koios client package, its submission client and its probe are deleted with every reference. One bisect-safe commit
   series that builds and passes at each commit.
3. **evidence-and-docs**: the read-only live preprod replay comparison recorded under this folder, the documentation
   of the provider updated, and the pull request body listing every changed export.

## Risks

- The facade may lack an endpoint the haskell-lockness Koios provider calls; it is extended in slice 2, never worked
  around in Singular's reads.
- A read haskell-lockness does not serve is reported as a question with evidence; it is not rebuilt in Singular.
- Test suites that drive recorded Koios answers move to recorded answers served to the haskell-lockness Koios provider,
  or to a recorded `Provider` value; the recorded data is kept, not re-invented.
