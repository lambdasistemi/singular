# Plan

Class: changes behaviour (a new provider read on a public interface). OWNER
topology: commit owner Claude Sonnet 5.5, persistent auditor Codex gpt-6.2-sol
(operator, 2026-12-09).

One slice, `transaction-read`: the session field, its record and refusal, every
implementer, the trace name, and tests per requirement.

Strategy:

- The Koios provider answers from the existing transaction-bytes call and
  checks the decoded body's id against the asked id before returning.
- The private facade and the synthetic raw-chain ledger answer from the
  transactions they already hold.
- Recorded preprod fixtures already used by the Koios provider tests supply the
  known-id case; an unknown id and a mismatched body are the refusal cases.

Shared interface: the session record is also extended by #851, #853 and #854.
This lane appends its field after `inclusion`; conflicts are resolved by a
signed merge of origin/main. Proposal published to the milestone desk.

Consumers a session change breaks (census from the commit that added
`inclusion`, 49b415953): Koios provider, private facade, raw-chain fixture, both
`StubSession` copies, session-services spec, confirmation probe, provider trace,
e2e replay spec, test tags and the IO ownership census if a new site appears.
