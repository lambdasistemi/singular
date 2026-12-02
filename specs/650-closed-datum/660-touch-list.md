# Closed-datum journey: touch list

The only files the writer may change. A file outside this list needs a ruling before
it is touched. Base: main f23370a7 when written, rebased once onto 38c2e436 (issues 654 and
491 part two merged). Open pull requests 657, 658, 644, 615, 597, 516 and 384 were
read on 15 October 2026 for collisions.

## Production

| File | Edit or create | Why | Collision |
|---|---|---|---|
| `tools/demo1_closed_journey.sh` | create | The journey: the steps of the specification, with helper functions read by name from the open journey and the few top-level blocks copied. | None. |
| `tools/demo1_closed_check.sh` | create | Assembles the release with the existing `release-artifacts` app and verifies it with the closed wrapper. | None. |
| `flake.nix` | edit | The verifier wrapper takes its journey file as a parameter and is instantiated for the open and the closed journey; `managedScripts` carries the closed journey; the new app `demo1-closed-check` is declared beside `demo1-cli-check`. | Open pull request 597 edits this file near the comparison and result-cache apps, far from the verifier wrapper (around lines 290 to 505) and the Demo 1 apps (around lines 560 to 640). A rebase is mechanical. |
| `.github/workflows/registry.yml` | edit | The job "Closed-datum journey from the release archive", added after the open Demo 1 job. | None open. Pull request 597 edits `negative-host.yml`, 644 edits `ci.yml` and 615 edits `conformance.yml`. |
| `onchain-release/DEMO1.md` | edit | One paragraph naming the job and the app, after the paragraph issue 654 adds. | Pull request 657 edits the same file near line 246. Merges first; the rebase takes both paragraphs. |

## Documentation

| File | Edit or create | Why | Collision |
|---|---|---|---|
| `specs/650-closed-datum/660-spec.md`, `660-plan.md`, `660-tasks.md`, `660-touch-list.md`, `660-gate.md` | create | This mandate and its frozen gate. | None. |

## Read, and found to need no edit

| File | Why it needs none |
|---|---|
| `tools/verify_release.sh` | Takes its journey from an environment variable and checks the recorded invocations of `create`, `insert`, `update`, `terminate` and `inspect`, which the closed journey runs. |
| `tools/demo1_cli_check.sh`, `tools/demo1_cli_journey.sh` | The open job's own files; the closed journey reads functions out of the second. |
| `tools/managed_state.sh` | Sourced from the directory the journey travels in. |
| `tools/declared_checks_not_hosted.list` | The new app is run by a workflow step, so it needs no entry. |
| `.github/workflows/ci.yml` | The two census jobs read the flake and the workflows; no new job name there. |
| `offchain/`, `applications/`, `onchain/`, `lean/` | No product change by this ticket. |

## Not touched, by name

Every Haskell and Aiken file. The wallet-preparation files: `Entry.hs`, `Plan.hs`,
`Preview.hs`, `WalletShortfallSpec.hs`, the registry command line's `Prepare.hs`,
`Plan.hs` and `CommandRunSpec.hs`. The wallet, vault, passphrase and local-services
files. The registry library and the `singular` commands. The open-datum on-chain code
and its identity records. `negative-host.yml` and the negative-host sources.

## Rulings taken

| Question | Ruling |
|---|---|
| Can the journey be an edit of the open journey? | No: the open job is unchanged by requirement, and the open journey is 2681 lines of controls for the open scene. |
| Where is the run page note? | In the run page the release archive carries, one paragraph, because no narration clips cover it. |
| Does `inspect` print the mode? | No, by issue 654's contract. The page read and the refusal show it; see the limits in the specification. |
