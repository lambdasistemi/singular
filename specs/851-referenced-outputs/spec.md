# Read several output references at once: the live ones, and the missing ones by name

Issue 851. This page is for authors of applications that read chain outputs through Singular's ledger provider, and for
the people who review the pull request.

## Story

As the author of an application built on Singular (cardano-keri first), I read a registry's deployment references
together: its configuration output and its reference scripts. I ask Singular's session once, with every reference. I
get back the outputs that are still unspent, each with its full ledger output, and the name of every reference that is
not, all in one answer. I report every missing reference at once instead of stopping at the first. The same read gives
the same kind of answer through the chained view, where an output spent by an earlier unsent transaction of my run is
missing, and an output such a transaction creates is live.

Today the only exact read, `outputs (AtTxIn r)` and its compositions, refuses the whole query with `MissingOutput` at
the first spent reference, so the caller learns one missing name per round trip.

```mermaid
flowchart LR
    A[Application] -->|several references| S[Session: referenced outputs]
    S --> K[Koios provider]
    S --> C[Chained view over staged transactions]
    K --> R[Live outputs + missing references]
    C --> R
```

## Model position

Below. The accepted Lean model (`lean/Singular`) states what is done with an unspent output once it is observed
(`Singular.Economics.Observation`); it does not model how a provider reads outputs, and this read changes no transition,
refusal, token or state effect. Uncovered read, declared before reliance: no Lean declaration states the meaning of
this read; its contract is the requirements below, bound to tests.

## Requirements

- **one answer for every asked reference**: every distinct asked reference appears exactly once, either among the live
  outputs or among the missing references, never both; no reference that was not asked appears; asking a reference
  twice answers it once.
- **agrees with the exact read**: in one session, a reference is live with output `o` exactly when the exact read
  `outputs (AtTxIn r)` answers `[(r, o)]`, and missing exactly when the exact read refuses with `MissingOutput r`.
- **a missing reference is not a failure**: a missing reference never refuses the read; any other refusal (released
  session, backend or transport failure, conflicting output) refuses the whole read with the same named failure the
  exact read gives, and is never reported as missing.
- **the chained view lays the staged transactions over the chain**: through the chained view, a reference spent by a
  staged transaction is missing, a reference created by a staged transaction (and not spent by a later one) is live
  with the staged output, and any other reference is answered as the chain answers it.
- **every session wrapper carries the read**: each wrapper that rewrites the exact read of a session (chained view,
  read tracing, session evidence, test stubs) rewrites this read consistently, so no wrapper serves the unwrapped
  answer.
- **Koios reads in batches**: the Koios provider never reads per asked reference. References produced by the same
  transactions share one transaction read, and references whose outputs sit at the same address share one address
  read, made exactly as the exact read makes it for that address. The number of requests grows at most with the number
  of distinct producing transactions and addresses, never with references that share them. Because each address read
  is the exact read's own request, a page limit refuses the batch only when it would refuse the exact read of one of
  the asked references (this keeps "agrees with the exact read").
- **released session refuses**: after its session is released, the read refuses with `ReleasedSession` whenever it
  reaches the provider, like every other read. Through the chained view, a reference settled by a staged transaction is
  answered as the chained view's exact read answers it, so the two reads keep agreeing; the chained view itself holds no
  release guard for locally settled answers today, for either read (a limit recorded with the pull request, not changed
  here).

## Non-goals

- Telling a spent reference from one the provider does not know, and naming the consuming transaction: issue 853.
- Moving Singular's own callers that read references one by one (bundle check, submit, session services) onto this
  read: separate work, behaviour unchanged here.
- The live Koios client of issue 389 beyond this read.
