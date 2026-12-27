# Finish a run that stopped

As Carol, you are creating a registry and signing from your vault. The connection
drops after the first transaction, and the command stops. You run `continue` with
the hash it named. It shows you what is still to be sent and what that costs,
sends exactly that, and tells you the registry is complete. Nothing is built a
second time and nothing is paid a second time.

A command that signs from a vault builds every transaction of its run and saves
them together, unsigned, before it sends the first one. That saved file is the
bundle, and its hash names the run. `continue` works from the bundle, the journal
beside it and the public chain.

```mermaid
flowchart TB
    stop[A vault run stopped] -->|names the hash| go[continue reads the saved<br/>bundle and journal]
    go -->|asks the chain| look{Where is each<br/>transaction?}
    look -->|all on the chain| done[Report success]
    look -->|some missing| can{Can every missing one<br/>still go through?}
    can -->|no| report[Report what landed<br/>and why it stops]
    can -->|yes| list[Show the list and fees]
    list -->|one at a time| send[Sign, send, wait<br/>until the chain shows it]
    send -->|look again| look
```

## When to use it

Use `continue` when a command that signed from a vault stopped after it saved its
bundle. On a terminal the stopped command says so and gives the line to run:

```text
To send what the chain still lacks of this saved run, with the vault that signed it (add --vault-identity if you chose one):
  singular registry continue <bundle hash> --signing-key-vault <vault> --koios-url 'https://preprod.koios.rest/api/v1' --network-magic 1 --state-dir '/home/carol/reg'
```

The commands of `open-datum` say `open-datum continue`. Put your vault file in
place of `<vault>`; the rest is filled in from the run that stopped. Use it on the
machine that ran the command, because the bundle and its journal are in that
state folder.

You will not see that line when `continue` cannot help:

- nothing was saved, because the command stopped while it was still building;
- the run was signed elsewhere, from an exported bundle;
- the run signed with a key file;
- the run's journal already records that the bundle cannot go on.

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

It does not ask you to confirm. The last line says how long you have: each
transaction is only valid for a limited time, fixed when the run was built. When
a time cannot be read it says so and gives the slot.

It looks at the chain again before each send, so a transaction that lands in the
meantime is not sent. A transaction counts as done only when the chain shows it
with successful scripts. When the last one is done, `continue` reports success. It
makes the same report when it finds the whole run already on the chain.

## When it stops

Every stop says why. Running `continue` again is safe after any of them: it looks
at the chain before it sends anything.

| what it says | exit status | what to do |
|---|---|---|
| a transaction's time has not begun; run the same command again later | 15 | wait until the time it names, then run the same command |
| no answer for a transaction: it may have been taken | 15 | run the same command; it looks for it first |
| accepted, not seen on the chain yet | 15 | give it some minutes, then run the same command |
| accepted, and its window closed: it is not known whether it landed | 15 | run the same command; it finds out |
| accepted, and a read failed | 12 | run the same command when the provider answers |
| nothing is known: a read was not answered | 12 | run the same command when the provider answers |
| the journal could not be written | 15 | free disk space or fix the folder's permissions, then run the same command |
| another run holds this folder | 16 | wait for the other command to end |
| the ledger refused a transaction, with the ledger's answer | 11 | read the answer; if its cause can pass, run the same command, else the run cannot go on |
| a transaction is gone from the chain | 15 | the chain went back; run the same command, which looks again |
| the chain shows no script result for a transaction | 15 | run the same command later; nothing more is sent while none is shown |
| the provider serves another network | 10 or 15 | correct the provider's address or the network number |
| an input a transaction needs is not unspent | 15 | the run cannot go on; see below |
| the scripts failed on the chain | 15 | the run cannot go on; see below |
| the time of a transaction is over, or the run can no longer be finished | 10 or 15 | the run cannot go on; see below |

When a read fails after a send, the message says which of three things is known:
the transaction's place on the chain could not be read, so it may still land; it
was seen on the chain and its place could not be read again; or it is on the
chain and its script result could not be read.

It also refuses, with status 10 and nothing sent, when the hash is not the whole
64 characters, when this wallet has no bundle of that hash on this network, when
the saved record was changed or does not fit the run, and when you give no signing
vault.

### When the run cannot go on

A run that cannot be finished is reported and left as it is. When the time of a
transaction still missing is over, the report lists what is on the chain with the
fees paid, what is not, and until when a missing one can still land.

Before you pay for a new run:

1. look on the chain whether another run has already done the work;
2. wait past the time the report gives, so that nothing of the old run can still
   land;
3. run the original command again. It builds anew and says its own cost before it
   sends.

## What it does not do

- It builds nothing new. It sends the saved transactions or nothing.
- It does not remake the result fields and files of the first command. The
  receipt says so, under `continued`.
- It does not finish a run that signed with a key file. Those commands send one
  transaction at a time; see
  [when a command is interrupted](registry-commands.md#when-a-command-is-interrupted).
- It does not finish a run that was signed elsewhere. Submit that bundle with its
  witnesses, as in
  [submitting a signed bundle](singular-node.md#submitting-a-signed-bundle).
- It may hand the same signed transaction to the provider a second time. It is
  the same transaction, so it is not paid twice.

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
be seen; the default is 600. On a terminal the command prints a short summary and
the path of the receipt; with standard output redirected it prints the receipt as
JSON. `singular registry continue --help` lists every setting.
