# Recovering a registry command

As an operator creating a registry, booking a registration, updating a holding
or terminating its key, you need an interrupted transaction to keep its identity
so the next write can reconcile it without sending it twice. The retained
commands are described in [the registry command guide](registry-commands.md).

The former reader has replacement: none, issue 744. Recovery is performed by the
next write using its journal and the public chain.
A run signed from a vault can also be finished from its saved bundle with
[`continue`](continue-a-run.md), if it can still be finished.

## The commands that create a registry and register keys

As Carol, Alice or Bob running one of the commands of
[create a registry and register keys on the proved design](registry-commands.md),
you are interrupted in the same ways as above. For a run signed with a key file,
the next write that uses the same journal, from the same wallet and state
directory, looks for the interrupted transaction on the chain. It never sends that
transaction again. If the outcome is still uncertain, it stops. Once it is
settled, the new write goes ahead.

Running `create` again is a new creation: unless `--seed` names the first
creation's seed, it can make a second registry and cost a second fee. Look for the
first registry before you do, and to try the first creation again give `--seed`
with its seed; see
[when a command is interrupted](registry-commands.md#when-a-command-is-interrupted).

In such a run each transaction is journalled as `prepared` before it is sent,
under the step that names it: `publish-state-script`,
`publish-application-script` and `create` for open datum's first creation, then
`book`, `fold`, `update`, `terminate`, `reclaim` and `cleanup`. The journal also
records what the first output of the transaction must hold once it is on the
chain: a reference script for a publication, the state token for a creation and
for a fold, the approval token for a booking, the very output that was built for
an update and a termination, a payment to the refund address for a reclaim and a
cleanup. A creation is journalled under the application and the wallet, because
the name of the registry it makes is known only once its seed is chosen. The other
commands are journalled under the registry and the wallet. A run signed from a
vault journals its saved transactions as `waiting-for-signatures` instead, and
[`continue`](continue-a-run.md) finishes it if it can still be finished.

Before it builds anything, the next write that uses the same journal reads it
against the chain. The table shows what it does with an earlier transaction in each
case.

| what happened to the earlier transaction | what the next write does |
| --- | --- |
| the node took it and the answer was lost | asks the provider where that transaction is; on the chain with its scripts succeeded, records it once as confirmed and observed, names it under `reconciled` and goes on, whether or not its outputs have been spent since |
| the process was killed after the send | the same |
| it is on the chain and its scripts failed | records it as `rejected`: the collateral was taken and the work was not done; goes on |
| it is on the chain, its first output is spent and the provider holds no copy of it | stops, saying the provider cannot show whether its scripts succeeded: status 15, or status 14 when the journal already says the transaction was confirmed |
| it never reached the node | stops with status 15, names the transaction under `unresolved` with the case `unknown`, builds nothing, sends nothing, and leaves the journal as it was |

A transaction's scripts are shown to have succeeded by its first output being
unspent, since a transaction whose scripts failed creates only its collateral
return. When that output has been spent, the provider's copy of the transaction
says which it was.

A transaction the chain does not show cannot be told from one the network has not
yet delivered, so the next write keeps naming it and stops for as long as it may
still be included. Every transaction these commands build carries a validity
upper bound: a booking, a reclaim, a cleanup, a fold, an update, a termination
booking, a creation and each publication of a script. Once the tip has reached
that bound, two minutes have passed since it, an input the transaction spends is
still unspent and the transaction is still not on the chain, the next write
records it as `excluded`, names it under `excluded` in its receipt and goes on.
Waiting is the way out; the old journal is the record, and no other state
directory is needed.

If the provider does not show the transaction and nothing it would spend is
unspent, the write keeps stopping: what it would have spent was spent by
something else.

## What the checks show

The recovery controls run the commands of the proved design as separate
`open-datum` processes against one generated development node per partition;
`singular wallet create` makes the vault of the vault partitions. In the
`state-line`, `holding-update`, `holding-terminate` and `termination-fold`
partitions each command under test, signed with a key file, is interrupted three
ways: the node takes its transaction but the answer is lost, the process is killed
after sending, and the command prepares a transaction without sending it. The
`shared-publications` partition stops creations around the publication of the
shared scripts. The checks read the
process receipts, managed journals and saved signed bodies. The node's own
`devnet probe` confirms the outputs used to reach each holding.

The root flake declares the retained partitions. Discovery prints their
complete list for the workflow matrix; the census refuses empty discovery,
unknown parts, duplicate parts and missing parts. Each partition runs by key:

```sh
nix run --quiet .#cli-recovery-partitions
nix run --quiet .#cli-recovery-partition -- shared-publications
nix run --quiet .#cli-recovery-partition -- state-line
nix run --quiet .#cli-recovery-partition -- holding-update
nix run --quiet .#cli-recovery-partition -- holding-terminate
nix run --quiet .#cli-recovery-partition -- termination-fold
nix run --quiet .#cli-recovery-partition -- vault-dropped
nix run --quiet .#cli-recovery-partition -- vault-lost
```

| Partition | Commands exercised |
|---|---|
| Shared script publications | Later creations reuse the published scripts; a creation is cancelled before it publishes, killed after a publication, or gets no answer for its registry transaction |
| Registry creation and registration | Registry creation with `open-datum create`, registration booking, reclaim, registration fold and cleanup |
| Holding update | A registered holding is updated by its controller |
| Termination booking | The controller books a registered holding's permanent termination |
| Termination fold | A second wallet folds a booked termination from chain data |
| Dropped submission of a vault run | A creation signed from a vault loses its second transaction on the way, and `continue` finishes it |
| Lost answer of a vault run | A creation signed from a vault gets no answer for its second transaction, which the node took, and `continue` finishes it |

In the partitions signed with a key file, each interrupted transaction keeps
exactly one prepared identity and a saved body whose hash matches its journal
entry. A later write by the same wallet
observes an included transaction exactly once. While an unsent transaction
remains unresolved, the next write stops with that identity and case; its
journal does not move and it builds or sends nothing. No command automatically
resubmits the interrupted transaction.

The two vault partitions are the exception, by the person's own choice: the
creation stops, and [`continue`](continue-a-run.md) is run. Each runs on a node
with nothing published, so that the creation is three transactions. A forwarder
in front of the provider breaks the second submission and records, for every
submission it receives, a digest of the body and the transaction's id. That
record shows what reached the forwarder, not what the node took, so the node is
asked for the three outputs as well. The record is taken after each of the
three commands. The run's receipts, the signer's journal, the records and the
node's answers are then judged together:

- the first receipt, its bundle, the journal's waiting and landed lines,
  `continue` and its repeat name the same three transactions in the same order;
- the saved bundle file the receipt names is the one the runner found, is not
  empty, and has the bundle's hash, which is what `continue` was given;
- all three are waiting in the journal before the first has landed, and no
  line rejects one of them;
- the first run stops because the second's outcome is not known, `continue`
  and its repeat exit 0, and no journal line calls the bundle dead;
- each command's arrivals at the forwarder are exactly those expected: the
  dropped transaction arrives once more, as the same bytes; the one whose
  answer was lost does not arrive again; the repeat sends nothing;
- the node, asked for the three first outputs together, holds all three and
  has spent none; where the answer was lost, it showed the second before
  `continue` was run;
- each of the node's answers names its tip, a slot and a block hash, not before
  the blocks it must hold; where the answer was lost, the last tip is after the
  one before `continue`, and that one is before the third's block;
- the tips and the landed lines are of one chain: one block hash at a slot, one
  slot for a hash;
- the three are in blocks one after another, each later than the one before, as
  each is sent only once the one before has landed.

After those, a second wallet creates a registry from the scripts the run
published, signing with a key file: the forwarder gains exactly the one
transaction its receipt names, forwarded.

Which checks there must be is written apart from the judge: a check taken out
or a judge that stops half way fails the run. Before each partition, the judge
is run over files made to be wrong, and must refuse each on its own check.
Every partition retains its original receipts, journals and signed bodies
under their source-relative paths, with a manifest binding the candidate, run,
partition and file hashes. The workflow verifies those hashes and records from
both wallets before uploading each partition separately. The receipt guard
refuses more than 52428800 bytes and accepts that boundary.

The current line's history, rollback, two-request and cross-wallet recovery
scenarios have been retired with their old bootstrap. Their trie observations
are not evidence for the retained commands. The separate facade lifecycle
controls continue to exercise fatal failure, restart, cancellation and joined
cleanup on their generated node. These checks establish process interruption
and recovery over the exercised cases, not durability across a power loss.
