# Public preprod read-only smoke, 10 December 2026

As a reader of a registry, and as a person preparing a transaction for someone else to sign, I
need the Koios provider to answer from the public service alone. This run reads public preprod
Koios at `https://preprod.koios.rest/api/v1` (schema `v1.4.2`, retrieved 2026-12-10 04:46 UTC and
hashed in [the schema receipt](evidence/20261210/schema-receipt.json)) with executables built from
commit `33846561b7dd4aad4d6ce64ce81575c99c4feab4`: no node socket, no signing key, no bearer token,
fresh empty state directories, public addresses only (the demonstration actors' `.addr` files). The
registry is the version 1.0.0 demonstration registry, state token
`499291dbc77fb84b590e4f2d728788aa06191627a2c5c95b6bc4d679.f82a18780201a3d9dff0f6c8ed00127feae27ed20d51b45de6f8be2a5ff3bbe2`.
Every command, its exit status and its wall time are in
[results.json](evidence/20261210/results.json); the files named below are in
[evidence/20261210](evidence/20261210/manifest.json), each bound by SHA-256.

The executables were built from that commit: `singular` with `cd offchain && nix build .#singular`, `open-datum` with
`cd applications/open-datum/offchain && nix build .#open-datum`, and the read-only probe `singular-koios` with
`cd offchain && nix develop -c cabal build singular-koios -O0` (the flake does not expose it as a package). The commands in
`results.json` are written as run with those executables on the path. `$SCRATCH` is an empty directory, the working directory of the
write runs, with a fresh state directory below it for each run; `$BLUEPRINT` is `onchain/plutus.json` of the version 1.0.0 release
(SHA-256 `70633945a082f16be144ea25a60788710165b569f890c18d047880386908b694`). Two payload files were used: `payload.json`
containing `{"int":389}` and `payload-plain.json` containing `{"smoke":389}`. In the committed outputs the absolute locations of the
scratch directory, the executables and the blueprint were replaced by these names, and `results.json` carries the commands of the
write runs; values, timings and outcomes are as recorded.

## What the client reads

`singular-koios probe`, one invocation per call. Wall time includes the process start.

| Call | Argument | Result | Wall time |
| --- | --- | --- | --- |
| tip | none | slot 141194633, height 5511482, epoch 330 | 359 ms |
| genesis | none | network magic 1 | 359 ms |
| address outputs | Alice's public address | 15 outputs | 767 ms |
| asset outputs | the state token | one output at the state script address | 600 ms |
| asset history | the state token | three transactions, the creation first | 1019 ms |
| transaction information | the creation transaction | valid, one input, two reference inputs, three outputs | 356 ms |
| transaction bytes | the creation transaction and the last state transaction | decoded, identity checked | 584 ms, 626 ms |
| transaction status | the last state transaction | 147300 confirmations | 376 ms |
| epoch parameters | epoch 330 | decoded | 484 ms |
| current protocol parameters | none | decoded | 656 ms |
| registration status | a registered and an unregistered script reward account | registered; not registered | 317 ms, 416 ms |
| asset list of the policy, asset information | the state policy and token | answered | 322 ms, 631 ms |

The decoded answers are in [probe](evidence/20261210/probe/timings.txt), the raw answers of the main calls in
[fixtures](evidence/20261210/manifest.json) (recorded with `singular-koios record`).

## What the commands read

`registry inspect` (the neutral command) and `inspect` (the application's) on the demonstration
registry, with `--json --query-work`:

| Key | Answer | Wall time |
| --- | --- | --- |
| `alice` (terminated in the demonstration) | `terminal`, state output `54bd91604e97f5223c57b4296062b7e3c7ca58c482bc2f70fbba45f636c5e6cf#0` | 4484 ms |
| `bob`, never registered | `never-registered` | 3656 ms |
| `nobody-here`, never registered | `never-registered` | 3316 ms |
| `alice`, application command | `terminal`, the same state output and root | 4426 ms |

Each answer replays the registry's whole public history from Koios (fourteen calls, fifteen rows,
530672 bytes) and ends at the same state output and root. The narrated run of the first
([trace](evidence/20261210/singular-inspect-alice.trace.jsonl)) opens one session, `Unbound`, and times each
call: history 804 ms, asset outputs 618 ms (two calls), genesis 375 ms, transaction information
1554 ms (five calls), transaction bytes 1099 ms (five calls).

## The write forms, without signing or submitting

At this revision the `--preview` switch no longer exists. `singular registry create` and the
application's `create`, `insert`, `update` and `terminate` refuse it by name
([refusal texts](evidence/20261210/staged/preview-singular-create.refusal.txt)). The form that takes no signing key, reads Koios, runs the
same builders and writes an unsigned bundle for an external signer is `--wallet-address ADDRESS --bundle FILE`;
it ends as `waiting-for-signatures` or in a named refusal. This run used that form for the four writes,
with the application's executable and the version 1.0.0 blueprint.

| Form | Outcome | Wall time | Evidence |
| --- | --- | --- | --- |
| create, Carol's address | `waiting-for-signatures`: the first output of the new registry is a live holding of the token alone; both validators found as live reference scripts | 16991 ms | [out](evidence/20261210/staged/create.out), [trace](evidence/20261210/staged/create.trace.jsonl), [phase log](evidence/20261210/staged/create.phase.jsonl) |
| insert key `smoke-389`, Bob's address, deposit 3000000 | `waiting-for-signatures`: booking with its deadlines and refund address | 16459 ms | [out](evidence/20261210/staged/insert.out), [trace](evidence/20261210/staged/insert.trace.jsonl), [phase log](evidence/20261210/staged/insert.phase.jsonl) |
| update, Alice's address, her demonstration holding | refused: the holding is not on the chain | 2656 ms | [out](evidence/20261210/staged/update.out), [trace](evidence/20261210/staged/update.trace.jsonl), [phase log](evidence/20261210/staged/update.phase.jsonl) |
| terminate, Alice's address, the same holding | refused: the holding is not on the chain | 2800 ms | [out](evidence/20261210/staged/terminate.out), [trace](evidence/20261210/staged/terminate.trace.jsonl), [phase log](evidence/20261210/staged/terminate.phase.jsonl) |

Three earlier attempts are kept as refusals, not hidden: insert and update with a payload file that is
Plutus data in the detailed schema (refused before any read, 89 ms and 98 ms), and insert with the
default deposit of 2000000, below the minimum ada of the holding it commits (2038630).

Each form was then repeated with the phase log switched on (`SINGULAR_LOG`), with the same outcomes: create
waiting for signatures (19028 ms), update and terminate refused (2861 ms and 2656 ms), insert waiting for signatures
(17586 ms), and `registry inspect` for `alice` answering `terminal` (4178 ms). The phase logs record every query with its
duration, each session opened `Unbound`, the build, the evaluations and the stage:

| Phase log | Lines | Queries | Sessions | Other phases |
| --- | --- | --- | --- | --- |
| [create](evidence/20261210/staged/create.phase.jsonl) | 86 | 67 | 6 | 4 evaluations, validity bound, build, stage |
| [insert](evidence/20261210/staged/insert.phase.jsonl) | 95 | 78 | 5 | 4 evaluations, validity bound, build, stage |
| [update](evidence/20261210/staged/update.phase.jsonl) | 21 | 14 | 3 | build |
| [terminate](evidence/20261210/staged/terminate.phase.jsonl) | 21 | 14 | 3 | build |
| [inspect](evidence/20261210/singular-inspect-alice.phase.jsonl) | 17 | 15 | 1 | none |

None of the commands made a write call: every narrated run and every phase log names only read calls (address,
asset, transaction, reference script and parameter reads), and none contains a line naming a submission
(`grep -ci submit` is 0 on each). No bundle was signed or sent. The refused update and terminate end after the
holding read; their phase logs have no stage entry.

## Where the session facts are recorded at this revision

The issue asks that receipts report each fact `Unverified` and each session `Unbound`. At this revision no receipt of
these commands carries a session fact with a verdict; the binding is recorded, the verdict is not.
[session-evidence.json](evidence/20261210/session-evidence.json) lists, per command, the fields found:

| Command | Receipt or document fields | Session entry in the phase log | Session entry in the narrated run | `Unverified` in any retained file |
| --- | --- | --- | --- | --- |
| staged create, insert | `bundle`, `command`, `expected`, `outcome`, `reconciled` | `binding`, `phase` (`view`), `session`, `ts` | `backend-view-opened`: `binding`, `event`, `level`, `scope`, `session`, `view` | none |
| staged update, terminate (refused) | `command`, `outcome`, `reason` | the same | the same | none |
| `registry inspect` | `answer`, `application`, `command`, `keyHex`, `provider`, `queryWork`, `registry`, `root`, `stateOutput` | the same | the same | none |

`binding` reads `Unbound` in every session of every run. The only `verdict` field in these files is `"verdict": "genuine"`
on the reference-script candidates of create's receipt, a script discovery verdict and not a session fact.
Reading the code, not observed here: `Singular.CLI.Session` builds a session receipt at each build, with `session`,
`networkMagic`, `binding`, `facts` (each with a `verdict`) and `rawSources`; the staged-bundle branch discards it, and the
signing branch stores it in the journal entry field `journalSession` of a submitted transaction. This run signs and
submits nothing, so that path was not exercised. Whether the staged receipts should carry the session evidence is a
product question this record does not settle.

## Limits and findings

- No live holding exists in the demonstration registry: Alice's was terminated and nothing was created to replace it
  ("a terminated holding is not recreated"). Update and terminate therefore ended in refusals;
  no bundle for either was built from a real holding, so that half of the live acceptance is still unmet.
- No receipt of these commands carries a session fact with a verdict, as the previous section shows: the session
  binding is in the narrated runs and the phase logs only. The earlier record's create preview receipt did carry session evidence.
- The key `Alice` (capital) is a different key from the demonstration's `alice`; the first inspect run with it answered
  `never-registered` ([evidence](evidence/20261210/singular-inspect-Alice-capital.json), wall time not recorded), which is correct for that key.
- The wall times include a cold connection per command; they are single runs, not benchmarks.
- These reads establish what Koios said at this time. They do not verify ledger rules, submit anything, or show a
  fold or a lifecycle.

---

# Public preprod read-only smoke, 7 October 2026

As a CLI user, I need a preview to name the evidence it used without submitting
a transaction. This run uses public Koios at
`https://preprod.koios.rest/api/v1`, schema `v1.4.2`, without a node socket,
signing key or bearer token. It does not complete #389's live acceptance.

## Observed results

The baseline is main `32bba1adc232fb3da5e84ea52e51ab95f670e8f1`.
Its packaged executable is recorded in `main-results.json`. The fix changes
only creation's public-address preview receipt: it adds the acquired scope's
`sessionReceipt` after reading wallet outputs and deriving the identity.
The fixed executable is recorded in `fixed-results.json`.

| Command | Result |
| --- | --- |
| Baseline inspect | Refused: `TrieState UndecodableRequest` |
| Baseline create preview | Success, but missing session evidence |
| Baseline insert preview | Refused: `TrieState UndecodableRequest` |
| Baseline update preview | Refused: `TrieState UndecodableRequest` |
| Baseline terminate preview | Refused: `TrieState UndecodableRequest` |
| Fixed create preview | Success in 1.341 seconds; Unbound session, one consumed AtAddress fact marked Unverified |

The refusal identifies transaction
`979bae00b3c0ae3e7003b335f2239b867a2fd35a07b203a860e9e4aae08ca0ad`,
with one action and zero decoded requests. It is not successful inspect or
preview evidence. The newer demo journal records a partial create, so it is
not substituted for a completed compatible registry with an active holding.

## Reproduce the repaired preview

Build the candidate with `cd offchain && nix build .#singular`.
Using a deployed blueprint and a funded public preprod address, run:

```sh
SINGULAR_LOG=create.phase.jsonl result/bin/singular registry create --preview \
  --state-dir /tmp/new-preview-target --wallet-address "$PUBLIC_ADDRESS" \
  --blueprint "$DEPLOYED_BLUEPRINT" \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
  --receipt create.receipt.json
jq -e '.sessionEvidence as $s
  | $s.binding == {kind:"Unbound"}
    and ($s.facts | length > 0)
    and ($s.facts | all(.session == $s.session and .binding == $s.binding
      and .verdict == "Unverified"))' create.receipt.json
```

The same predicate fails on the baseline receipt and passes on the repaired
receipt. The target directory remains absent. The saved source registry was
copied for the baseline run and remained byte-identical.

## Retained evidence and limits

[Evidence files](evidence/20261007/manifest.json) bind the receipt
and phase-log bytes by SHA-256. JSON receipts and line-delimited JSON phase
logs preserve the complete evidence.
`main-results.json` and `fixed-results.json` contain exact commands, wall times,
URLs, schema revision and exit statuses. Schema receipts retain retrieval time
and content hashes. The phase logs include each query duration and the insert
attempt's complete phase sequence; a refused insert has no successful build
phase to report.

The repaired create queried protocol parameters in 344.482 ms and wallet outputs
in 642.936 ms. Its `protocolMajorGuard` phase took 582.923 ms, an enclosing
measurement rather than an additional independent HTTP-call duration.

The scope receipt reports the creation preview's actual acquired scope; it does
not mix in earlier configuration scopes. These observations establish reporting
of provider evidence, not ledger verification, transaction submission, a fold,
or a successful lifecycle. Successful live inspect, insert, update and terminate
previews remain required before #389 can close.
