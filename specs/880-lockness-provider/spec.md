# Singular reads and submits through the haskell-lockness provider interface

Issue: https://github.com/lambdasistemi/singular/issues/880

This page is for the reviewers of the pull request and for the maintainers of the programs that import Singular's
ledger provider.

## Story

As an operator of a Singular registry, I run `singular` against preprod or a development network. Today Singular
reads the chain through its own Koios client and submits through its own Koios submission client, while the wallet
library beside it already reads and submits through haskell-lockness. After this change every read and every
submission of Singular goes through the haskell-lockness provider and submitter, built from the Koios settings at
construction and nowhere else. The registry state I read is the same as before: replaying the preprod registry gives
the same state, and every devnet journey, including a registry write and a `singular wallet` send, sign and submit,
passes unchanged.

As the maintainer of a program that imports Singular's ledger provider, I find the same `LedgerProvider` surface,
with every export that changed listed in the pull request, so that I can move to the new release in one step.

```mermaid
flowchart LR
    S[Koios settings] -->|construction only| K[haskell-lockness Koios provider and submitter]
    K --> A[adapter: LedgerProvider over the lockness interface]
    A -->|sessions, reads, inclusion| C[singular commands and library]
    A -->|walk of the state token| R[registry replay]
    A -->|signed transaction| U[haskell-lockness submitter]
    W[singular wallet] -->|already| K
```

## Requirements

- **one-read-interface**: every chain read Singular makes outside tests goes through the adapter over a haskell-lockness
  `Provider`; no module outside the adapter and its construction site names a Koios endpoint, a Koios transport or a
  Koios answer type.
- **koios-only-at-construction**: the Koios URL and its settings reach haskell-lockness's `koiosProvider` and
  `koiosSubmitter` at the construction site and nowhere else.
- **tip-session**: a session acquired at the tip asks every read at the tip and keeps the point each answer states.
- **point-session**: a session acquired at a named point names that point in every request it makes.
- **expired-view**: a haskell-lockness refusal for a point no longer held becomes Singular's existing failure for an
  expired view: at acquisition the named-point refusal, inside a session the released-session read failure. It is never
  an empty answer and never a backend failure in words only.
- **refusals-keep-their-reason**: every other haskell-lockness refusal (wrong network, not covered, unavailable) becomes a
  named Singular failure that keeps the refusal's reason; none becomes an empty or false answer.
- **submission-through-lockness**: `submitTx` of the provider is haskell-lockness's `Submitter`: accepted becomes
  accepted with the same transaction id, the node's verdict becomes refused with the verdict's text, and anything else
  becomes uncertain. Singular's own Koios submission client is deleted.
- **replay-by-walk**: the registry replay obtains the state token's transactions by walking the token back with
  haskell-lockness's unique-token walk, from the live state output to the newest checkpoint the caller keeps or to the
  mint, never by reading an asset history.
- **replay-material-complete**: every output the replay resolves today (each spent output, each reference output and each
  created output of every transaction on the token's path) is resolved from the walk's transactions and the outputs
  their inputs name, byte for byte as the chain holds them; a transaction or output that cannot be resolved refuses the
  replay by name and never shortens it.
- **staged-view-kept**: the view that adds staged, not yet submitted transactions on top of the chain keeps its answers:
  a staged transaction that spends the token's output continues the walk's path.
- **same-preprod-state**: replaying the preprod registry named in `docs/preprod.json` through the adapter gives the same
  registry state as the replay at the pull request's base, by a read-only live comparison whose command and output are
  recorded.
- **devnet-journeys-pass**: the existing development-network journeys pass with the adapter, including a registry write
  submitted through haskell-lockness's submitter and `singular wallet` send, sign and submit.
- **recorded-exchanges**: recorded exchanges cover the expired-view mapping, a walk that stops at a checkpoint and a walk
  with no checkpoint on the path (no intersection).
- **replaced-code-deleted**: Singular's Koios client package, its submission client and the session binding the adapter
  makes unnecessary are deleted in the same pull request, with every build target, flake output, workflow step,
  allowlist entry and document that names them.
- **surface-kept-or-listed**: the `LedgerProvider` and `Session` exports that cardano-keri and the tipping board import
  stay, or every changed export is listed in the pull request body.

## Open decision

- **unseen-stake-address**: for a stake address Koios has no row for, Singular's client fails with a named
  registration failure and haskell-lockness answers not registered. No production command reads this answer today. The
  representation is asked of the maintainers before the adapter's script-registration read is accepted.

## Out of scope

- Releasing Singular and moving cardano-keri to the new provider: a later change after a release decision.
- A Koios workaround for a read haskell-lockness does not serve: a missing read is reported to haskell-lockness.
