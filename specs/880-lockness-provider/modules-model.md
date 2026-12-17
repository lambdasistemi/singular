# Modules model

Issue: https://github.com/lambdasistemi/singular/issues/880

Data in [data-model.md](data-model.md); signatures in [functions-model.md](functions-model.md).

## New

- **lockness-ledger-provider package** (`offchain/lockness-ledger-provider`): the adapter from a haskell-lockness
  `Provider` and `Submitter` to Singular's `LedgerProvider`. Depends on haskell-lockness's main library and on
  `singular-ledger-provider`; never on haskell-lockness's Koios library, so the adapter names no backend. Owns the
  mapping of points, answers, refusals and submission results, and the walk capability built on
  `Lockness.Seam.UniqueToken`.
- **lockness Koios construction** (one module, in the package that builds providers for the commands today): builds the
  haskell-lockness Koios provider and submitter from Singular's provider settings and hands them to the adapter. The
  only module that names `Lockness.Koios`.

## Changed

- **Singular.Registry.LedgerProvider**: the session's asset history read is replaced by the walk capability. The other
  capabilities, their types and the `LedgerProvider` record keep their shape.
- **Singular.Registry.TrieState.Lineage**: the public history of the state token is read through the walk capability.
- **Singular.Registry.ChainedView**, **SessionEvidence**, **ProviderTrace**: wrap the walk capability as they wrapped the
  history read.
- **construction sites** (the command session, the terminal runner, the devnet tool, the end-to-end fixture, the private
  facade's own clients if any): build through the lockness Koios construction.
- **private facade**: answers every Koios call the haskell-lockness Koios provider and submitter make on the development
  network.
- **node confinement check**: scanned roots and allowlist follow the deleted package and the new adapter.

## Deleted

- **koios-ledger-provider package**: client, HTTP layer, history, recorder, recorded runtime, provider, state, wire,
  evidence, its probe executable, its test-support library and its tests. Recorded answers still needed by surviving
  tests move with those tests.
- **Singular's Koios submission client** (`LibrarySubmit` and whatever only it uses).

## Dependency direction

```mermaid
flowchart TD
    core[singular-ledger-provider: interface] --> lib[registry library and commands]
    lockness[haskell-lockness seam] --> adapter[lockness-ledger-provider]
    core --> adapter
    adapter --> build[lockness Koios construction]
    locknessKoios[haskell-lockness Koios] --> build
    build --> cli[command and devnet entry points]
```
