# Public preprod read-only smoke, 10 December 2026, receipts that carry the session evidence

As an operator running `registry inspect` or the staged form of `create`, `insert`, `update` or `terminate`, I
read in the command's receipt the session it used (its binding, `Unbound`) and each fact it observed with its
verdict (`Unverified`), so I know which chain facts the command relied on and that none was verified.

This run repeats the five read-only commands of the run further down, at commit `126ed263f3730298b068e5004b01dba74a4460e4`,
the revision of this change before the branch was merged with main. It reads the same public preprod Koios
(`https://preprod.koios.rest/api/v1`), the same version 1.0.0 demonstration registry and the same blueprint
(SHA-256 `70633945a082f16be144ea25a60788710165b569f890c18d047880386908b694`), with the same guards: no node
socket, no signing key, no vault, no token file, public addresses only, fresh empty state directories, and every
command run with an empty environment but `PATH` and `HOME`. Nothing was signed, finished or submitted: no narrated
run and no phase log names a submission (`grep -ci submit` is 0 on each of the ten files). The executables were built
from that commit with `cd offchain && nix build .#singular` and
`cd applications/open-datum/offchain && nix build .#open-datum`. The commands, their exit statuses and their wall
times are in [results.json](evidence/20261210-session-evidence/results.json); every retained file is bound by SHA-256
in [manifest.json](evidence/20261210-session-evidence/manifest.json). The absolute locations of the scratch directory,
the executables and the blueprint were replaced by the names `$SCRATCH`, `singular`, `open-datum` and `$BLUEPRINT`;
the receipts are compressed.

## What the receipts now say

| Command | Outcome, earlier run and now | Wall time, earlier / now | Receipt size, earlier / now | Sessions | Facts | `Unverified` | `Refused` | Raw exchanges in full / by status and size |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `registry inspect`, key `alice` | `terminal`, exit 0, both | 4484 / 5276 ms | 1100 B / 1.2 MB | 1 | 7 | 7 | 0 | 14 / 0 |
| staged create, Carol's address | `waiting-for-signatures`, exit 19, both | 16991 / 21464 ms | 3650 B / 9.4 MB | 5 | 40 | 40 | 0 | 52 / 0 |
| staged insert, key `smoke-389`, Bob's address, deposit 3000000 | `waiting-for-signatures`, exit 19, both | 16459 / 21959 ms | 2104 B / 6.4 MB | 4 | 48 | 48 | 0 | 62 / 0 |
| staged update, Alice's address, her demonstration holding | refused: the holding is not on the chain, exit 10, both | 2656 / 2720 ms | 177 B / 196 KB | 3 | 7 | 5 | 2 | 6 / 4 |
| staged terminate, the same holding | refused: the holding is not on the chain, exit 10, both | 2800 / 3518 ms | 180 B / 196 KB | 3 | 7 | 5 | 2 | 6 / 4 |

Outcomes and exit statuses are the earlier run's, and the phase logs have its line counts (86, 95, 21, 21, 17). Every
receipt now carries `sessionEvidence` as an added field; no earlier field was removed. Every session is `Unbound`, on
network 1; every fact is `Unverified` with the reason `NoVerifierConfigured` and no witness, except the two refused reads
of the holding in update and terminate, which are `Refused` facts naming `MissingOutput`.

A receipt keeps, for each session, the exchanges the provider made. The bytes of an answer are in the receipt when the
read that made it ended with a value. The four exchanges of the read that refused the holding, in update and in
terminate, are kept by status and size alone, and so would be the exchange of any answer the client refused whatever its
status: what a refused answer or a failed file held is not evidence of a read.

Twelve checks per case, sixty in all, pass ([checks.tsv](evidence/20261210-session-evidence/check/checks.tsv)). Each
compares the receipt with what the provider emitted while the command ran, its narrated trace and its phase log, and not
with the receipt itself: every session in the receipt is one the provider opened, with the binding the trace names; the
trace and the phase log saw the same sessions; every read the provider traced has a fact; every failure it traced has a
`Refused` fact whose first word is the traced constructor; the raw exchanges of a session in the receipt are exactly the
exchanges the trace names; a session without evidence made no network exchange; the receipt carries the `sessionEvidence` field itself, an array when the trace opened a session and literally JSON `null` when it opened none. The checks can fail: nine edits of
copies of real receipts (a session id rewritten consistently, a refusal flipped to `Unverified`, a refusal's
constructor changed, a fact dropped, a raw exchange dropped, a binding changed, a network changed, the evidence removed,
a verdict invented) are each rejected with a named check, and an untouched copy passes
([tamper-controls.tsv](evidence/20261210-session-evidence/check/tamper-controls.tsv)). The number nine is
counted by `check/replay.sh` from that table: the untouched copy is left out, and an edit counts only where the verifier
rejects it. The folder replays offline, from the files it holds: `check/replay.sh evidence/20261210-session-evidence`
unpacks the receipts, runs the verifier and every edit of `check/controls.def`, and compares the two tables with the ones
kept (60 of 60 checks, 9 of 9 edits rejected, tables identical).

The receipts, the narrated runs and the phase logs of the five commands are in
[evidence/20261210-session-evidence](evidence/20261210-session-evidence/manifest.json); the verifier and its program
are beside them (`check/check-smoke.sh`, `check/check-smoke.jq`).

## What this run does not show

- The evidence is large: 0.2 to 9.4 MB per receipt, up from a few hundred bytes to a few kilobytes, because each session's
  raw sources carry the bodies of the answers it read.
