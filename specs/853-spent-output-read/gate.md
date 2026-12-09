# Gate for the live, spent or unknown read

Issue 853, base origin/main 1475d69c1. For the commit owner, the auditor and reviewers: each acceptance
item, the hosted job and the verbatim command that proves it. The hosted run on the pushed head is the
net; a hosted failure is one repair commit. The approved team has no gate-author seats; the ticket owner
wrote these rows from the workflows, and the auditor reviews them at the first checkpoint.

## Rows

| Row | Acceptance it proves | Hosted job | Verbatim command | Expected exit |
| --- | --- | --- | --- | --- |
| G1 | every requirement on the unit layers: Koios provider against its fake server, recorded public Koios response, chained view, trace, stubs; existing output reads unchanged | `registry.yml` `cage-tests` | `cd offchain && nix run --quiet .#cage-tests` | 0 |
| G2 | every-adapter-agrees: live, spent with consumer and unknown on the in-memory adapter and the generated development chain through the private facade and Koios wire | `registry.yml` `contract` | `cd offchain && nix run --quiet .#contract-tests`; `cd offchain && nix run --quiet .#contract-external` | 0 |
| G3 | the off-chain package builds and lints | `ci.yml` `offchain-component-build`, `offchain-lint` | `nix build --quiet .#component-build`; `(cd offchain && nix run --quiet .#lint)` | 0 |
| G4 | open-datum builds, lints and passes with its session stubs extended | `ci.yml` `open-datum-component-build`, `open-datum-tests` | `cd applications/open-datum/offchain && nix build --quiet .#component-build`; `cd applications/open-datum/offchain && nix run --quiet .#lint`; `cd applications/open-datum/offchain && nix run --quiet .#open-datum-tests` | 0 |
| G5 | the registry tree names no application | `ci.yml` `offchain-component-build` | `nix run --quiet .#application-separation-check` | 0 |
| G6 | node confinement and input-output ownership | `ci.yml` `dev-shell-checks` | `nix develop --quiet -c just node-confinement`; `nix develop --quiet -c just io-ownership-check` | 0 |
| G7 | new modules or files are classified | `ci.yml` `inventory` | `nix run --quiet .#inventory-check` | 0 |
| G8 | pages and the specification folder | `ci.yml` `rendered-docs` | `nix run --quiet .#docs-check`, under `env -i` with only `nix` and `git` on the path | 0 |
| G9 | the private facade still starts and stops cleanly (only if the facade changes) | `registry.yml` `facade-lifecycle-controls` | `cd offchain && nix run --quiet .#facade-lifecycle-controls` | 0 |
| G10 | shell, yaml and workflow lint (only if the diff touches them) | `ci.yml` `dev-shell` | `nix develop --quiet -c just lint` | 0 |

The development-chain end-to-end parts (`registry.yml` `e2e-part`) and the no-pin journeys are the
hosted net for the facade; they are not run locally.

## Budget

Each build or test runs in a named scope, never more than two at once:
`systemd-run --user --scope --unit=t853-<row>-<n> -p MemoryMax=24G timeout 3600 <command>`.
`just ci` is not run locally.
