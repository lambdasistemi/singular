# Touch list: every file the coding slices may touch

This page lists each file or group of files the four slices change, whether it is written by hand
or regenerated, which shared surface it belongs to, and which other lane owns that surface and in
which order. A coder who needs a file not listed here, or finds another lane's change in a listed
one, stops and asks the ticket owner before continuing (merge queue rule five). The base is
`e7b55ac9`; every path below was re-checked against it on 13 October 2026. Slice numbers follow the
[plan](plan.md).

## Story

As the desk granting merge slots, I read which surfaces this ticket shares with which lanes, so
that I can order it behind the lanes it would collide with and tell every lane which of its files
this ticket regenerates.

## The shared surfaces and who else owns them

| Shared surface | Other live lanes and order |
|---|---|
| Validators and Lean (the model, its statements, corpora, register) | Strictly serial: 505 merged; this ticket next; then 495, 529, 506. No other lane may change `lean/` while this ticket is in flight. |
| Theorem register and statement digests | The same lanes; every restated statement moves a digest in `lean/theorem-debt.json` and `lean/m1-theorem-debt.json`. |
| Constitution (`.specify/memory/constitution.md`) | Main is at version 1.17.0, taken by the second change of the fold admission lane (the first, 1.16.0, is also main's). Version 1.18.0 is taken by this ticket. The next lane to amend rebases onto it and takes the next number. |
| Conformance corpus, harness and workflow rows | The pull requests that edited `conformance/conformance.cabal` and `conformance/test/Main.hs` (485) have merged and their changes are in the base. The rows lane for authentication and wire-format (draft pull request 384) now changes only its own task list. The trie refactor of epic 545 changes one function of the harness; see the section on shared files below. |
| Cabal files | `conformance/conformance.cabal` only if a new module is unavoidable; the plan prefers extending an existing module. No offchain or onchain cabal file is touched. |
| The command-line split (528) | Merged. This ticket touches no CLI module, and builds against the library's request and fold. |

## Files written by hand

| Path | Slices | Why |
|---|---|---|
| `lean/Singular/Model.lean` | 1, 2, 4 | Booked time and registry identity, evidence types, admissions, action engine |
| `lean/Singular/Lemmas.lean` | 1 | The window lemma over the request |
| `lean/Singular/Statements.lean` | 1, 2, 4 | The proved statements and the restated ones |
| `lean/Singular/Driver.lean` | 1, 2, 4 | Protocol version, scenario and batch witnesses, the mixed-batch question |
| `lean/Singular/M1.lean`, `lean/Singular/M1Driver.lean` | 2, 4 | Compatibility names and their restated statements; the driver file only renames what a changed signature forces |
| `lean/DriverMain.lean`, `lean/Main.lean`, `lean/M1Main.lean` | 1, 2, 4 | Corpus rows, protocol guard, settlement and holding guards |
| `conformance/lean/DriverTransport.lean` | 1, 2, 4 | Questions carrying evidence and booked metadata |
| `conformance/app/Conformance/Run/Live.hs` | 1, 2, 3 | Registry identity allocated while acting, booked time read from the datum, evidence built; mismatch evidence for a single rejection inside the windows, and the unmet row's divergences recorded instead of thrown |
| `conformance/app/Conformance/Run/CgRows.hs` | 2, 3 | The batch harness story re-based after both windows; the expectation of a recorded divergence |
| `conformance/lib/Conformance/Story/Live.hs` | 2, 3 | Story vocabulary for a rejection with evidence; the placements already exist |
| `conformance/lib/Conformance/Extent.hs` | 3 | The refusal-extent check accepts the protected difference only while the in-window row is published unmet (desk clearance, with controls) |
| `conformance/test/Conformance/Story/Usage.hs` | 3 | Derived counts and book phrases follow the rows (mechanical consumer fixes) |
| `conformance/lib/Conformance/Edge/Programs.hs`, `EarlyReject.hs` | 2, 3 | The lawful rejection rows; the in-window rows |
| `conformance/lib/Conformance/Book.hs`, `Receipt.hs`, `EvidencePage.hs` | 3 | Prose and the recorded divergence only if the ruling needs it; no row identifier changes |
| `conformance/rows.json`, `conformance/BOOK.md` | 3 | Row notes |
| `conformance/test/Conformance/Support/DriverTransport.hs`, `Programs.hs`, `Receipt.hs` | 1, 2, 3 | Tests of the above |
| `conformance/coverage/tests/test_inventory.py`, `test_leanscan.py` | 1, 2, 4 | Population counts |
| `.github/workflows/conformance.yml`, `.github/scripts/ci_generic_rows.sh` | 2, 3 | The assertions of the rows above |
| `docs/consumer-conformance.md`, `docs/conformance-evidence.md` | 3 | The consumer record and the history of ticket 320's early rejection, without editing the history |
| `specs/287-traced-refusal-reasons/extent.md` (and its speech companion) | 2, 3 | The committed table that classifies every live refusal; its row for the rejection-before-deadline requirement says the model gives a reject no admission, which stops being true; the extent check reads it |
| `.specify/memory/constitution.md` | 1, 2, 4 | Version 1.18.0 (1.16.0 and 1.17.0 are the fold lane's) and the translation rows |
| `tools/check_model.py` | 2, 4 | Reconciliation of the declared surface with the translation rows |
| `tools/check_m1_transport.py` | 2, 4 | The replay of the permanent contract's scenarios passes a rejection's evidence the way it passes a retraction's witness |
| `conformance/test/Conformance/Support/ObservedTx.hs` | 2 | Names the step record's new rejection field with no evidence, as the runner does for a fold |
| `README.md` (and its speech companion) | 2, 4 | The proved-declaration count the model check derives from the theorem manifests |
| `simulator/core.mjs`, `simulator/actions.mjs` | 1, 2 | Request metadata only; no rejection interface is claimed |
| `conformance/coverage/protected-rejection-restatement.md` (new) | 1, 2, 4 | The published restatement table: old and new identity of every changed statement |

## Files regenerated, never edited

| Path | Slices | Regenerated by |
|---|---|---|
| `lean/corpus.json`, `driver-corpus.json`, `m1-corpus.json`, `lifecycle-corpus.json`, `naming-corpus.json` | 1, 2, 4 | The model runners |
| `lean/theorem-debt.json`, `lean/m1-theorem-debt.json` and the naming, lifecycle and wire registers if a digest moves | 1, 2, 4 | The model check tool |
| `docs/theorems.md` and its speech and audio | 1, 2, 4 | The model check tool, the speech tool and the narration tool |
| `simulator/formal/*`, `simulator/corpus.json`, `identity.json`, `index.html`, `stories.json` | 1, 2, 4 | The simulator's build and identity commands |
| `applications/open-datum/corpus.json`, `ledgers.json` | 1, 2, 4 | The application's own check executable |
| `conformance/coverage/record/record.json`, `base-record.json` | 1, 2, 4 | The coverage gate tool, with the restatement table; the base record moves only by a reviewed rebase |
| `specs/494-protected-rejection-rule/**` speech companions | planning | The speech tool, run on this folder |

## Files this ticket must not touch

The pinned model revision file `conformance/model-revision` (moving it to the merge commit is a follow-up the release record names, because a commit cannot contain its own hash). Everything under `onchain/`, `offchain/`, `naming-onchain/`, `onchain-release/`, `release-review/`,
`nix/` and the root `flake.nix`; the state-directory, funding and fold-builder layers; every CLI
module; the open-datum and keri-stub applications (their Lean project, offchain and onchain trees and
the negative host), apart from regenerating the open-datum application's two committed generated
files named above; `specs/320-early-request-rejection/` and `specs/395-reject-lower-bound/`
(history); the branch `feat/protected-rejection` and pull request 508.

## Collision check, redone at the rebase

On 13 October 2026 the open pull requests and every unmerged branch and worktree of the repository
were searched for the paths above. Of the open pull requests only the pull request being superseded
(508) shares any; the others change the negative-host result cache (597), the release (574), the
specification pages of ticket 471 (516) and the task list of ticket 233 (384). Lanes that have no pull
request yet (495, 529, 506) are ordered by the queue, not by files; their branches share no path with
this list.

## Shared with live lanes

The release names two lanes working in parallel, the create funding lane (ticket 406) and epic 545
(command effects and state). Their changed files were listed from their branches and compared with this
page path by path, not by file name.

| Lane | Shared file | What this ticket changes there |
|---|---|---|
| Create funding (406, branch `fix/406-create-funding`) | none | It changes the create command and its builder, their tests and the Demo 1 journey script, all outside this list and on the list of files this ticket must not touch. |
| Epic 545, bookkeeping retention (543, branch `refactor/543-bookkeeping-retention`) | none | It changes the reconcile and recovery-evidence code, the deployment and Koios recorder and `flake.nix`, none of them here. |
| Epic 545, trie computations (542) | none any more | It merged before this base; its change to the harness is already in `conformance/app/Conformance/Run/Live.hs`. |

The release also names `Session.hs`, `Receipt.hs` and `Reconcile.hs` and the command-line evidence
collector. Those files are `offchain/cli/src/Singular/CLI/Session.hs`, `Receipt.hs` and `Reconcile.hs`,
the Koios recorder and the recovery evidence check; this list names a different `Receipt.hs`,
`conformance/lib/Conformance/Receipt.hs` (the suite's receipt vocabulary). No path is common.

Branches that share paths with this list but are parked or unmerged, not live, are named so that
whoever merges second knows to rebase and regenerate:

| Branch or worktree | Shared files | What this ticket changes there |
|---|---|---|
| Rows for authentication and wire-format (233, draft pull request 384, last commit 2 October) | `conformance/BOOK.md`, `conformance/rows.json`, `conformance/lib/Conformance/Book.hs`, `conformance/test/Main.hs`, `docs/conformance-evidence.md` | Slice three: row notes, book prose and the evidence page. The second to merge rebases. |
| Reference publication (471, branch `feat/471-publish-references`) and the inventory and evidence lanes of tickets 209 and 437 | `conformance/conformance.cabal`, the row programs and the book | The cabal file only if a new module is unavoidable. |

## Surfaces of ticket 532, named and owned by other children

Ticket 532 reports that a reject pays the request's approval to the folder's change instead of the
owner's refund. None of these files is touched by the four slices; they are listed so that no slice
edits them by accident and so that the owning child is named.

| Path | What is there | Owner |
|---|---|---|
| `offchain/lib/Singular/Registry/TxBuilder/Reject.hs`, `Internal/Lookup.hs` (the refund computation) | The reject builder pays each owner an ada-only output; the balancer sends the approval to change | 496 |
| `onchain/lib/registry/settlement.ak` (the refund check), `discharge.ak` in the same folder | The refund check reads lovelace only | 495 decides whether validators enforce the approval's destination |
| `conformance/test/Conformance/Support/Payments.hs` (the reject case), `RegistrationComparison.hs` (the retirement comparison of a returned approval), `conformance/lib/Conformance/Observe/Payments.hs` | The reject comparison sums lovelace only | 496, with the builder fix, for the reason in the plan |

## Slices five to ten: the economic model

Planned in the [economics plan](economics-plan.md); nothing here is committed yet. The paper is not part of these slices: it is written after them, from the finished
model, and has its own list. A writer who needs a file not listed, or finds another lane's change in one that is, stops and asks. Every new runnable file is an
obligation with a hosted job, a marked tool, or temporary.

| Path | Slices | Why |
|---|---|---|
| `lean/Singular/Model.lean`, `Statements.lean`, `Driver.lean`, `Lemmas.lean`, `Audit.lean`, `M1.lean`, `M1Driver.lean`, `lean/DriverMain.lean`, `lean/Main.lean`, `lean/M1Main.lean` | five to ten | Parameters, the transaction record, requests, rejection, exits, statements, corpus rows |
| `lean/Singular/Economics.lean` and `lean/Singular/Economics/**` (new), `lean/Singular/Statements/**`, `lean/Singular/Model/**` and `lean/Singular.lean` | five to ten | The economic definitions, imported by the root module; the statements and the kept variants are declared in `Statements.lean` so the existing axiom gate covers them |
| `tools/check_model.py` | five | The frozen source extent of the generic corpus lists the generic modules (`GENERIC_SOURCES`); the new module is added there, a mechanical consumer change, so that the corpus binds it. Nothing else of the checker changes |
| `conformance/lean/DriverTransport.lean`, `conformance/test/Conformance/Support/DriverTransport.hs`, `conformance/app/Conformance/Run/Live.hs` and its tests | five to ten, where a declared question changes | Questions carrying the new fields; no live row is added, because no validator or builder produces the new transactions |
| The generated copies of slices one to three (corpora, register, theorem page and its speech, simulator mirror, application corpus, coverage record, restatement table, constitution) | five to ten | As before; the constitution's 1.17.0 entry is extended by each slice for its own rows |
| `specs/494-protected-rejection-rule/**` | planning and the closing of each slice | Tasks stamped, rows added before dispatch |
| Slice five-b, the whole `lean/` tree and its readers: `lean/**`, `lean/Singular/Audit.lean`, `lean/check_insert_absent_mutants.py`, `lean/check_destination_row_mutants.py`, `tools/check_model.py`, `tools/check_application_model.py`, `applications/open-datum/lean/**`, `conformance/lean/**`, `conformance/coverage/**` (inventory, record, restatement table and tests), the conformance code that quotes a Lean path or name (`conformance/lib/Conformance/Story/Binding.hs`), `simulator/**`, `docs/theorems.md`, `docs/design.md`, `docs/LEAN-CLARITY.md`, `docs/simulation.md`, and the citations of declarations in `paper/economics/main.tex` | five-b | Splits, renames and the readers that follow them, by a repository-wide search for each old name and path. Spec pages under this ticket's directory are not edited by the writer |

Slices inserted on 15 October 2026 (the split of slice eight and the amendments after the rulings on the trie-ready tag and the tip). The files below are the ones each slice may touch beyond the table above; a writer who needs another stops and asks.

| Slice | Path | Why |
|---|---|---|
| eight-a | The fold model's declarations in `lean/Singular/Model.lean`, `Lemmas.lean`, `Statements.lean` and the child modules they move to (`lean/Singular/Model/`, `Lemmas/`, `Statements/`); the tools that read the model as a module set; the coverage inventory and its tests; the simulator mirror; the documents that quote a moved path | A move with no change of meaning; the corpora of scenarios and the transaction baseline stay byte-identical |
| seven-b | `lean/Singular/Model/Booking.lean`, `Model/Termination.lean`, `Economics/Booking.lean`, `Economics/Termination.lean`, `Economics/World.lean`, `Statements/Booking.lean`, `Statements/Termination.lean`, `lean/Main.lean` and `lean/Main/Economics.lean` (corpus rows) and the generated copies | The trie-ready names, the termination without an application tag, the tag names as commitments, the new control |
| seven-c | `lean/Singular/Model/Registry.lean` (the configuration and its codec), `Model.lean` and `Lemmas.lean` (the tip-cover predicate and lemma, the pin preservation), `Statements.lean` (the two transaction-row statements), `Economics/Booking.lean` and `Economics/Termination.lean` (the comments that name the old pin), `lean/Main.lean`, `lean/Main/Base.lean`, `lean/Main/Transactions.lean`, `lean/Main/Economics.lean` (the branch's own economic controls), `lean/M1Main.lean`, `lean/DriverMain/Fixtures.lean`, `lean/Singular/Naming.lean`, `applications/open-datum/lean/OpenDatumApplication/Driver.lean`, `lean/transaction-baseline.json` (the tip fields, the branch's own file) and the compatibility check in `tools/check_model.py` (an explicit, listed exception for the retired fields only), the simulator mirror, `conformance/test/Conformance/Support/Binding.hs` (it binds Lean statement conjuncts by their text), `conformance/lib/Conformance/Lean/Registration.hs` and `Retirement.hs` (they bind restated theorem digests directly: the digest strings only), `conformance/coverage/record/base-record.json` (the two restated identity strings only), `conformance/BOOK.md`, `conformance/rows.json` and `docs/` only where a row's published text must change | One tip number under the existing wire key; the consumers of a `lean/` change are run before the push |
| nine | `lean/Singular/Economics/Refunds.lean`, `Retraction.lean`, `Rejection.lean`, `World.lean`, `lean/Singular/Statements/Refunds.lean`, `lean/Singular/Lemmas/Refunds.lean` and its simulator mirror, proof-body repairs in slice eight's own modules (`Lemmas/EconomicRejection.lean`, `Statements/RejectionState.lean`, `RejectionProtection.lean`) with statement text unchanged, `lean/Main/Refunds.lean` and the economic control fixtures of slice eight (lawful refund outputs added), and the generated copies | The refund obligations, the economic retraction, the four statements |
| ten | `lean/Singular/Economics/Fold*.lean` and siblings, `lean/Singular/Lemmas/Fold*.lean`, `lean/Singular/Statements/Fold*.lean` and `TagSupply.lean` with their simulator mirrors, `lean/Main/` economic fold corpus, proof-body repairs (statement text unchanged) in the earlier slices' economic modules, `.specify/memory/constitution.md` (the 1.18.0 entry and the translation rows only) and the generated copies | The economic fold, its routing and world constructors, the six statements, the constitution rows |
| eleven | `lean/Singular/Economics/Retraction.lean` and the modules it needs, `lean/Singular/Statements/` by property with the `Lemmas/` proof cases and their simulator mirrors, `lean/Main/` economic corpus rows, `.specify/memory/constitution.md` (the retraction wording, on approval) and the generated copies | A retraction may spend the requester's ordinary outputs, which pay the ledger fee; the statements; the corpora, theorem register, theorem page and coverage record follow by regeneration |
| eight-c | `conformance/**` (the rows that publish as unmet, the row programs, the book, the coverage record entries), `.github/workflows/conformance.yml` for the tripwire's hosted job and `.github/scripts/ci_generic_rows.sh` for the exact debt sets, `conformance/app/Main.hs` (the running book renders declared unmet debt only), `docs/consumer-conformance.md`, `docs/conformance-evidence.md`, `docs/conformance-architecture.md` and `docs/singular-node.md` (prose only) | The live rows published as unmet by ruling, with a tripwire that turns red when the validators implement the ruled rule |

Not touched: the paper (`paper/`, `docs/economics-paper.md`, `nix/docs.nix`, `tools/check_site.py`, `tools/code_inventory.py`) until it is planned on its own; the root
`flake.nix` and `.github/workflows/ci.yml`; everything under `onchain/`, `offchain/`, the builders and the command line.
