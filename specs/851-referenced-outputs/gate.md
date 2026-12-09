# Gate for the referenced-outputs read

Issue 851. This page is for the commit owner, the auditor and the reviewers: each acceptance item, the hosted job and
the verbatim command that proves it. Hosted checks on the pull request head are the net. A change to the shared
`Session` record reaches open-datum, conformance and the development-shell checks, so their rows are here from intake.

## Rows

| Row | Acceptance it proves | Hosted job | Verbatim command | Expected exit |
| --- | --- | --- | --- | --- |
| G1 | one answer for every asked reference, agrees with the exact read, a missing reference is not a failure, the chained view lays the staged transactions over the chain, every session wrapper carries the read, Koios reads in batches, released session refuses | `registry.yml` `cage-tests` | `cd offchain && nix run --quiet .#cage-tests` | 0 |
| G2 | the shipping raw-session contract, where a case for the read is added, holds on every adapter | `registry.yml` `contract` | `cd offchain && CONTRACT_RESULTS="$PWD/../.contract-851.jsonl" nix run --quiet .#contract-tests` | 0 |
| G3 | the off-chain package builds and lints | `ci.yml` `offchain-component-build`, `offchain-lint` | `nix build --quiet .#component-build`; `(cd offchain && nix run --quiet .#lint)` | 0 |
| G4 | open-datum still builds, lints and passes with its session fixtures carrying the read | `ci.yml` `open-datum-component-build`, `open-datum-tests` | `cd applications/open-datum/offchain && nix build --quiet .#component-build`; `cd applications/open-datum/offchain && nix run --quiet .#lint`; `cd applications/open-datum/offchain && nix run --quiet .#open-datum-tests` | 0 |
| G5 | conformance support sessions carry the read | `conformance.yml` `conformance-checks`, `format-check` | `cd conformance && nix run --quiet .#conformance-appendix-tests`; `cd conformance && nix run --quiet .#format-check` | 0 |
| G6 | node confinement, input-output ownership and root lint | `ci.yml` `dev-shell-checks`, `dev-shell` | `nix develop --quiet -c just node-confinement`; `nix develop --quiet -c just node-confinement-controls`; `nix develop --quiet -c just io-ownership-check`; `nix develop --quiet -c just lint` | 0 |
| G7 | pages and the specification folder | `ci.yml` `rendered-docs` | `nix run --quiet .#docs-check`, run with only `nix` and `git` on the path | 0 |
| G8 | the registry tree names no application (added in gate version 2, after the hosted run of 2b09c627 refused the census table) | `ci.yml` `offchain-component-build`, its separation steps | `nix run --quiet .#application-separation-check`; `nix run --quiet .#application-separation-controls`; both again under `env -i` with only `nix` and `git` on the path | 0 |

## Budget

Each build or test runs in a named scope: `systemd-run --user --scope --unit=t851-<row>-<n> -p MemoryMax=24G timeout
3600 <command>`. `just ci` once on the final candidate. The hosted run on the pushed head is the net; a hosted failure
is one repair commit, never a local campaign of hosted jobs.
