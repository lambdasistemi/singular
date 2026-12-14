# Gate for the devnet facade transaction rows

Issue 877. This page is for the commit owner, the auditor and the reviewers: each acceptance item, the hosted job and the
verbatim command that proves it. Hosted checks on the pull request head are the net.

## Rows

| Row | Acceptance it proves | Hosted job | Verbatim command | Expected exit |
| --- | --- | --- | --- | --- |
| G1 | cbor-row-carries-block, info-row-carries-block-time, existing-keys-stay, key-set-from-recording, values-from-the-block, hosted; the asked rows only, no row for an unknown id, `tx_status` unchanged | `registry.yml` `cage-tests` (CI change in this ticket: the new examples run in this job) | `cd offchain && nix run --quiet .#cage-tests` | 0 |
| G2 | can-fail: the new examples fail on the base facade and pass on the candidate | `registry.yml` `cage-tests` | `cd offchain && nix run --quiet .#cage-tests -- --match "<the new spec's path>"` on the base facade, then on the candidate | non-zero, then 0 |
| G3 | the off-chain packages build and lint | `ci.yml` `offchain-component-build`, `offchain-lint` | `nix build --quiet .#component-build`; `(cd offchain && nix run --quiet .#lint)` | 0 |
| G4 | new source files are classified | `ci.yml` inventory job | `nix run --quiet .#inventory-check` | 0 |
| G5 | fixture state, node confinement, input-output ownership, root lint, the specification folder | `ci.yml` `dev-shell-checks`, `dev-shell` | `nix develop --quiet -c bash tools/no-global-fixture-state.sh`; `nix develop --quiet -c just node-confinement`; `nix develop --quiet -c just io-ownership-check`; `nix develop --quiet -c just lint`; `nix develop --quiet -c just check-presentation` | 0 |
| G6 | the facade's server and follower keep their lifecycle and fatal-failure behaviour | `registry.yml` facade lifecycle controls | `nix run --quiet .#facade-lifecycle-controls` | 0 |
| G7 (hosted only) | the facade still serves devnet confirmation through `tx_info`, and the devnet still starts at its protocol version | `registry.yml` e2e part `node-boot`, devnet protocol controls | `cd offchain && LANE=node-boot nix run --quiet .#cage-tests-e2e -- --match "{lane:$LANE}" --fail-on=empty`; `nix run --quiet ./offchain#devnet-protocol-controls` | 0 |
| G8 (hosted only) | pages | `ci.yml` `rendered-docs` | `nix run --quiet .#docs-check` | 0 |

## Budget

G1 to G6 run locally once on the final candidate; the inner loop runs G2's filter. G7 and G8 are judged by the hosted run on
the pushed head. A hosted failure is one repair commit.
