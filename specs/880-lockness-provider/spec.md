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
- **koios-mentions-listed**: after this change Koios appears in Singular only at provider construction (the settings and
  the call that builds haskell-lockness's Koios provider and submitter); every other remaining mention is listed in the
  pull request body with its reason. The development network's facade stays until haskell-lockness's development-network
  provider replaces it, and is listed as remaining.
- **tip-session**: a session acquired at the tip asks every read at the tip; an answer is accepted as stated.
- **point-session**: a session acquired at a named point names that point in every request it makes; every answer must
  state the named point, and an answer stated at another point is refused by name.
- **expired-view**: a haskell-lockness refusal for a point no longer held becomes Singular's existing failure for an
  expired view: at acquisition the named-point refusal, inside a session the released-session read failure. It is never
  an empty answer and never a backend failure in words only.
- **refusals-keep-their-reason**: every other haskell-lockness refusal (wrong network, not covered, unavailable) becomes a
  named Singular failure that keeps the refusal's reason for library callers; none becomes an empty or false answer.
  One exception keeps the reader able to name a wrong network: inside a session, the served-network read answers the
  network a wrong-network refusal names.
- **service-text-withheld**: what a command publishes (receipt, evidence facts, trace) names the refusal's kind and none
  of the text the service sent. The HTTP status code no longer appears in that public output.
- **measured-read-work**: the read work a command reports is one record per operation asked of the haskell-lockness
  provider (its name, a summary of the request, its outcome, the entries it answered and its duration). A token-path read
  makes several transaction requests, and the network-time read makes none. Bytes, attempts and raw answer bodies are
  not measured, because the provider interface does not expose them.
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
- **same-preprod-state**: replaying preprod registries through the adapter gives the same outcome as the replay at the
  pull request's base, by a read-only live comparison whose commands and outputs are recorded: the registry named in
  `docs/preprod.json` is refused identically on both sides (it belongs to the older contract line and the base refuses it
  too), and the two registries of the current contract (state policy `f2eda709…`, tokens `ebec1270…` and `fb8dd058…`)
  replay to identical state, read on the base, then the branch, then the base again.
- **devnet-journeys-pass**: the existing development-network journeys pass with the adapter, including a registry write
  submitted through haskell-lockness's submitter and `singular wallet` send, sign and submit.
- **recorded-exchanges**: recorded exchanges cover the expired-view mapping, a walk that stops at a checkpoint and a walk
  with no checkpoint on the path (no intersection).
- **replaced-code-deleted**: Singular's Koios client package, its submission client and the session binding the adapter
  makes unnecessary are deleted in the same pull request, with every build target, flake output, workflow step,
  allowlist entry and document that names them.
- **surface-kept-or-listed**: the `LedgerProvider` and `Session` exports that cardano-keri and the tipping board import
  stay, or every changed export is listed in the pull request body.

## Decided

- **unseen-stake-address**: for a stake address Koios has no row for, the adapter adopts haskell-lockness's answer, not
  registered. The script-registration read stays, documented as answering not registered for an address the service has
  never seen; the Koios client's own failure for that case goes with the deleted client package.

## Out of scope

- The Singular release that carries this change, and moving cardano-keri to the new provider: later changes.
- The stale `docs/preprod.json` manifest: https://github.com/lambdasistemi/singular/issues/886.
- A Koios workaround for a read haskell-lockness does not serve: a missing read is reported to haskell-lockness.
