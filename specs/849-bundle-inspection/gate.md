# Gate for bundle inspection

Issue 849. This page is for the commit owner, the auditor and the reviewers: each acceptance item, the hosted job and the
verbatim command that proves it. Hosted checks on the pull request head are the net.

## Rows

| Row | Acceptance it proves | Hosted job | Verbatim command | Expected exit |
| --- | --- | --- | --- | --- |
| G1 | the ten checks, bundle order, report and statuses, every check can fail, declared like every command; help snapshots change only by the new entries | `registry.yml` `cage-tests` | `cd offchain && nix run --quiet .#cage-tests` | 0 |
| G2 | the off-chain package builds and lints | `ci.yml` `offchain-component-build`, `offchain-lint` | `cd offchain && nix build --quiet .#component-build`; `(cd offchain && nix run --quiet .#lint)` | 0 |
| G3 | open-datum still builds and passes | `ci.yml` `open-datum-component-build`, `open-datum-tests` | `cd applications/open-datum/offchain && nix build --quiet .#component-build`; `cd applications/open-datum/offchain && nix run --quiet .#open-datum-tests` | 0 |
| G4 | the registry tree names no application | `ci.yml` `offchain-component-build` | `nix run --quiet .#application-separation-check` | 0 |
| G5 | the documented command surface names the new command and its flags | `registry.yml`, the documented command-line flags job | `nix run --quiet .#cli-flags-check` | 0 |
| G6 | pages and the specification folder | `ci.yml` `rendered-docs` | `nix run --quiet .#docs-check`, run with only `nix` and `git` on the path | 0 |
| G7 | the skill names only commands the built programs have | `ci.yml` `skill-commands` | `nix build --quiet .#checks.x86_64-linux.skill-commands` | 0 |
| G8 | node confinement and input-output ownership for the new reader | `ci.yml` `dev-shell-checks` | `nix develop --quiet -c just node-confinement`; `nix develop --quiet -c just io-ownership-check` | 0 |

## Budget

Each build or test runs in a named scope: `systemd-run --user --scope --unit=t849-<row>-<n> -p MemoryMax=24G timeout 3600
<command>`. The hosted run on the pushed head is the net; a hosted failure is one repair commit.
