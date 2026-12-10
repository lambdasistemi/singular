# Plan — issue 851

Class: changes behaviour (a new provider read). One OWNER slice: commit owner Claude Sonnet 5.5, persistent auditor
Codex gpt-6.2-sol (operator, 2026-12-09, via the M1 desk).

## Strategy

- Add one operation to the `Session` record of `Singular.Registry.LedgerProvider` (modules-model, data-model,
  functions-model). The record change is a shared interface also extended by issues 852 and 853; its shape is sent to
  the desk before code (runtime handoff `interface-proposal.md`).
- Koios provider: answer from the batch endpoints the client already has; same exact-output and conflict checks as
  the exact read.
- Chained view: the same staged overlay rule `chainedAnswer` applies to `AtTxIn`, per reference.
- Wrappers (read tracing, session evidence) and every test session: carry the read.
- Tests: the requirements of spec.md bound to the existing hosted suites (cage-tests for provider and chained view
  specs; contract-tests where the shipping raw-session contract runs on every adapter; open-datum-tests for its
  fixtures).

## Live boundaries

No live chain write. The Koios provider is exercised against the existing fake Koios server and recorded fixtures only.

## Slice

1. `referenced-outputs` — interface, Koios, chained view, wrappers, stubs and tests, one bisect-safe commit series.
