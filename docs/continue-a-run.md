# Finish a run that stopped

As Carol, you are creating a registry and signing from your vault. The connection
drops after the first transaction, and the command stops. You run `continue` with
the hash it named. It shows you what is still to be sent and what that costs,
sends exactly that, and tells you the registry is complete. Nothing is built a
second time, and a transaction already on the chain is not paid for again.

A command that signs from a vault builds every transaction of its run and saves
them together, unsigned, before it sends the first one. That saved file is the
bundle, and its hash names the run. `continue` works from the bundle, the journal
beside it and the public chain.

```mermaid
flowchart TB
    stop[A vault run stopped] -->|names the hash| go[continue reads the saved<br/>bundle and journal]
    go -->|asks the chain| look{Where is each<br/>transaction?}
    look -->|none missing| last{Last look: all there,<br/>scripts successful,<br/>journal written?}
    look -->|some missing| can{Can every missing one<br/>still go through?}
    can -->|no| report[Report why it stops]
    can -->|yes| list[Show the list and fees]
    list -->|one at a time| send[Sign, send, wait<br/>until the chain shows it]
    send -->|look again| look
    last -->|yes| done[Report success]
    last -->|no| report
```

## When to use it

Use `continue` when a command that signed from a vault stopped after it saved its
bundle. On a terminal, without a trace option, the stopped command says so and
gives the line to run:

```text
To check what the chain still lacks of this saved run and send it if it can still go through, use the vault that signed it (add --vault-identity if you chose one).
Put your own value where there are < >:
  singular registry continue <bundle hash> --signing-key-vault <vault> --koios-url 'https://preprod.koios.rest/api/v1' --network-magic 1 --state-dir '/home/carol/reg'
```

The commands of `open-datum` say `open-datum continue`. Put your vault file in
place of `<vault>`. When the provider's address has a part that is never shown,
such as a password or a key, the line has `<address>` there, and you put your own
address in. A file or folder name that cannot be written as one word is left for
you in the same way. Use the line on the machine that ran the command, because the
bundle and its journal are in its state folder; if you gave that folder as a
relative path, use it from the same directory.

Without that line, take the hash from the stopped command's receipt, where it is
`bundle.hash`. The line is not printed when:

- nothing was saved, because the command stopped while it was still building;
- the run was signed elsewhere, from an exported bundle;
- the run signed with a key file;
- the run's journal already records that the bundle cannot go on.

Release 4.0.0 never prints the line. Take the hash of a vault run it left stopped from
`bundle.hash` in its receipt: on a terminal it prints the receipt's path if it saved
the file, and with standard output redirected the receipt is what it printed. Give
`continue` the same `--state-dir`, provider and network as that command.

## The list it shows

Before the first signature, on a terminal and without a trace option, `continue`
prints the whole run and marks what it will send. The figures here are made up.

```text
bundle <bundle hash>, "registry create"
1/3 publish-scripts <id>: on the chain, not sent again
2/3 publish-scripts <id>: will be sent, fee 0.410000 ADA
3/3 create <id>: will be sent, fee 0.520000 ADA
to pay now: 0.930000 ADA in fees
4.100000 ADA leaves your wallet if every transaction succeeds (held by scripts, deposits, or paid to others)
the first of these to expire can land until 14:05 UTC (38 minutes after the tip)
```

It does not ask you to confirm. Each transaction is only valid for a limited
time, fixed when the run was built, and the last line says until when the first
of them can land. The minutes are counted from the chain's tip, not from your
clock. When a time cannot be read it says so and gives the slot.

The list says what will be sent, not that all of it will get through in time.

The list is what was missing when `continue` looked. It looks again before each
send, so a transaction that has landed meanwhile is not sent; one that lands
between that look and the hand-over is handed over once more. A transaction
counts as done only when the chain shows it with successful scripts. `continue`
reports success after one more look at all of them, also when it found the whole
run already on the chain.

## When it stops

Every stop says why. `continue` looks at the chain before it sends anything, so
running it again does not pay twice for a transaction.

