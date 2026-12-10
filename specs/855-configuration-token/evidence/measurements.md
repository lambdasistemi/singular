# Measurements: genesis and a representative fold, this branch against origin/main

Serialized transaction size and execution units (memory, steps) per script, for the genesis of a registry and for a fold of one booked registration. Both are measured through the ledger's own script evaluator on the compiled state validator, in the off-chain suite, so the numbers need no devnet.

## Commands and raw outputs

This branch (`d6fbef35b`), from the repository root:

```text
nix build ./onchain#plutus-blueprint                      # the state blueprint of this tree
cd offchain
SINGULAR_STATE_BLUEPRINT=<that blueprint> \
  SINGULAR_STATE_SCRIPT_IDENTITY=../onchain/script-identity.json \
  SINGULAR_READER_CORPUS=../models/singular-application-held/reader-corpus.json \
  nix develop --command cabal test -O0 cage-tests --test-options='--match "measured transactions"'
```

Raw output, the `measurement:` lines of one run: `measurement-branch-d6fbef35b.txt`.

origin/main (`1475d69c1`; the state script and builders are unchanged up to `39b61ab76`). The rows are `Singular.State.StateMeasurementSpec`; `main-measurement.patch` adds that module and its wiring (the cabal test module list and `test/Main.hs`) to main, with the two calls that differ there (`stateScriptFor` takes the application policy, `buildGenesis` takes no application and a creation step that does nothing):

```text
PATCH="$PWD/specs/855-configuration-token/evidence/main-measurement.patch"   # from the branch checkout, before any git -C
git worktree add --detach <dir> 1475d69c1
git -C <dir> apply "$PATCH"
(cd <dir> && nix build ./onchain#plutus-blueprint)        # the state blueprint of main
cd <dir>/offchain
SINGULAR_STATE_BLUEPRINT=<that blueprint> \
  SINGULAR_STATE_SCRIPT_IDENTITY=<dir>/onchain/script-identity.json \
  SINGULAR_READER_CORPUS=<dir>/models/singular-application-held/reader-corpus.json \
  nix develop --command cabal test -O0 cage-tests --test-options='--match "measured transactions"'
```

Raw output: `measurement-main-1475d69c1.txt`. Each row prints lines starting `measurement:`, which the table below copies: sizes in bytes, memory and steps per script in the order the transaction runs them.

Both transactions carry the state script in the witness set (the builders' default when no reference output is named), so the sizes include about 8 KB of script; with a reference script the size falls by that amount. The application is a stand-in script that accepts everything; on this branch its step mints the configuration token the state script requires, on main there is no such step (the open-datum configuration record is added by the application's own builder in both cases and is not in these numbers).

## Revisions

- This branch: the figures were taken at `71302d8a9` and the rows were run again at `d6fbef35b` (raw output in `measurement-branch-d6fbef35b.txt`, the same figures). The state script (hash `f2eda709…`) and the state builders are unchanged between them.
- origin/main: `1475d69c1` for the numbers, with the state script and builders unchanged up to the current head `39b61ab76` (`git log 1475d69c1..origin/main -- onchain offchain/lib/Singular/State` is empty).

## Results

| transaction | script | origin/main `1475d69c1` | this branch | 
|---|---|---|---|
| genesis | serialized size | 8286 bytes | 9236 bytes |
| genesis | state mint | 237006 mem, 90653710 steps | 578041 mem, 249338316 steps |
| genesis | application mint (stand-in) | none | 500 mem, 64100 steps |
| fold of one registration | serialized size | 8653 bytes | 9180 bytes |
| fold | state spend | 1098816 mem, 441165127 steps | 1137516 mem, 467983752 steps |
| fold | state mint (`Folded`) | 45919 mem, 17019773 steps | 46187 mem, 17047631 steps |
| fold | application spend (stand-in) | 500 mem, 64100 steps | 500 mem, 64100 steps |
| fold | application mint, burn of the approval (stand-in) | 500 mem, 64100 steps | 500 mem, 64100 steps |

Reading: the genesis state mint costs about 2.4 times the memory and 2.7 times the steps of main's, which is the second token, the locator output and the configuration mint it checks, and the larger genesis transaction carries two more outputs. A fold costs 3.5% more memory and 6% more steps in the state spend: the opening of the state name against the spent token and the check that no other input sits at the state script. All of these are far below the per-transaction limits (14,000,000 memory, 10,000,000,000 steps).

Numbers are for the revision named in the branch's history at the time of the run (state script hash `f2eda709…`); the nonnegative-terms change that follows moves the application hash and none of these.

## Re-confirmed after the natural-terms guard and the batch limits under the recorded preprod parameters

The state script and the stand-in application of the figures above are unchanged by the natural-terms guard, so the genesis and fold figures stand; the guard adds five comparisons to the creation of the open-datum application only, and the application hash moves (`e699bc8e…`).

The batch limits were measured again with these scripts (`nix run .#no-pin-batch-measurement -- --refresh test/fixtures/batch-measurement`, and `--check` re-evaluates the kept figures), under the preprod parameters recorded on 2026-10-30:

| workload | largest accepted batch before | after |
|---|---|---|
| registrations | 4 | 4 |
| terminations | 7 | 7 |
| mixed | 6 | 5 |

The mixed workload folds one fewer request per transaction: the fold of the state script now opens the state name against the spent token and checks that no other input sits at the state script.
