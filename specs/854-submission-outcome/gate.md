# Gate for the submission outcome

Issue 854. This page is for the commit owner, the auditor and the reviewers: each acceptance item, the hosted job and the
verbatim command that proves it. The requirements are in [the specification](spec.md). Hosted checks on the pull request
head are the net; the commands below run scoped to what the slice can break.

## Rows

| Row | Acceptance it proves | Hosted job | Verbatim command | Expected exit |
| --- | --- | --- | --- | --- |
| G1 | refusal after an unanswered attempt is uncertain, a refusal at the first answer stays a refusal, the returned id is checked, attempts in the trace, singular unchanged elsewhere | `registry.yml` `cage-tests` | `cd offchain && nix run --quiet .#cage-tests` (narrowed with `-- --match <group>` during the slice; whole on the candidate) | 0 |
| G2 | the off-chain package builds and lints, every provider and caller in it handles the outcome | `ci.yml` `offchain-component-build`, `offchain-lint` | `cd offchain && nix build --quiet .#component-build`; `(cd offchain && nix run --quiet .#lint)` | 0 |
| G3 | open-datum, a caller and a provider stand-in, builds, lints and passes | `ci.yml` `open-datum-component-build`, `open-datum-tests` | `cd applications/open-datum/offchain && nix build --quiet .#component-build`; `cd applications/open-datum/offchain && nix run --quiet .#lint`; `cd applications/open-datum/offchain && nix run --quiet .#open-datum-tests` | 0 |
| G4 | the registry tree names no application | `ci.yml` `offchain-component-build` | `nix run --quiet .#application-separation-check` | 0 |
| G5 | the end-to-end submission checks against a development network still pass with the new outcome | `registry.yml` `e2e-part` (Generic node, wallet and submission E2E) | `cd offchain && nix run --quiet .#cage-tests-e2e -- --match "{lane:<lane>}" --fail-on=empty`, the lane that holds the submission checks; hosted runs every lane | 0 |
| G6 | pages and the specification folder | `ci.yml` `rendered-docs` | `nix run --quiet .#docs-check`, run with only `nix` and `git` on the path | 0 |
| G7 | input-output ownership, when the diff adds a mutable reference or a file handle | `ci.yml` `dev-shell-checks` | `nix develop --quiet -c just io-ownership-check` | 0 |

## Controls

- G1's new checks fail on the base: a refusal after an unanswered attempt is reported as a ledger refusal there, and an
  accepted answer naming another id is reported as accepted.
- Help snapshots and parser corpora are not in the diff.

## Budget

Each build or test runs in a named scope: `systemd-run --user --scope --unit=t854-co-<row>-<n> -p MemoryMax=24G timeout 3600
<command>`. `just ci` is not run locally; the hosted run on the pushed head is the net. A hosted failure is one repair
commit, not a local rerun of the hosted list.
