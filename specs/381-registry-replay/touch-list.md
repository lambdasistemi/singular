# Touch list: every file the independent-user journey edits, creates or deletes

As the desk ordering merges, I read here every file this ticket edits, creates or deletes, and the shared surfaces it crosses, so that I can order the merge without opening the diff. The ticket is [issue 381](https://github.com/lambdasistemi/singular/issues/381), pull request 433, rebased on main `f9652eb7` under the merge slot (history: stacked on PR 525). It covers the four runs of the [mandate](mandate.md). A slice that needs a file not on this list asks before editing it.

## Created

| File | Run | Purpose |
| --- | --- | --- |
| `tools/registry_two_actors_control.sh` | one | wrapper that judges the foreign-open control from exit statuses and marker lines |
| `tools/registry_two_actors_control.test.sh` | one | stand-in cases that prove the wrapper tells a guard failure from a setup failure and from a pass |
| `tools/registry_two_actors_status.test.py` | one | permanent check of the journey's setup, row and guard statuses and of its teardown |
| `specs/381-registry-replay/mandate.md`, `touch-list.md` and their speech companions | planning | work order and this list |
| a patch file and its Nix derivation for the control build whose replay maps an edge wrongly | four | carrier of the one history fault a provider cannot serve; only if the mandate's fences hold, else the row stays pending |

## Edited

| File | Run | Edit |
| --- | --- | --- |
| `tools/registry_two_actors.py` | one to six | the harness: token-only actors, trace guard, computed report, cross-actor folds, refusals, reject and reclaim, history faults; run six moves the booking verbs and the termination fold to `open-datum`, and the registry is created with `open-datum create` |
| `flake.nix` | one, four, six | the apps `registry-two-actors` and `registry-two-actors-control`, and the replay-fault control app; run six builds `open-datum` and its deployment blueprint from the repository |
| `.github/workflows/registry.yml` | one, four | the hosted jobs for the journey and its controls |
| `specs/381-registry-replay/{spec,plan,decisions,tasks,verification}.md` and companions | planning, four | statements corrected to the managed-state base; the verification record |
| `docs/consumer-onboarding.md`, its speech companion and the narration clips it changes | four, six | the statement that joining by state token is pending; run six states the delivered token join |
| `applications/open-datum/offchain/test/Singular/Application/OpenDatum/IndependentActorsSpec.hs` | six | the independent-actors spec, moved with history; module and imports retargeted to the application package |
| `applications/open-datum/offchain/open-datum.cabal`, that package's `test/Main.hs` | six | one registration line; the import and the describe beside the neighbouring specs |

Already on the branch before the four runs, from the earlier nine commits: the pages `docs/cli-recovery.md`, `docs/consumer-onboarding.md`, `docs/offchain-deployment-owners.md`, the specs of tickets 102, 122, 324, 325 and 362. The independent-actors spec moved in run six to `applications/open-datum/offchain/test/Singular/Application/OpenDatum/IndependentActorsSpec.hs`, with one registration line in that package's `open-datum.cabal` and its import and describe in that package's `test/Main.hs`; `offchain/singular-registry.cabal` and `offchain/test/Main.hs` end equal to main.

## Deleted

None.

## Shared surfaces crossed

| Surface | Other lanes that touch it | Note |
| --- | --- | --- |
| `offchain/singular-registry.cabal`, `offchain/test/Main.hs` registration lines | the managed-state ticket (PR 525) | equal to main after run six; the spec registers in the open-datum package instead |
| `flake.nix` apps block | the restoration and concurrent-booking tickets (471, 518) | only added apps; no existing line is changed |
| `.github/workflows/registry.yml` jobs | any ticket adding a hosted job | only added jobs |
| the harness's booking verbs `insert`, `update`, `terminate` | the command-line split (528) | the split landed: the verbs and the termination fold run on `open-datum`; the flake apps build `open-datum` and its deployment blueprint from the repository |

Out of scope by number: 485, 528, 529, 503, 492, 437, 471, 518, 477, 505.