- The last session of create and of insert, the one opened after the transaction is staged, is not in the evidence: it
  reads one output of the staged transaction itself and makes no network exchange, so it recorded no fact. A reader sees
  five sessions of evidence where the narrated run of create opened six, and four where the run of insert opened five.
- `registry inspect` traces no provider-level read, because its reads go through the capabilities directly; its facts
  are checked against its raw exchanges only.
- A builder reads through the capabilities directly in places, so a session can hold facts the provider's trace does not list
  as reads: the check is that every traced read has a fact, not that the two are equal.
- No live holding exists in the demonstration registry, so update and terminate still end in refusals: a bundle for
  either from a real holding is unobserved.
- One live run per case at one chain state; the wall times include a cold connection and are not benchmarks.

---

# The same five commands at the merged head, 10 December 2026

The branch was then merged with main, and the five commands were run again, unchanged, on the same registry, at commit
`f2e06ada60306df5567c772f41a3c402939e0e7e`. They no longer behave as above, and the cause is main's change, not the
receipts': this table states what changed, with no claim that the two runs are equivalent. The files are in
[evidence/20261210-merged-head](evidence/20261210-merged-head/manifest.json), with each command as run, its exit status
and its wall time in [results.json](evidence/20261210-merged-head/results.json).

| Command | Outcome before the merge | Outcome at the merged head | Wall time | Receipt size | Sessions | Facts | `sessionEvidence` | Checks passed |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `registry inspect`, key `alice` | `terminal`, exit 0 | `unavailable` at the read `locator`, exit 1 | 934 ms | 27 KB | 1 | 3 | an array of one session | 12 of 12 |
| staged create | `waiting-for-signatures`, exit 19 | refused, exit 10: "create stopped after staging 2 unsigned transaction(s), before its bundle was written: none was signed, sent or confirmed, and no bundle file was written" | 27109 ms | 10.4 MB | 8 | 100 | an array of eight sessions | 11 of 12 |
| staged insert | `waiting-for-signatures`, exit 19 | refused at once, exit 10: `state-token-foreign-release` | 60 ms | 412 B | 0 | 0 | `null` | 12 of 12 |
| staged update | refused: holding not on the chain | the same refusal as insert, exit 10 | 67 ms | 412 B | 0 | 0 | `null` | 12 of 12 |
| staged terminate | refused: holding not on the chain | the same refusal as insert, exit 10 | 59 ms | 415 B | 0 | 0 | `null` | 12 of 12 |

What changed on this registry:

- The release table now names another state script (`503f97525d523cffcca969d2f3913471050c72c74d03610633d22a6f`) than the
  registry's (`499291dbc77fb84b590e4f2d728788aa06191627a2c5c95b6bc4d679`), so insert, update and terminate refuse
  with `state-token-foreign-release` before they open a session. A refusal that comes before any session carries the
  field `sessionEvidence` as `null`: the receipt of such a refusal says that no session was opened, and no provider read
  is left to show. (A first run at the merge, at `14190d13d3892b17d85bfb9dcaa93ccbde3d2f6c`, showed these three receipts
  without the field; the commands now write it, and the receipts here are those of this run as emitted.)
- The reader reads the registry's locator and configuration between the active token and the state. The demonstration
  registry predates them, so `registry inspect` answers `unavailable` at the read `locator`, after three facts.
- The staged create refuses and writes no bundle, after eight sessions of evidence and a hundred facts.
- One check does not pass ([checks.tsv](evidence/20261210-merged-head/check/checks.tsv)): in create,
  `every-read-the-provider-traced-has-a-fact` fails with 115 traced provider reads and 100 facts. Three sessions that
  only read an output of a staged transaction (one read each, as in the run above) record no fact, and three sessions
  record four fewer facts than they traced reads; which reads those are was not established.

The checks of this run are the verifier above, which requires the receipt to carry the `sessionEvidence` field itself and,
where the trace opened no session, to hold literally JSON `null`: an absent field is refused, and so is any other value,
`false` or an empty list included. (A verifier that read the field with a default turned `false` into `null` and accepted
that edit; the check now reads the field as the receipt holds it.) Seven edits of copies of these receipts are each
rejected with a named check: the field removed from the refusals of insert, update and terminate, the `null` changed to
`false`, the `null` changed to an empty list, evidence invented for a session never opened, and the evidence removed from
the inspect document; an untouched copy passes. The `null` changed to `false` is rejected for its value ("the field must
be JSON null; it is of type boolean: false") and the removed field for its absence ("the receipt lacks the
sessionEvidence field"), as [tamper-controls.tsv](evidence/20261210-merged-head/check/tamper-controls.tsv) shows beside
each rejection. The number seven is counted by `check/replay.sh` from that table, by the rule above, and the folder replays
offline the same way (59 of 60 checks, 7 of 7 edits rejected, tables identical).

As a limit: no registry compatible with the merged head exists on preprod, and one cannot be created under this
ticket's read-only fence, so the receipts are shown at the merged head only on the refusal paths and on create.

---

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

## Where the session facts were recorded at the revision of this run

The issue asks that receipts report each fact `Unverified` and each session `Unbound`. At the revision of this run no receipt of
these commands carried a session fact with a verdict; the binding was recorded, the verdict was not. The runs at the top of
this page repeat the same commands at the revision whose receipts do carry them.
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
- No receipt of these commands carried a session fact with a verdict at this revision, as the previous section shows: the
  session binding was in the narrated runs and the phase logs only. The earlier record's create preview receipt did carry session evidence.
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
