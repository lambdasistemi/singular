# Gate for submission evidence

Issue 854. For the commit owner, the auditor and the reviewers: each acceptance item, the hosted job and the verbatim
command that proves it. Hosted checks on the pull request head are the net. Synthesized by the ticket owner from the
workflows at base 1475d69c1 (the approved team has no gate-author seats).

## Rows

| Row | Acceptance it proves | Hosted job | Verbatim command | Expected exit |
| --- | --- | --- | --- | --- |
| G1 | attempts are requests sent, unanswered recorded, uncertain refusal stays uncertain, returned id checked, journal carries the evidence, redirect recorded not followed (transport, client, provider, session and `singular submit` boundaries) | `registry.yml` `cage-tests` | `nix run --quiet .#cage-tests` (focused while iterating with `-- --match "<describe path>"`; whole suite on the candidate) | 0 |
| G2 | the off-chain packages build and lint | `ci.yml` `offchain-component-build`, `offchain-lint` | `nix build --quiet .#component-build`; `(cd offchain && nix run --quiet .#lint)` | 0 |
| G3 | every provider and stub fills the record: open-datum still builds and passes | `ci.yml` `open-datum-component-build`, `open-datum-tests` | `cd applications/open-datum/offchain && nix build --quiet .#component-build`; `cd applications/open-datum/offchain && nix run --quiet .#open-datum-tests` | 0 |
| G4 | the provider layer stays confined; new mutable cells are declared | `ci.yml` `dev-shell-checks` | `nix develop --quiet -c just node-confinement`; `nix develop --quiet -c just io-ownership-check` | 0 |
| G5 | formatting and hlint as the conformance workflow runs them | `conformance.yml` `format-check` | `nix run --quiet .#format-check`; `nix run --quiet .#hlint-check` | 0 |
| G6 | the specification folder renders | `ci.yml` `rendered-docs` | `nix run --quiet .#docs-check`, under `env -i` with only `nix` and `git` on the path | 0 |
| G7 | submission on a real node still accepted and confirmed (net only, hosted) | `registry.yml` `e2e-part` lane node-boot | `nix run --quiet .#cage-tests-e2e -- --match "{lane:node-boot}" --fail-on=empty` | 0 |

`just ci` runs once on the final candidate. G7 is not run locally.

## RED

Each slice's RED commit makes G1 fail for each acceptance line it names, and for no other reason (the receipt names the
failing examples). A test that passes on the base proves nothing for that line.

## Budget

Each build or test runs in a named scope: `systemd-run --user --scope --unit=t854-<row>-<n> -p MemoryMax=24G timeout 3600
<command>`. Gate minutes per candidate: 60. A hosted failure is one repair commit, never a local rerun of the hosted list.
