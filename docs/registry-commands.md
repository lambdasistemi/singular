# Create a registry and manage its keys on the proved design

As Carol, you create a registry for an application with one command and read
its address and its state token from the receipt. As Alice, you book the
registration of a key with its payload and a deposit, and the receipt names the
pending registration the booking made. As Bob, you fold the registrations you
name into the registry from the chain alone, and keep what each of them holds
above its deposit. As Alice again, when nobody folds your registration you take
it back inside its reclaim window, and when that window has passed anyone can
clean it up and your deposit goes back to the refund address you chose. When a
command is interrupted, the next write that uses the same journal, from the same
wallet and state directory, settles what it left or stops on it, and never sends
the interrupted transaction again; only [`continue`](continue-a-run.md) can hand
over a saved transaction of a run signed from a vault again, when the chain still
does not show it. Running `create` again without the first creation's seed can
[make a second registry](#when-a-command-is-interrupted).

```mermaid
stateDiagram-v2
    [*] --> Pending: insert
    Pending --> Folded: fold before deadline
    Folded --> [*]
```

```mermaid
stateDiagram-v2
    Pending --> TakenBack: reclaim inside window
    TakenBack --> [*]
```

```mermaid
stateDiagram-v2
    Pending --> CleanedUp: cleanup after window
    CleanedUp --> [*]
```

The first three diagrams show the exits of one registration. A booking makes it
pending. Until its processing deadline only a fold can spend it. After the
deadline, and until the reclaim window ends, only the refund address can take it
back. After the window anyone can clean it up.

This page describes ten commands: `singular registry create`,
`open-datum create`, `open-datum fold`,
`open-datum insert`, `open-datum reclaim` and
`open-datum cleanup`, `open-datum update` and
`open-datum terminate`, `singular registry inspect` and `open-datum inspect`. Every flag they take is listed with its
description and its default in [the settings table](singular-node.md#the-settings-you-give),
and each command prints the same information with `--help`.

## Create a registry

As Carol, you spend one output of your wallet to make a registry, and the output
you spend fixes the registry's identity.

```mermaid
%%{init: {'sequence': {'actorMargin': 5, 'width': 80, 'diagramMarginX': 10}}}%%
sequenceDiagram
    participant Carol
    participant Command as Create
    participant Chain
    Carol->>Command: signer<br/>blueprint<br/>provider
    Command->>Chain: wallet and<br/>live scripts
    loop missing scripts
        Command->>Chain: publish one<br/>script
        Chain-->>Command: confirmed<br/>read back
    end
    Command->>Chain: create from<br/>the seed
    Chain-->>Command: state token<br/>on the first<br/>output
    Command-->>Carol: receipt<br/>token<br/>address
```

The creation diagram shows what the command does. The command reads your wallet
and looks for live reference copies of the validators. The first registry of an
application publishes each in its own transaction, state first, and waits for
both before it creates the registry. If you stop between publications, a rerun
finds the live copy and publishes only the missing script. A later registry
finds both live copies and sends one transaction. The
registry's state token appears on the first output of the creation, and the
command reads it back before it prints the receipt.

```sh
open-datum create --blueprint plutus.json \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
  --signing-key-vault alice.vault
```

`open-datum create` makes a registry of open datum. Five parameters are
fixed here for the life of the registry: the processing time and the reclaim
time of a booked registration (`--process-time` and `--reclaim-time`), the
widest validity interval a booking may declare (`--booking-width`), and the
registration cost and the minimum tip (`--registration-cost` and
`--minimum-tip`), which the registry carries and nothing enforces.

```sh
singular registry create --blueprint plutus.json \
  --application-policy "$policy" \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
  --signing-key-vault alice.vault
```

A registry is created by an application. The state validator takes no parameter and
refuses a creation that does not mint the application's configuration token, which
only the application's own program adds to the transaction. The `singular` of the
registry package alone composes no application, so `singular registry create`
refuses before it publishes or sends anything and names the application's command;
`open-datum create` is that command for open datum and takes the same arguments.
The command publishes the state validator when no live copy of it exists, and
creates the registry whose state token that validator guards.

The seed is your wallet's largest ada-only output, chosen when the registry is
built and after the validators have been published when they had to be, so the
publication cannot have spent it. `--seed` names another output of your wallet.
The wallet funds the transactions and keeps their change. The builders choose
the funding, so these commands refuse `--fund-input`, `--max-outlay` and
`--preview` by name rather than ignore them.

The receipt names the registry's address and fingerprint, its state token, the
seed, the output that now holds the state, the registry's root, the policy of
the application, each validator with the output that carries its reference
script and whether this command published it, and every transaction the command
sent with what became of it.

## Book a registration

As Alice, you book a key with its payload and a deposit under a registry you name
by its address, and the registry's configuration decides the deadlines.

```sh
open-datum insert --blueprint plutus.json \
  --registry "$registry" --key my-key --payload payload.json \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
  --signing-key-vault alice.vault
```

The booking puts a pending registration at the request address of open datum.
It holds the deposit (2 000 000 lovelace unless `--deposit` says more; a deposit
below the minimum ADA of the output that will hold the key's token with its payload
is refused, naming that minimum), the tip for whoever folds it (`--tip`, nothing by default), and its approval, the token
that a fold, a reclaim or a cleanup consumes. The payload is the file
`--payload` names, read in the form `--payload-schema` gives, plain JSON unless
you say otherwise; [store ordinary JSON as a key's payload](payload-json.md) gives
the rules. `--refund-address` says where a reclaim or a cleanup returns the
value, an address of the network, and it is your own address when you do not say.
[Which addresses the commands take](singular-node.md#which-addresses-the-commands-take) lists them.

The receipt names the pending registration, its approval, the key, the deposit,
the tip, the refund address and the three times that matter: when it was booked,
its processing deadline, and the end of its reclaim window. Whoever folds it, or
you taking it back, can name the pending registration with `--pending`. A folder
can also discover it from public approvals.

Before it builds the booking the command reads the key's state in the registry,
at the tip the booking is built at. A key the registry already holds as
registered, with or without a termination booked, is refused with
`the key my-key is already registered`, and a terminated key with
`the key my-key is already registered and was terminated`. The refusal comes
before you are asked to sign: nothing is signed, submitted or staged, no fee is
paid, and the same holds for a bundle written for an external signer. It is the
client's policy and not a rule of the model, so a key whose state cannot be read
is booked as before and the fold remains the authority. Two bookings of one
unknown key are both accepted; the fold takes one and skips the other.

## Fold registrations and terminations into the registry

As Bob, give the registry and your wallet to discover its pending registrations
and terminations from public approvals. You need nothing from anyone who booked
them. The command orders requests by your take, greatest first, breaking ties by
output reference. It skips requests that cannot individually fold in the
observed state, then builds the greatest fitting prefix of the foldable rest.
Use `--limit` to cap the number of automatically selected requests.

```sh
open-datum fold --blueprint plutus.json \
  --registry "$registry" --limit 20 \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
  --signing-key-vault bob.vault
```

This is the path of a successful discovered batch. A holder of an approval that
the application does not accept as a request is kept in the accounting as
skipped, with its reference and reason. The registry's configuration output
holds an approval too, but it is not a request: it is neither folded nor
listed. A recognized request is also skipped when its key is already registered (usually
because the request was booked before the key was registered), its termination
key is not active, its deposit is below the minimum
the holding must keep, or its processing window has closed. The first
individually foldable request for a key in take order keeps that key; later
foldable requests for it are skipped as duplicates. An unfoldable earlier
request never reserves the key. Every request is folded, skipped with a reason,
or left as a foldable request beyond the selected prefix.

```mermaid
flowchart TB
    A[Public approvals] -->|classify holders| B[Requests and skips]
    B -->|order requests| C[Greatest take first]
    C -->|skip unfoldable| D[First foldable per key]
    D -->|try prefixes| E[Greatest fitting batch]
    E -->|build transaction| F[Folded, skipped, left]
    classDef chain fill:transparent,stroke:#3b82f6,stroke-width:2px
    classDef selection fill:transparent,stroke:#22c55e,stroke-width:2px
    classDef receipt fill:transparent,stroke:#a855f7,stroke-width:2px
    class A chain
    class B,C,D,E selection
    class F receipt
```

Transaction bytes include all required signing witnesses. Only transaction
size, memory or steps exceeding the observed network limit permits trying a
shorter prefix. A failed public read, registry replay or other transaction
construction failure stops the fold with its own reason; it never becomes an
empty or shorter discovered answer.

Each registration burns its approval and receives its committed holding, active
token and deposit. Its held value above that deposit is yours. A termination
burns its approval and active token and pays its whole held value to you. Your
wallet pays the transaction fee. Both kinds can share one batch with distinct
keys.

To choose the entire batch yourself, repeat `--pending "$first" --pending
"$second"` instead. The command builds those requests in that order or refuses
them, naming the reason; it never trims an explicit batch, even with `--limit`.

The successful receipt names the registry's new root and state output. Its
`folded` list gives each key, request kind and pending reference; `skipped` gives
each unaccepted or individually unfoldable holder's reference and reason, and
never the registry's configuration output; `left` counts foldable requests not
included. Skipped requests are never counted as left. If nothing can fold, the
command refuses with nothing to fold and still names every skipped holder. A
failed read remains unavailable and never claims an empty answer.

### Where the key's token goes

A registration commits, when it is booked, to the address that will hold its
key's token once it is folded. `open-datum insert` commits the request
address of open datum. The fold accepts any address a registration committed to,
the address of the state validator itself included. A token folded into a holding
at the state validator's own address stays where only the state validator can
spend it. That is the choice of whoever booked the registration, and the fold
does not refuse it.

## Update a live holding

As Alice, you choose the output that holds your active key and replace its
payload. The control stays the same: its registry, active token, key,
controller and protected deposit. The holding keeps all its tokens and at
least the deposit. If the larger datum needs more minimum ADA, your wallet
supplies it. No registry state is spent by the update.

```sh
open-datum update --blueprint plutus.json \
    --state-token POLICY.NAME --holding TXID#IX \
    --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
    --signing-key-vault alice.vault --payload new.json
```

The receipt names the new `holding` output. Use that reference for a later
update or termination. A missing holding, another controller, or another
named registry is refused before the transaction is signed.

## Book permanent termination, then fold it

As Alice, you choose your live holding and book permanent termination.
Its protected deposit is donated to the treasury in this transaction.
The new request has no datum and holds exactly the active token and one
termination approval; its ADA is the reward available to the folder.
The active token moves into this request and is not burned at booking.
There is no reclaim or cancellation window for this booking.

```sh
open-datum terminate --blueprint plutus.json \
    --state-token POLICY.NAME --holding TXID#IX \
    --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
    --signing-key-vault alice.vault
```

```mermaid
stateDiagram-v2
    state "Live holding<br/>controller updates payload" as Live
    state "Pending termination" as PendingTermination
    Live --> PendingTermination: controller books<br/>donates deposit
    PendingTermination --> Terminal: any wallet folds<br/>burns both tokens
    Terminal --> [*]
```

The receipt names the `pending` output and the `treasuryDonation` in lovelace.
As Bob, you fold that pending output with `open-datum fold`, using
`--pending TXID#IX` and your own vault. You need the public chain and your wallet;
Alice's key, local directory and records are unnecessary. The fold burns the
active token and the approval, creates no replacement holding, and leaves the
key terminal permanently. You receive the request's whole value; your ordinary
wallet input pays the transaction fee. A batch may mix terminations with
registrations of other keys. A termination has no processing deadline.

## Take a registration back, or clean it up

As Alice, you take back a registration you booked while its reclaim window is open.

```sh
open-datum reclaim --blueprint plutus.json \
  --registry "$registry" --pending "$pending" \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
  --signing-key-vault alice.vault
```

Everything the registration holds returns to its refund address, which must be
the wallet that runs the command, and its approval is burned. Before the window
opens or after it closes the command is refused, saying when.

As anyone, you clean up an expired registration once its reclaim window has ended.

```sh
open-datum cleanup --blueprint plutus.json \
  --registry "$registry" --pending "$pending" \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 \
  --signing-key-vault carol.vault
```

The deposit returns to the refund address, the wallet that runs the command keeps
what the request holds above the deposit, and the approval is burned. Both
commands name exactly one pending registration.

The registry you give is the one the booking was made in. Given another registry
of the contracts this program serves, both refuse to build the transaction and
say which state token to give. As before any write, they first settle what an
earlier run left open under the registry you gave.

A booking made by an earlier release with a pointer refund address is taken back
the same way; [what to do with the ada afterwards](singular-node.md#a-booking-made-earlier-with-a-pointer-refund-address)
is on the settings page.

## When a command is interrupted

As any of the three, you may lose the connection, stop the command, or run past
`--confirm-timeout`. The command never sends a transaction twice. A write signed from
a vault has its own endings: see
[how a vault-signed write ends](singular-node.md#how-a-vault-signed-write-ends).

```mermaid
flowchart TB
    run[Run a command] -->|before sending| journal[Journal the transaction<br/>under its identity]
    journal -->|send once| sent[Transaction sent]
    sent -->|uninterrupted| done[Confirm and read back]
```

```mermaid
flowchart TB
    cut[After an interruption] -->|same wallet| next[Next write:<br/>read the journal first]
    next -->|query| landed[Read the chain answer]
    landed -->|resolve| answers[Held: record landed,<br/>name reconciled<br/>Refused: retain the refusal<br/>Unknown: stop, name it,<br/>send nothing]
```

The recovery diagram shows what happens to a transaction that was in flight. Every
transaction is written to the journal under its identity before it is sent. If
the command is interrupted, whatever the moment, the transaction keeps that
identity. The next write of the same wallet for the same registry reads its
journal before it builds anything. A transaction the chain holds with its scripts
succeeded is recorded as landed and named under `reconciled` in the next receipt,
whether or not its outputs have been spent since; one whose scripts failed, or
that the node refused, is recorded as rejected. A transaction the chain does not
yet show stops the next write, naming it, and nothing is built or sent until it
is settled: it lands, or its validity window closes while an input it spends is
still unspent and the next write records it as excluded. A creation is
journalled under the application and the wallet, because the name of the
registry it makes is known only once its seed is chosen; the other commands are
journalled under the registry.

A write signed with a key file confirms a transaction by seeing its first
output. When the transaction's validity window closes without it, the command
looks once more, for the transaction by its id and for the inputs it spends:

| what the chain shows | how the confirmation ends |
|---|---|
| the transaction is on the chain | it landed, even if its first output has since been spent |
| it is not, the chain is still past the window, and an input it spends is unspent | status 13: it is not on the chain and nothing was spent by it, so run the command again; a creation, only with its seed |
| anything else, a failed read or a chain that went back included | status 13: it may be on the chain, so look for it before running the command again |

A creation needs more care than a second look. A registry is made only by
spending its seed, and its name comes from the seed, so a creation run again
without its seed can make a second registry. Run again with `--seed` and that
seed, the same command can create that registry and no other. So the reason of
a creation that was not seen on the chain, its window closed or not, says to run
it again only with that seed: the chain can still change to a branch that holds
the first. Every other stop of a creation says the same in its reason, signed
with a key file or from a vault, when its transaction was handed over, the node
did not refuse it, and its body names exactly one seed. On a terminal, without
a trace option, a run signed with a key file also names the registry and the
seed, and, where it cannot tell whether the transaction landed, until when it
can land and a way to look. In those cases a run signed from a vault says its
own lines there; where they do not name the seed, its reason line does. A look
that finds nothing does not show that there is no registry: the provider may not
have seen the block yet.

A transaction in a block does not by itself show that the registry was made. A
transaction whose scripts failed is in a block too: it makes nothing and takes
its collateral, which can be the seed. Without `--seed` the command uses one
output as both, so running it again with that seed is then refused. So a
refusal of the seed does not show that the registry is there, and not that it
is absent. Where the provider says whether that transaction's scripts
succeeded, a failure shows that this transaction made nothing; a later run with
the same seed can still have made the registry. So look for the registry as
well. When the creating transaction was seen in a block and the command stopped
after that, the command says on a terminal how to look and the one `--seed` to
run it again with. Do not take another seed because of a refusal alone.

A transaction that landed and whose first output has been spent is confirmed,
and a step that then reads that output back stops the command with status 15,
saying the output is not live. A vault-signed write does not end this way: it
has its own endings, linked above.

`--state-dir` names the root of the journals, and the default is the per-user
state directory. [Recovering a registry command](cli-recovery.md) shows each of
these interruptions on a development network.

A run signed from a vault has one more way on: [finish a run that
stopped](continue-a-run.md) with `continue`, which sends what is still missing of
its saved transactions.


## Read a key

As a reader, give the registry address and a key to either inspect command.
No signer, blueprint or local state directory is needed.

```sh
singular registry inspect --registry "$registry" --key my-key --koios-url "$koios" --network-magic 1
open-datum inspect --registry "$registry" --key my-key --koios-url "$koios" --network-magic 1 --json --query-work
```

The neutral command identifies the application from the packaged release table
and answers active, terminal or never registered, or reports an unavailable
read or a refusal with its reason. Active custody includes its datum as data.
The application command decodes a live holding's protected control, deposit
and payload, or identifies pending termination. Both retain the authenticated
state requirement for absence and every neutral refusal.

Human text is the default; `--json` selects one JSON object. `--query-work`
adds the provider calls and answered rows per read and in total; bytes and
attempts are not measured. Answers
exit 0, unavailable reads exit 1, and refused evidence or invalid command lines
exit 2. See [reading a key](singular-node.md#reading-a-key) for settings,
classification order, refusal reasons and measurement limits.
