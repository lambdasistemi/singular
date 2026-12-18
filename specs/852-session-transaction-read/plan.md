# Plan

Class: changes behaviour (a new read on the public session interface). Process:
commit owner plus persistent checkpoint auditor (operator roster in the lane
brief).

One slice, `session-transaction-read`.

Strategy:

- The adapter answers the read with haskell-lockness's reader transaction read
  (pinned e53b1be). That reader already refuses a wrong entry count and a body
  that is not the asked id's. The adapter decodes each held entry with the
  decoding the token-path walk already uses, and refuses undecodable bytes or a
  decoded id that differs from the asked id. Reuse that code; do not copy it.
- The not-held entry maps haskell-lockness's `TransactionNotFound`.
- Unit tests run in the adapter's suite over fake haskell-lockness providers:
  held, not held, several ids with order and a duplicate, each malformed answer,
  released session.
- The devnet journey adds the burned-token read to an existing end-to-end
  journey that mints and burns, in a hosted lane.

Source material: draft PR 859 (worktree /code/singular-issue-852) built a
single-id read on the removed Koios provider. Its spec and tests
(TransactionReadSpec.hs, the stub session changes) may be reused as material on
this branch. Nothing is merged or cherry-picked from that branch.

Consumers a session change breaks, census at intake (every construction of
`Session` and every place `session-sites.tsv` records):
the adapter (`Singular.Provider.Lockness`), `ChainedView`, `ProviderTrace`,
`SessionEvidence`, both `StubSession` copies, both `RawChainFixture` copies,
`SessionServicesSpec`, `ReferencedOutputsSpec`, `SessionSitesSpec`,
`ConfirmationProbe`, and the open-datum `RequestWorld`, `ClosedModeSpec`,
`StateTokenFixture`; `offchain/session-sites.tsv`; the IO ownership census if a
new site appears; the docs pages.