| what it says | exit status | what to do |
|---|---|---|
| a transaction's time has not begun; run the same command again later | 15 | wait until the time it names, then run the same command |
| no answer for a transaction: it may have been taken | 15 | run the same command; it looks first |
| a transaction was accepted and is not confirmed | 12 or 15 | wait, then run the same command; it looks first |
| nothing is known: a read was not answered | 12 | run the same command when the provider answers |
| the journal could not be written | 15, or 11 beside a ledger refusal | fix the disk or the folder, then run the same command |
| signing failed | 10 or 15 | run the same command; if it fails again, check the vault |
| another run holds this folder | 16 | wait for the other command to end |
| the ledger refused a transaction, with the ledger's answer | 11 | read the answer; if its cause can pass, run the same command, else the run cannot go on |
| a transaction seen done is gone from the chain | 15 | run the same command; it looks again |
| the chain shows no script result for a transaction | 15 | run the same command later; nothing more is sent while none is shown |
| the provider serves another network | 10 or 15 | correct the provider's address or the network number |
| an input a transaction needs is not unspent | 15 | the run cannot go on; see below |
| a transaction's time ends before its turn can come | 15 | the run cannot go on; see below |
| the scripts failed on the chain | 15 | the run cannot go on; see below |
| a transaction's time is over, or the run can no longer be finished | 10 or 15 | the run cannot go on; see below |

The message about an accepted transaction says what was last read: that its place
on the chain could not be read, that it was seen and could not be read again, that
its script result could not be read, that it was not there while another read went
unanswered, or that it has not been seen.

It also refuses, with status 10 and nothing sent, when the hash is not the whole
64 characters, when this wallet has no bundle of that hash on this network, and
when the saved record was changed or does not fit the run. With no vault found at
all, neither on the command line nor configured, it is refused with status 2.

A vault that is configured, by the variable `CWT_SIGNING_KEY_VAULT` or by
`signing-key-vault` in the wallet configuration file, signs and sends without
`--signing-key-vault` on the line. You may not expect that: a run with no vault
flag can still sign and pay.

### When the run cannot go on

Nothing more is sent for a run that cannot be finished. In this order:

1. wait until the chain has passed the last window of the missing transactions,
   so that nothing of the old run can still land;
2. then look on the chain whether the work is already done, perhaps by another
   run;
3. only if it is not, run the original command again. It builds anew, costs new
   fees, and says its cost before it sends. For a creation, read
   [running a creation again](#running-a-creation-again) first.

Where to find the last window's end: in the receipt of the stopped first command,
under `bundle.transactions[].deadline`, a slot for each transaction. When a
missing transaction's time is over, the report `continue` prints on a terminal
may also give the end, as the slot with its day and time.

### Running a creation again

A creation run again without the first seed can make a second registry and cost
a second fee.
[When a command is interrupted](registry-commands.md#when-a-command-is-interrupted)
says why, and what a refusal of the seed does not show.

- **The registry is there.** Stop: there is nothing to create.
- **It is not there, or you cannot tell.** Give the first seed with `--seed`, and
  no other. `continue` names it on a plain terminal when it advises running the
  command again and the saved run holds one seed; it is also `expected.seed` in
  the receipt of the original `create`. If the saved run holds more than one
  possible seed and you have no such receipt, do not create again.
- **The program refuses that seed.** That alone says nothing. Look again later,
  for the registry and for the transaction that made the seed.

Creating without the first seed makes a new registry, with a new name and new
fees. Do it only when nothing of the old run can still land and you have
established that no registry was made, by this run or by a later attempt with
that seed. The first seed can be gone for good when:

- the transaction that makes it never landed;
- the creation is on the chain with failed scripts, as `continue` then says, and
  took the seed as its collateral;
- another transaction of your wallet spent it and made no registry.

If you are not sure, stop.

## What it does not do

- It builds nothing new. It sends the saved transactions or nothing.
- It does not remake the result fields and files of the first command. The
  receipt says so, under `continued`.
- It does not finish a run that signed with a key file. Those commands send one
  transaction at a time; see
  [when a command is interrupted](registry-commands.md#when-a-command-is-interrupted).
- It is not made for a run that was exported to be signed elsewhere, and does not
  check for one: with a vault that holds the run's payment key it signs the same
  saved transactions. To finish such a run as intended, see
  [submitting a signed bundle](singular-node.md#submitting-a-signed-bundle).

## The settings

```sh
singular registry continue <bundle hash> \
    --signing-key-vault alice.vault \
    --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
    --state-dir ./reg
```

The vault must hold the payment key of the run, and the network must be the
run's. Give the same `--state-dir` as the stopped command, or leave it out if you
left it out then. `--confirm-timeout SECONDS` says how long each send may take to
be seen; the default is 600. On a terminal the command prints a short summary and,
if the receipt was written to a file, its path; with standard output redirected it
prints the receipt as JSON. The `--help` of `singular registry continue` lists
every setting.
