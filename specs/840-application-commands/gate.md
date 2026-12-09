# Gate for application commands

Issue 840. This page is for the commit owner, the auditor and the reviewers: each acceptance item, the hosted job and the
verbatim command that proves it. The requirements are in [the specification](spec.md). Hosted checks on the pull request
head are the net; the commands below run scoped to what the slice can break.

## Rows

| Row | Acceptance it proves | Hosted job | Verbatim command | Expected exit |
| --- | --- | --- | --- | --- |
| G1 | application commands run, flags declared once, help from the declarations, refusals name the program, Singular's commands under an application, no shadowing, signer opened once; singular unchanged (help snapshots and parser corpora pass with their fixtures untouched) | `registry.yml` `cage-tests` | `cd offchain && nix run --quiet .#cage-tests` (during the slice it may be narrowed with `-- --match <group>`; whole on the candidate) | 0 |
| G2 | the off-chain package builds and lints | `ci.yml` `offchain-component-build`, `offchain-lint` | `cd offchain && nix build --quiet .#component-build`; `(cd offchain && nix run --quiet .#lint)` | 0 |
| G3 | open-datum, which imports the front door's pieces, builds, lints and passes unchanged | `ci.yml` `open-datum-component-build`, `open-datum-tests` | `cd applications/open-datum/offchain && nix build --quiet .#component-build`; `cd applications/open-datum/offchain && nix run --quiet .#lint`; `cd applications/open-datum/offchain && nix run --quiet .#open-datum-tests` | 0 |
| G4 | the registry tree names no application | `ci.yml` `offchain-component-build` | `nix run --quiet .#application-separation-check` | 0 |
| G5 | the packaged `singular` still answers its help | `ci.yml` `open-datum-singular-smoke` | `nix run --quiet .#singular -- --help` | 0 |
| G6 | pages and the specification folder | `ci.yml` `rendered-docs` | `nix run --quiet .#docs-check`, run with only `nix` and `git` on the path | 0 |
| G7 | input-output ownership, when the diff adds a mutable reference or a file handle | `ci.yml` `dev-shell-checks` | `nix develop --quiet -c just io-ownership-check` | 0 |

## Controls

- G1's new checks fail on the base: the stand-in application cannot be passed to the base's front door.
- The help snapshot and parser corpus fixtures are not in the diff. The open-datum test tree has one change: the call in
  `ReaderSpec.hs` that passes the front door's argument follows the new value; no assertion or fixture changes.

## Budget

Each build or test runs in a named scope: `systemd-run --user --scope --unit=t840-<row>-<n> -p MemoryMax=24G timeout 3600
<command>`. `just ci` is not run locally; the hosted run on the pushed head is the net. A hosted failure is one repair
commit, not a local rerun of the hosted list.
