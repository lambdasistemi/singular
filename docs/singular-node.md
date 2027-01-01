# Connecting singular to a ledger provider

Dated qualification, 2026-10-15: rejection after the window, rejection before the deadline, request value and refund routing, rejection and retraction refund controls, and rejection inside the processing and retraction windows are all unmet by ruling: implementation follows the superseded rule; the ruled rule is not implemented. The live comparisons still exercise the legacy rejection that spends the registry state output. The ruled rejection reads that output by reference and never spends it. Agreement with the legacy path is not acceptance of the ruled design. The earlier processing-window consumer requirement and the unresolved refund-routing requirement remain open. Historical results below retain their original revision and evidence binding; they do not establish current acceptance.

As a registry operator, you create a registry through the application's own command (`open-datum create` for open datum) and sign and submit bundles through `singular wallet`. You create, insert, fold, update, terminate, reclaim and clean up
through `open-datum`, with a Koios API on your chosen network.
A run signed from a vault that stopped part way can be taken up again with
`continue`, if it can still go through: see [finish a run that stopped](continue-a-run.md).
The commands that create a registry and book, fold, reclaim and clean up a registration
are described in [create a registry and register keys on the proved design](registry-commands.md).
You supply the API settings and pinned time material; each write is signed from
your vault, with a key file, or by a signer elsewhere through a bundle file (see
[Signing a write elsewhere, or from your vault](#signing-a-write-elsewhere-or-from-your-vault));
`continue` signs from a vault only.
Commands read raw facts through one logical session. A write builds and evaluates
its transactions locally and preserves recovery evidence in the registry journal;
it submits them signed, except in a run for an external signer, which sends
nothing. `continue` builds nothing: it sends what is left of a saved run.

Words such as registry, state token, request, fold, window, vault and bundle are
explained as they first appear in the
[step-by-step page of singular-demo](https://lambdasistemi.github.io/singular-demo/);
the [Demo 1 page](demo1.md) tells the story in short.

The ordinary provider is Koios. Old backend and socket settings are refused
before acquisition or registry effects. The current provider session promises
no coherent chain snapshot and carries no verification witness.

## Asking the program for help

As a registry operator, you can ask either program what it does before you read this page or any other. `singular --version` and `open-datum --version` print the program's name, its version and the commit it was built from; a build that carries no commit says `commit unknown`. `singular --help` and `open-datum --help` print one screen: what the program is for, and every command with a line about it. Each command has its own `--help` that shows only that command. The `singular wallet` commands are the wallet library's: their help lists their options, and their variables and configuration keys are on [the wallet commands](wallet.md) page. The help of every other command gives its settings, each with a description and, where it has one, a default, the signer routes it takes, grouped, the vault, which is recommended, before the key file, a supported signer, the environment variables it reads, an example for a command that writes, and how it ends.

A mistyped command or flag prints what is wrong in one line, the usage of the command you were heading for and where its help is, and exits with status 2. A mistyped command also names the nearest command. Under `singular wallet` the wallet library answers instead, with its own messages and status 1. A failure that no command reported itself, such as a file that cannot be read, ends as one line on standard error saying what failed, with status 1, never the runtime's own report of an uncaught exception. Both programs complete commands and flags in your shell: `source <(singular --bash-completion-script "$(which singular)")` for bash, with `--zsh-completion-script` and `--fish-completion-script` for the other shells.

The overview of each program follows, quoted from the program itself. The first line of every help page names the version and the commit; it is left out here, and `VERSION` stands for the version of the build. The documentation check runs the programs and fails when a quotation, or the settings table below, disagrees with what they print.

<!-- quoted-help: singular -->
```text
Usage: singular COMMAND

Create and read a Singular registry on Cardano, and keep keys and send bundles
with the wallet commands.

Available settings:
  Show this help text
  switch: -h|--help

  Output version information: VERSION
  switch: --version

All commands:
  singular registry create    Create the registry of an application
  singular registry continue  Send what is left of a saved run that stopped
  singular registry inspect   Read a key and identify its application
  singular wallet             Cardano wallet operator: keep a signing key in an age vault, check and sign
  singular bundle-check       Check an unsigned bundle against the chain, print its report

Help on one command: singular COMMAND --help
Shell completion (bash): source <(singular --bash-completion-script "$(which singular)")
  zsh and fish: --zsh-completion-script and --fish-completion-script instead.

Every command takes --trace, --trace-to and --trace-format to narrate
what it does; standard output carries only the command's result.
```

<!-- quoted-help: open-datum -->
```text
Usage: open-datum COMMAND

Keep payloads under keys in a registry on Cardano: create a registry, book
registrations, update and terminate holdings, fold pending requests and
inspect keys.

Available settings:
  Show this help text
  switch: -h|--help

  Output version information: VERSION
  switch: --version

All commands:
  open-datum create           Create a registry
  open-datum fold             Fold requests found from public approvals
  open-datum continue         Send what is left of a saved run that stopped
  open-datum insert           Book the registration of a key
  open-datum reclaim          Take back a registration you booked
  open-datum cleanup          Clean up an expired registration
  open-datum update           Replace the payload of a live holding
  open-datum terminate        Book permanent termination of a live holding
  open-datum inspect          Read a key's holding, termination or authenticated absence

Help on one command: open-datum COMMAND --help
Shell completion (bash): source <(open-datum --bash-completion-script "$(which open-datum)")
  zsh and fish: --zsh-completion-script and --fish-completion-script instead.

Every command takes --trace, --trace-to and --trace-format to narrate
what it does; standard output carries only the command's result.
```

## The settings you give

| Setting | Commands | What it is |
| --- | --- | --- |
| `--koios-url URL` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | The Koios API base URL used for raw reads and signed submission, a setting of the wallet library shared with the `singular wallet` commands that use it. There is one ordinary provider path. When the flag is absent, `CWT_KOIOS_URL` or the key `koios-url` of the wallet configuration file gives it; see [the three forms](#giving-the-chain-the-contracts-and-the-registry-once). |
| `--koios-token-file FILE` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | An optional authentication token read from this file. Keep its contents private; receipts and logs redact it. When the flag is absent, `CWT_KOIOS_TOKEN_FILE` or the key `koios-token-file` of the wallet configuration file gives it; see [the three forms](#giving-the-chain-the-contracts-and-the-registry-once). |
| `--network-time DIR` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | Pinned time-manifest.json, shelley-genesis.json and era-history.cbor. Preprod can use the reviewed packaged recording; generated network 42 requires its exact published directory. When the flag is absent, `CWT_NETWORK_TIME` or the key `network-time` of the wallet configuration file gives it. |
| `--network-magic N` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | The requested network: 1 for preprod or 42 for the generated development network. Time material and provider answers must agree with it; unsupported time networks refuse. Mainnet's magic is refused for writes. When the flag is absent, `CWT_NETWORK_MAGIC` or the key `network-magic` of the wallet configuration file gives it. `continue` must be given the network the saved run was built for. |
| `--process-time MS` | `open-datum create` | How long a booked request may wait for its fold, in positive integer milliseconds: 600 000 (ten minutes) when omitted. Fixed for the life of the registry. |
| `--reclaim-time MS` | `open-datum create` | How long the refund address may take a registration back after its processing deadline, in milliseconds: 300 000 (five minutes) when omitted. Fixed for the life of the registry. |
| `--booking-width MS` | `open-datum create` | The widest validity interval a booking may declare, in milliseconds: 300 000 (five minutes) when omitted. Fixed for the life of the registry. |
| `--registration-cost LOVELACE` | `open-datum create` | The registration cost the registry carries, in whole lovelace: 0 when omitted. Nothing enforces it. Fixed for the life of the registry. |
| `--minimum-tip LOVELACE` | `open-datum create` | The minimum tip the registry carries, in whole lovelace: 0 when omitted. Nothing enforces it. Fixed for the life of the registry. |
| `--application-policy HEX` | `singular registry create` | The application policy pinned at creation, as hex, for an application whose script does not depend on the registry identity. `open-datum create` carries its own from its application value and refuses this flag. `singular registry create` takes it for the sake of the command's shape and then refuses, because the registry package composes no application and a genesis without the application's configuration token is refused by the state validator; create the registry with the application's own command. |
| `--confirm-timeout SECONDS` | the one singular write and the seven open-datum writes | How long each submission of a write signed with a key file may take to appear on chain; ten minutes when not given. Past it the command stops with the submission journalled as unconfirmed and never resubmits it. A write signed from a vault waits ten minutes whatever is given here ([issue 825](https://github.com/lambdasistemi/singular/issues/825)) and, past them, stops with its saved bundle still waiting, for [`continue`](continue-a-run.md). A run for an external signer sends nothing. |
| `--confirm-timeout SECONDS` | `singular registry continue`, `open-datum continue` | The same limit on each send of a saved run, ten minutes when not given. Past it `continue` stops and sends nothing again by itself; the same command run again looks for the transaction first and may hand over that same one again. |
| `--state-dir DIR` | `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry continue`, `open-datum continue` | Optional state root override. Absent, each command resolves its own managed state directory under the platform per-user state location (`XDG_STATE_HOME`, falling back to `$HOME/.local/state`, namespace `singular`), partitioned by network, complete state token and the caller's stable wallet payment identity: the same identity reuses its journal and lock across invocations and key-file relocation, and different wallets and tokens never share one. A creation is the exception: the name of its token is known only once its seed is chosen, so it is filed under the application's state policy with no asset name, and a wallet's creations of one application share that partition. A configured root keeps the same partitioning; it is never a per-registry directory. The journal of your submissions, their saved bodies and, while `create` runs, its pending identity live under that partition. When the flag is absent, `SINGULAR_STATE_DIR` or the key `state-dir` of the config file gives it. `continue` takes no state token: under this root it looks through your wallet's folders on this network for the one holding the saved bundle of the hash you give, so give it the root the stopped command was given, or none if it was given none. |
| `--state-token POLICY.NAME` | `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect` | The registry, by its state token: the policy and the name in hex, as `create` prints it. When the flag is absent, `SINGULAR_STATE_TOKEN` or the key `state-token` of the config file gives it; the flag wins. A write derives its contracts and inputs from the token, blueprint and chain before building. Inspect reads without a blueprint and identifies the application from the release table. Disagreeing identities are refused by name. `create` refuses it: it makes one. Beside `--registry` it must name the registry that address holds, or the command is refused naming both. |
| `--registry ADDRESS` | `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect` | The registry address printed by `open-datum create`, carrying its state token and network. It supplies both when their separate settings are absent; a disagreement is refused naming both. |
| `--config FILE` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | The JSON file that gives the registry settings with a key when neither the command line nor the environment does; the variable `SINGULAR_CONFIG` names it too. When neither is given the file is `singular.json` in the folder the command runs from, if there is one. The chain and vault settings are not read from it; see [the three forms](#giving-the-chain-the-contracts-and-the-registry-once). |
| `--blueprint FILE` | `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate` | The registry partition's compiled blueprint, the `onchain/plutus.json` a release archive carries. When the flag is absent, `SINGULAR_BLUEPRINT` or the key `blueprint` of the config file gives it. |
| `--wallet-address ADDR` | `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate` | Your public signing address, together with --bundle, selects an external signer. The address must pay a key, with or without a stake part; see [which addresses the commands take](#which-addresses-the-commands-take). A write takes exactly one signer; a vault or key file beside it is refused. |
| `--bundle FILE` | `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate` | The new file an external signer's run is written to: unsigned transactions for `singular wallet sign`. It goes with `--wallet-address`; an existing path is refused with its bytes untouched. The receipt records the staged run. See [offline signing](#keeping-your-signing-key-in-an-encrypted-vault-and-signing-offline). |
| `--seed TXID#IX` | `singular registry create`, `open-datum create` | The output the new registry is booted from, which fixes its identity. On `create` it is your wallet's largest ada-only output when a live state carrier exists, or the first publication's change when the state script must be published; an explicit `--seed` names a held output, or the previewed chained seed to pin the identity, and a held sole output while the state must be published is refused — omit `--seed` and the first publication's change becomes the seed. On `singular registry create` and `open-datum create` it is your wallet's largest ada-only output, chosen when the registry is built and after the validators have been published when they must be, so the publication cannot have spent it. |
| `--key KEY` | `open-datum insert`, `singular registry inspect`, `open-datum inspect` | The registry key the registration is for, as text: its UTF-8 bytes, between 1 and 32 of them. Give this or `--key-hex`, not both. |
| `--key-hex HEX` | `open-datum insert`, `singular registry inspect`, `open-datum inspect` | The same key spelled as base16 bytes, for a key that is not printable text. The receipts print every key as hex, and as text when its bytes are valid UTF-8. |
| `--payload FILE` | `open-datum insert`, `open-datum update` | The payload the registration carries, a JSON file read in the form `--payload-schema` names (plain JSON when it is absent). The booking puts it, with the key and the deposit, in the pending registration. A file that cannot be read in that form is refused, naming the file and the value, before anything is read from the provider. |
| `--payload-schema NAME` | `open-datum insert`, `open-datum update` | The form the payload file is written in: `plain`, the default, reads ordinary JSON and stores it as Plutus data by the table in [store ordinary JSON as a key's payload](payload-json.md), and `detailed` reads the detailed Plutus data schema, the way the previous release read every payload. A file in the detailed schema given without `detailed` is refused with the instruction to say so, and a plain document given with `detailed` is refused as not Plutus data; none is stored as a different datum. Any other value is refused. |
| `--deposit LOVELACE` | `open-datum insert` | The deposit the key's envelope protects, a whole number of lovelace: 2 000 000 when not given, and refused below that. The minimum is the client's own policy; the chain enforces only that a request's deposit equals the control's at booking and that an update keeps at least the control's deposit, and sets no floor. `open-datum insert` also refuses a deposit below the minimum ADA of the output that will hold the key's token with its payload, naming that minimum, because no fold could deliver it. |
| `--tip LOVELACE` | `open-datum insert` | What the pending registration holds above the deposit for the wallet that folds it, in whole lovelace: 0 when omitted. The wallet that runs the fold keeps it, and so does the wallet that runs the cleanup after the reclaim window. |
| `--refund-address ADDR` | `open-datum insert` | Where a reclaim or a cleanup returns the registration's value, a bech32 address of the network, with or without a stake part (see [which addresses the commands take](#which-addresses-the-commands-take)): your own address when omitted. A reclaim must be signed by the payment key of that address. |
| `--holding TXID#IX` | `open-datum update`, `open-datum terminate` | The live holding to spend, by transaction identity and output index. Required; none is chosen automatically. The named registry and signing controller must match its protected control. |
| `--pending TXID#IX` | `open-datum fold`, `open-datum reclaim`, `open-datum cleanup` | Name an explicit pending request from its booking receipt. Repeat it for a fold's whole named batch, which is built in order or refused. A fold without this flag discovers public requests; reclaim and cleanup require exactly one. |
| `--limit N` | `open-datum fold` | Cap the number of automatically selected foldable requests. Without a cap, try the whole foldable set. Requests are ordered by the folder's take, greatest first, with output references breaking ties; the greatest fitting prefix is folded. An explicit `--pending` batch is never trimmed. |
| `--receipt FILE` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry continue`, `open-datum continue` | Also write the command's JSON receipt to this file. |
| `--signing-key-vault FILE` | `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry continue`, `open-datum continue` | The encrypted wallet vault, a setting of the wallet library. `singular wallet create` and `singular wallet seal` make one. On a retained writer it selects the signing key in place of a key file or external signer. The command opens it once before running. An unreadable vault or a wrong passphrase is refused. `continue` takes no other signer: the vault must hold the payment key of the saved run, and without a vault it is refused. When the flag is absent, `CWT_SIGNING_KEY_VAULT` or the key `signing-key-vault` of the wallet configuration file gives it; see [the three forms](#giving-the-chain-the-contracts-and-the-registry-once). |
| `--vault-identity LABEL` | `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry continue`, `open-datum continue` | The identity to sign with, in a vault that holds several. When the flag is absent, `CWT_VAULT_IDENTITY` or the key `vault-identity` of the wallet configuration file gives it. |
| `--passphrase-fd N` | `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry continue`, `open-datum continue` | The inherited file descriptor the passphrase is read from, one line: the way a script supplies it. It wins over the variable `CWT_PASSPHRASE`, which gives the passphrase on a development network only (see [the passphrase from the environment](#the-passphrase-from-the-environment-on-a-development-network)). Without either, the passphrase is typed at a prompt on the terminal with the echo off. On a write it goes with `--signing-key-vault`, and alone it is refused. The passphrase itself is never taken as an argument, and no output, refusal, journal line or trace names it. |
| `--wallet-config FILE` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | The wallet configuration file the network, provider and vault settings are read from, after the flag and the variable: `CWT_CONFIG_FILE` names it too, else it is `$XDG_CONFIG_HOME/cwt/config.yaml`. The wallet commands take it as well; see [the wallet commands](wallet.md). |
| `--signing-key FILE` | `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate` | A supported signer beside the vault and the external signer; the vault is the recommended route. A setting of the wallet library, shared with the `singular wallet` commands that use it: `CWT_SIGNING_KEY`, or the key `signing-key` of the wallet configuration file. `--wallet-skey` was removed and is refused by name. Your payment signing key: a `cardano-cli` text envelope, its `cborHex` value or the 32 key bytes as bare hex, or the 32 raw key bytes. The key funds and signs every write; it is read and never printed — only the address derived from it appears. `inspect` refuse it. Every command in this row accepts the key file; the negative host, the bounded journey and the deployment tool, which are harnesses, sign with key files as well. `continue` does not take it: it signs only from a vault holding the run's payment key. |
| `--trace LEVEL` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | How much the command narrates as it runs: `off`, `what` (command progress and outcome) or `how` (also transaction mechanics: reads, script evaluation, build, signing, submission and confirmation, with their times). When not given: `what` if standard error is a terminal, otherwise `off`; a terminal with no trace option also gets one line for each transaction signed with a key file, as the node accepts it. Any other value is refused before anything runs. When the flag is absent, `SINGULAR_TRACE` or the key `trace` of the config file gives it. |
| `--trace-to SINK` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | Where the narration goes: `stderr`, or `file:PATH`, appended a line at a time as each event happens. Give it more than once to narrate to several places; standard error when not given. Any other value is refused before anything runs. When the flag is absent, `SINGULAR_TRACE_TO` or the key `trace-to` of the config file gives one place; repeat the flag to narrate to several. |
| `--trace-format FORMAT` | `singular bundle-check`, `singular registry create`, `open-datum create`, `open-datum fold`, `open-datum insert`, `open-datum reclaim`, `open-datum cleanup`, `open-datum update`, `open-datum terminate`, `singular registry inspect`, `open-datum inspect`, `singular registry continue`, `open-datum continue` | `text`, indented lines for a person, or `json`, one JSON object per line for a program. When not given: text on standard error, JSON in a file. When the flag is absent, `SINGULAR_TRACE_FORMAT` or the key `trace-format` of the config file gives it. |
| `--json` | `singular registry inspect`, `open-datum inspect` | Print one JSON answer instead of human text. This switch is typed on the command. |
| `--query-work` | `singular registry inspect`, `open-datum inspect` | Report provider calls and answered rows per read and in total, from the reader session's measured trace. This switch is typed on the command. |

The URL, network magic and one signer (a key file, a vault, or an address with its bundle file) travel together on a write: naming only some of
them is refused as partially configured, and so is a write that names none,
because `singular` never starts a node of its own — a registry booted on a
chain that dies with the process could not be attached to again. The refusal
says which part is missing and, for the signer, the three ways to name one: the
vault (recommended) first, then an address with its bundle file, and last the key
file, a supported signer. `continue` is the exception: beside the URL and the
network magic it takes only a vault holding the run's payment key, and its refusal says so.
The settings that do not change from one command to the next (the node,
the contracts, the registry, the token file, the narration and the vault) can be given once,
as [the next section](#giving-the-chain-the-contracts-and-the-registry-once)
says; an external signer and everything else a command does are typed on the command.
[Public environment configuration](#public-environment-configuration) lists the
variables and the phase-log path.

```sh
open-datum insert --state-dir ./work --blueprint plutus.json \
  --state-token "$state_token" --key keyA --payload alice.json \
  --koios-url "$koios_url" --network-magic 1 \
  --signing-key-vault ~/keys/alice.vault
```

The file `alice.json` is the key's payload, ordinary JSON stored as plain JSON unless
`--payload-schema detailed` says it is written in the detailed Plutus data schema;
[store ordinary JSON as a key's payload](payload-json.md) gives the rules.

An automatic fold skips each individually unfoldable request with its reason:
an already registered key (usually a request booked before the key was
registered, since booking refuses a key the registry state rules out), an
inactive termination key, a deposit below the
holding's minimum or a closed processing window. The first individually
foldable request for a key in take order is kept; later foldable requests for
it are skipped as duplicates. The receipt lists every skip, and `left` counts
only foldable requests outside the selected prefix. A skip always names a request,
or a holder that looked like one, that the fold did not take; the registry's
configuration output is never listed. If none can fold, the
command refuses with nothing to fold and retains the skip list. Explicit
`--pending` batches keep their existing refusals and are never shortened.

## Giving the chain, the contracts and the registry once

As a registry operator, you type the same settings on nearly every command. You can write them once. They come in two groups, and the first form that is present wins in each.

The chain and the signing vault are settings of the wallet library, shared with the `singular wallet` commands that use them: `--koios-url`, `--koios-token-file`, `--network-time`, `--network-magic`, `--signing-key`, `--signing-key-vault` and `--vault-identity`. They are given on the command line, by a variable named `CWT_` followed by the flag's name in capitals with underscores, or by the key of the flag's name in the wallet configuration file (the file named by `--wallet-config` or by `CWT_CONFIG_FILE`, else `$XDG_CONFIG_HOME/cwt/config.yaml`):

| Order | Where it is given | Written as, for the Koios address |
| --- | --- | --- |
| first | the command line | `--koios-url https://preprod.koios.rest/api/v1` |
| second | the environment | `CWT_KOIOS_URL=https://preprod.koios.rest/api/v1` |
| third | the wallet configuration file | `koios-url` |
| last | the default | what `--help` says for the setting, when it has one |

The registry settings are `--blueprint`, `--state-dir`, `--state-token`, `--registry` and the narration controls `--trace`, `--trace-to` and `--trace-format`. They are given on the command line, by a variable named `SINGULAR_` followed by the flag's name in capitals with underscores, or by the key of the flag's name without its dashes in the config file `singular.json`:

| Order | Where it is given | Written as, for the blueprint |
| --- | --- | --- |
| first | the command line | `--blueprint contracts/plutus.json` |
| second | the environment | `SINGULAR_BLUEPRINT=contracts/plutus.json` |
| third | the config file | `"blueprint": "contracts/plutus.json"` |
| last | the default | what `--help` says for the setting, when it has one |

The `--help` of every command lists the forms of each setting that the command takes, and says where the files are.

The config file is one JSON object. Both programs read the same file: it is `singular.json` in the folder you run the command from, or the file named by `--config FILE` or by the variable `SINGULAR_CONFIG`. With a file like this in your demo folder, and the chain settings in the wallet configuration file or the `CWT_` variables, `open-datum insert --key alice --payload payload.json --signing-key-vault alice.vault` is a whole command:

```json
{
  "blueprint": "contracts/plutus.json",
  "state-dir": "reg",
  "state-token": "POLICY.NAME"
}
```

What you see when something is wrong:

- A missing setting is refused in the usual line, `missing --koios-url`, and below it one line names the flag, the variable and the key that would give it.
- A user name, a password, a query or a fragment written in the provider's address is not used. The registry commands and `bundle-check` print the address as its scheme, host, port and path, in reports, receipts and refusals; a word of a command line that reads as an address is repeated the same way, or not at all. With a query or a fragment in the address, a request goes to the address's own path, without the endpoint. An address typed as the value of another setting, such as a folder or a file, is taken as that folder or file and shown as typed. The file of a vault or of a payment key is the exception: a registry command that cannot open it names the flag, `--signing-key-vault` or `--signing-key`, wherever the value came from, and shows an address without its user name, password, query and fragment, or as `(an address, not shown)`. To correct it, look where it was set: on the command line, in the variable or in the wallet configuration file.
- A redirect from the provider is not followed: give the address the service itself answers at. A redirected read fails, and the outcome of a redirected submission is not known.
- A provider address that is not an `http` or `https` address, or that holds an `@` after its host, is refused by the name of the setting that gave it (`--koios-url`, `CWT_KOIOS_URL`, or `koios-url` in the wallet configuration file), without its value. A password holding `/`, `?` or `#` ends the host early and is refused this way. The `singular wallet` commands are the wallet library's: `wallet submit` and `wallet send` given an address they cannot read, and `singular wallet` followed by an address, still repeat it whole.
- A file that does not exist when you named it, that is not JSON, that is not one object, or that holds a key the program does not read is refused in one sentence naming the file. A key that is nearly a setting's name says which one it nearly is. A key that is a wallet setting, such as `koios-url`, is refused with the way to give it instead. A default `singular.json` that is not there is no file; one that is there and broken is refused. A problem with the file never stops `--help` or `--version`.
- The names of earlier versions are refused by name: the variables `SINGULAR_KOIOS_URL`, `SINGULAR_KOIOS_TOKEN_FILE`, `SINGULAR_NETWORK_MAGIC`, `SINGULAR_NETWORK_TIME`, `SINGULAR_VAULT` and `SINGULAR_PASSPHRASE`, and the flag `--vault`. The refusal says the name is gone and where the setting comes from now.
- A path in the file means what the same path means on the command line: it is read from the folder the command runs from.
- A value is text or a number, as `network-magic` in the wallet configuration file; an empty text or `null` is no setting.
- Nothing else can come from the files or the environment. An external signer, the passphrase and what a command does stay on the command line: a file that names a passphrase is refused, and the passphrase stays on the terminal prompt or on the descriptor `--passphrase-fd` names. The environment gives a passphrase only on a development network, as `CWT_PASSPHRASE`; the section after the vault one says how.

A line that carries every flag it needs means what it meant before. An environment variable or a file only fills in what the line leaves out, so a flag you type is never overruled.

### The vault from the environment or the file

As an operator who signs with a vault, you can name it once: `CWT_SIGNING_KEY_VAULT=alice.vault`, or the key `signing-key-vault` in the wallet configuration file, and `open-datum insert --key alice --payload payload.json` signs from it. `--vault-identity` (`CWT_VAULT_IDENTITY`) picks the identity in a vault that holds several. The passphrase is not part of this: it stays on the terminal prompt, or on the descriptor `--passphrase-fd` names on the command, with a vault from either source just as with a typed one. A development network can also take it from the environment, as the next section says.

A write is signed by exactly one signer, so a vault you did not type on the command never joins another signer you did. If the line names the key file `--signing-key`, or an external signer with `--wallet-address` or `--bundle`, the command is refused in one sentence that names where the vault comes from and the flag on the line, before anything is read or sent:

```text
open-datum: --signing-key-vault comes from the variable CWT_SIGNING_KEY_VAULT and --signing-key is on the command line, and only one of the two can be used: unset the variable, or leave --signing-key out
```

For a vault from the wallet configuration file, the sentence names the key and the file and says to remove the key.

### The passphrase from the environment on a development network

On a private development network, the variable `CWT_PASSPHRASE` gives the vault passphrase, so a tutorial can sign with a deliberately weak one without typing it at every command. The variable is for development networks only: a command on mainnet (network magic 764824073), preprod (1) or preview (2) refuses it, and so does a variable that is set but empty. The descriptor `--passphrase-fd N` wins over it. With neither, the passphrase is asked on the terminal with the echo off.

```sh
export CWT_PASSPHRASE=weak
singular wallet create --out alice.vault --network-magic 42
open-datum insert --key alice --payload payload.json --signing-key-vault alice.vault
```

The variable is for a passphrase that protects nothing. Every process you start inherits your environment, and a process of your account can read it, so a real vault keeps the prompt or the descriptor.

## Keeping your signing key in an encrypted vault, and signing offline

As Alice, I keep my payment signing key in one encrypted file instead of a
plaintext key on disk. `singular wallet create` makes the vault and prints my
address; `singular wallet address` prints it again later; `singular wallet seal`
puts an existing key into a vault:

```sh
singular wallet create --out alice.vault --network-magic 1
singular wallet address --signing-key-vault alice.vault --network-magic 1
```

As Bob, I receive a bundle of unsigned transactions from a writer, one JSON
file, and run `singular wallet sign` on an offline machine, naming my vault and
the bundle. I get one witness file per transaction:

```sh
singular wallet sign bundle.json --signing-key-vault bob.vault --out witnesses
```

The writer's side is an `open-datum create`, `insert`, `update`, `terminate`, `reclaim`, `cleanup` or `fold` run that names `--wallet-address` and `--bundle` in place of the signing key: it builds its whole run as one bundle in build order, signs and sends nothing, states its own fields under `expected` in its receipt, and exits with status 19, `waiting-for-signatures`. The address must be of the network that `--network-magic` names: a mainnet address is refused on a test network.

Until its transactions are on the chain, the wallet's next write of that registry stops at status 19, names the bundle and says until when. Every body carries a validity upper bound, which the bundle records as the member's deadline; a body usually ends an hour after the tip it was built at, and an `insert` instead within the registry's booking width, five minutes unless its creation said otherwise; either ends at the ledger's horizon when that comes first. A bundle has that long at most to be signed and sent, and a member sent after its deadline is refused. A member past its deadline does not end the others: the run stays open while a member that is not on the chain can still be accepted, also when part of the run can no longer be sent. While no deadline has passed, the run is held, also when an output it spends is already gone. Once one has passed, the run is over when every member not on the chain is past its own, needs an output of a member that can no longer land, or needs one the chain shows spent or absent; the next write then records the members as expired or dead and goes on. A read that gets no answer never counts as an output being gone.

A run signed from a vault is saved as a bundle too. When the ledger refuses one of its transactions, the run is over at once and the next write goes on. While a transaction of that run can still be accepted, the write first says so: until when, that sending it can make a second registry or a second booking where that is what it would do, and that its file is to be thrown away. A terminal shows this before anything is built, unless a trace was asked for, and the receipt carries it as `warning`. The trace has no event of its own for it.

The flags, variables, the passphrase rules (the passphrase is typed at the terminal, read from `--passphrase-fd`, or on a development network read from `CWT_PASSPHRASE`) and the exit statuses of every wallet command are on the [wallet commands](wallet.md) page.

## Checking a bundle before signing it

As the holder of an external wallet, I am handed the unsigned bundle a
command staged. Before I sign it, I run `singular bundle-check` on it
with the same node settings `singular wallet submit` takes. It reads the chain
once through the ledger provider and checks every transaction of the
bundle, in the bundle's order, with what the earlier transactions of the
bundle create laid over the chain. It opens no key and sends nothing.

```sh
singular bundle-check --koios-url "$koios_url" --network-magic 1 bundle.json
singular bundle-check --koios-url "$koios_url" --network-magic 1 \
  --receipt report.json bundle.json
```

```mermaid
flowchart LR
    B[Unsigned bundle] --> C[singular bundle-check]
    N[Chain through the ledger provider: tip, parameters, named outputs] --> C
    C --> R[One JSON report: what was read, the numbers, each verdict]
    R -->|every check passes| S[Exit 0: sign it]
    R -->|one fails| F[Exit 1: do not sign]
```

Each transaction gets ten checks, reported in this order:

| Check | What it establishes |
| --- | --- |
| `inputs-resolved` | every input, reference input and collateral input is a live output of the chain, or an output an earlier transaction of the bundle creates as the ledger applies it (a body whose validity flag is false creates only its collateral return); an output of a transaction the chain holds that the chain does not return as live has no known value, so it fails this check |
| `inputs-unspent` | no chain output the bundle names is missing from the live chain although the chain holds the transaction that made it (spent, or no such index: the provider does not tell which), and no earlier transaction of the bundle already spends it (a body whose validity flag is false spends only its collateral) |
| `minimum-fee` | the fee covers the minimum for the signed size, the execution prices and the reference-script bytes |
| `script-integrity` | the stated integrity hash equals the one recomputed from the live cost models, redeemers and datums |
| `signed-size` | the signed size is within the transaction size limit |
| `execution-budget` | every redeemer budget is evaluated and the total is within the transaction limits |
| `collateral` | collateral is within the input limit, sits at the signer's key addresses, covers the fee percentage, carries no assets and agrees with the stated total |
| `balance` | inputs and mint equal outputs and fee |
| `payer` | the fee and the collateral return belong to the signer |
| `validity` | the upper bound is finite, equals the bundle's recorded deadline and is after the tip |

A check that cannot be computed because an input is not resolved fails;
it is never skipped. The provider answers only for outputs that are
live, so an output it does not return has no value to check: it fails
`inputs-resolved`, and the checks that need its value fail as not
computed. When the chain holds the transaction that made the output,
`inputs-unspent` fails too and says the output is no longer live; the
report never says whether it was spent or never existed. When the chain
holds no such transaction, only `inputs-resolved` says so.

The report is one JSON value on standard output (and in the file
`--receipt` names): the command and network the bundle records, the tip,
what was read, whether every check passed, and for each transaction its
position, its identity and its ten checks with their verdict and the
numbers behind it. The command exits 0 when every check of every
transaction passes and 1 when one fails; 2 means a command line it
refused, a bundle it could not read or decode (checked before the chain
is read), or a chain it could not read, and no report is printed.

## Submitting a signed bundle

As Bob, I hand back the witnesses for a bundle and run `singular wallet submit`
with the node settings. The transactions are sent in the bundle's order, and
the receipt says what the chain shows. If the run is cut short, I run the same
command again with a new receipt path, since a receipt file that exists is
refused before anything is sent: it sends only the transactions the chain does
not hold yet.

```sh
singular wallet submit bundle.json --witnesses witnesses \
  --koios-url "$koios_url" --network-magic 1 --receipt submitted.json
singular wallet submit bundle.json --witnesses alice.witness --witnesses bob.witness \
  --koios-url "$koios_url" --network-magic 1
```

The witness files are the ones `singular wallet sign` writes. The command's
flags, variables, receipt and exit statuses are on the [wallet commands](wallet.md)
page. `singular` has no `submit` command of its own.

## Booking and folding

As a controller, use [the registry command guide](registry-commands.md) to book
registrations, update holdings and book permanent termination. The fold takes
explicit pending references and can be run by another wallet from public chain
inputs. Its command is `open-datum fold`.

`open-datum insert` reads the key's state before it builds the booking and
refuses a key the registry already holds as registered, with or without a
termination booked, or as terminated, before anything is signed. That refusal
is the client's own policy, not a rule of the model, and the fold still checks
the state it finds: a request booked while its key was unknown, and made
unfoldable by a later registration, is skipped or refused there.

## Naming the registry

Use the state token or the registry address printed by creation. The
[registry command guide](registry-commands.md) describes the retained forms.

## Choosing a registry's windows

Use `open-datum create --process-time MS --reclaim-time MS` to choose the
processing and reclaim windows once. The guide describes their defaults and the
booking-width parameter.

## What a write records

The [recovery guide](cli-recovery.md) describes the retained commands' journals,
transaction identities and refusal to resubmit an uncertain transaction, and what
`continue` does with a saved run.

### When the ledger refuses a transaction

The receipt and the journal say which failures the ledger named, and nothing
else of the chain service's answer; the narration says only that the ledger
rejected the transaction. The reason reads:

```
the ledger refused the transaction (TxCmdTxSubmitValidationError, status 400): ConwayUtxowFailure UtxoFailure BadInputsUTxO
```

At most eight names are given, only names of the ledger's own failures, read
from the node's list of errors and never from a message or a script's output
quoted in it. A verdict that names none of them is reported by its status and
class alone, and the answer's addresses, amounts and script output are not kept
anywhere.

An answer that is not the node's verdict, and no answer at all, leave the
outcome not known. The reason then says that the service gave no answer, which
status it answered with, that its answer names no outcome for this transaction,
that it named another transaction than the one sent, or that the submission
failed before any answer was read. It repeats none of the service's words.

A journal or a receipt written by an earlier release can hold the service's
answer word for word where this says the names. It stays as it was written:
nothing rewrites it, and it is read as the same refusal.

## Signing a write elsewhere, or from your vault

Use `--signing-key-vault FILE` for a local vault, or `--wallet-address ADDR --bundle FILE`
for an external signer. The retained writers use the same signer options;
`continue` takes only the vault.
See [offline signing](#keeping-your-signing-key-in-an-encrypted-vault-and-signing-offline) and
[submission](#submitting-a-signed-bundle).

### How a vault-signed write ends

With a vault the command builds its transactions, signs them and sends them
itself. Once the provider has accepted a transaction, the command looks for it on
the chain for up to 600 seconds, and tries again when a read fails.

- **Status 13:** a transaction was accepted and not seen on the chain in that
  time. It may still land, so look on the chain before running the command again.
- **Status 15:** the answer to a submission failed or was not understood, so its
  outcome is not known; or every transaction was sent, or already found on the
  chain, and the command could not then find them all landed, or could not record
  the outcome in its journal.

Rather than running the command again, [`continue`](continue-a-run.md) takes the
saved bundle, looks on the chain itself and sends only what is still missing, if it can
still go through.

A later write that uses the same wallet's journal settles the bundle first, and
stops with status 19 when it finds it still pending. Signing a bundle refuses a
mainnet signer address in a test network's bundle, or the reverse, and
submitting one refuses the same witness given twice.

### A refusal after something was staged

With a vault or a signer elsewhere, the command builds its whole run before
anything is signed. When it refuses while still building, after at least one
transaction was staged, it says that none was signed, sent or confirmed and that
no bundle file was written, then gives its own reason, and lists the staged
transactions under `staged`. A refusal while the bundle is being completed, for
instance when a transaction's producers cannot be assembled, gives its own reason.

### What each receipt says

The [registry command guide](registry-commands.md) describes the receipt for each
retained operation.

### How long a bundle can wait

The [recovery guide](cli-recovery.md) describes unresolved submissions. No automatic
resubmission follows an interrupted or uncertain send.

## Which addresses the commands take

`--wallet-address` and `--refund-address` take an address of the network the
command runs on, as your wallet shows it.

| Address | `--wallet-address` | `--refund-address` |
|---|---|---|
| Payment key, no stake part | taken | taken |
| Payment key with a stake key or a stake script | taken | taken |
| Script as payment part, with or without a stake part | refused | taken |
| Pointer address | refused | refused |
| Bootstrap (Byron) address, or another network | refused | refused |

Only the payment part can spend what an address holds. The stake part says where
the ada at that address is delegated, and the program cannot check that it is
yours, so give an address your own wallet shows.

Each address holds its own funds. A write given `--wallet-address` pays from the
outputs at that address and returns its change there; ada at other addresses of
the same key is not seen. A key file and a vault sign for the address without a
stake part.

The journal and the lock are kept per payment key, so the addresses of one key
share them. A bundle staged for one address and not yet submitted stops the next
write made for another, and the refusal names the address the bundle was staged
for, when the saved bundle file is still there unchanged.

### A booking made earlier with a pointer refund address

An earlier release accepted a pointer address as a refund address. Such a booking
is taken back like any other, by `open-datum reclaim` or `open-datum cleanup`
with `--pending`, and the value is paid to the whole pointer address.

The registry commands cannot spend from a pointer address. `singular wallet send`
can, through a bundle that the address's payment key signs:

```sh
singular wallet send --from "$pointer_address" --to "$address $amount lovelace" \
  --bundle spend.bundle --koios-url https://preprod.koios.rest/api/v1 --network-magic 1
singular wallet sign spend.bundle --signing-key-vault alice.vault --out spend-witnesses
singular wallet submit spend.bundle --witnesses spend-witnesses \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1
```

`$address` is where the ada goes. `$amount` is what the pointer address holds, less
the fee, which is about 0.2 ada when one output is spent; `send` has no option
that empties an address. Change returns to the pointer address, and ada left over
that is too small to be change is added to the fee: `send` prints both figures
before it goes on, so an amount far below what the address holds can cost the
difference.

## Reading a key

As a reader, give the registry address and a key to learn its status and application
without a signing key, a blueprint or a local registry directory:

```sh
singular registry inspect --registry "$registry" --key my-key \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1
open-datum inspect --registry "$registry" --key my-key \
  --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 --json --query-work
```

The address holds the state token and the network. Give it as `--registry`,
`SINGULAR_REGISTRY`, or the `registry` key of the settings file, in that order
of precedence. The provider URL and the network follow the order of the wallet
settings: the flag, `CWT_KOIOS_URL` and `CWT_NETWORK_MAGIC`, then the wallet
configuration file. The established `--state-token` spelling also works;
settings beside an address must agree with it. Use `--key-hex` for binary keys.

```mermaid
%%{init: {'sequence': {'actorMargin': 15, 'width': 110, 'wrap': true, 'mirrorActors': false}}}%%
sequenceDiagram
    participant C as Inspect
    participant P as Provider
    C->>P: served network
    P-->>C: network magic
    alt refused
        Note over C,P: Refused
    else known
        C->>P: computed active asset
        alt active
            P-->>C: holding and datum
            Note over C,P: Active<br/>application refines
        else no token
            C->>P: state and history
            P-->>C: authenticated leaf
            Note over C,P: Terminal or<br/>never registered
        else failed
            Note over C,P: Refused or<br/>unavailable
        end
    end
```

The neutral command answers `active`, `terminal`, `never-registered`,
`unavailable` or `refused`. Its application identity contains the policy,
script and known releases from the packaged release table; an empty release
list means not released yet. For active custody, `datum` is the exact detailed
Plutus data, `datumKind` distinguishes inline, hash and none, and a hash is
printed as `datumHash`. The command interprets no application envelope.

The application command refines active into `live`, with `control`, `deposit`
in lovelace, `payload` and `payloadSchema`, or `pending-termination`. It retains
every neutral refusal and state-backed absence. The full live datum remains
under `envelope`; see [what inspect prints](payload-json.md#what-inspect-prints).

A live read uses exactly one active-asset lookup after checking the provider's
network. A missing active token alone proves nothing: terminal and never
registered require the recognised registry state and its authenticated trie
leaf, reconstructed from public history. Unknown policies, wrong networks,
conflicting tokens and tokens outside application custody are refused. Failed
or incomplete reads stay unavailable, with their reason.

Both commands print human text by default. `--json` prints one object for a
script. Exit status 0 means an answer, including terminal and never registered;
1 means unavailable; 2 means refused evidence or an invalid command line.
Neither command accepts signing settings.

`--query-work` adds the calls and answered rows for each provider read and
the total. JSON carries them in `queryWork.reads` and `queryWork.total`; human
text shows the same counts. Response bytes, attempts and raw answer bodies are
not measured: the backend's transport is not observable from Singular.
Measurements exclude provider startup and other sessions. When measured trace evidence is
missing, `queryWork.unavailable` explains that limit instead of inventing zero
work. These counts describe this read, not a coherent chain snapshot.

## Following what a command does

As a registry operator, you can watch a command's progress while it runs and
keep its typed event stream as data. The retained commands emit command and
transaction events. Protocol-fact narration is unavailable on these commands.
Standard output carries only the result: inspect prints human text unless
`--json` is selected, and writes print JSON receipts when standard output is
redirected; on a terminal they print a short summary and, if the receipt was
written to a file, its path. Narration does not change either result.

On a terminal a command narrates `what` to standard error unless told otherwise.
With no trace option at all, neither level, destination nor format, a command
that signs with a key file also says one line for each transaction the node
accepts, as it is sent, with its fee. It gives no total. A run signed from a
vault says no line for a send yet, and an exported bundle is not sent.

```text
transaction <id> sent, fee <amount> ADA; waiting until it is on the chain
```

A command that builds everything before it sends, because it signs from a vault
or writes a bundle, says under the same condition what the run costs before
signing for submission: each transaction with its fee, the collateral taken if its
script fails and the slot at which its validity ends (it is no longer valid at
that slot); then the fees of the run and what leaves
the wallet if every transaction succeeds; then where the unsigned bundle is
saved. A vault run then says each signature.

```text
3 transactions, 3 signatures; nothing is sent yet; the saved bundle is unsigned
  1/3 publish-state-script  fee 0.410000 ADA  before slot 8120 (14:05 UTC)
  2/3 ...
  3/3 create  fee 0.410000 ADA  collateral 0.620000 ADA if its script fails  before slot 8120 (14:05 UTC)
fees 1.230000 ADA; 45.100000 ADA leaves your wallet if every transaction succeeds (held by scripts, deposits, or paid to others)
saved unsigned: <state>/submissions/bundle-<hash>.bundle
1/3 publish-state-script <id>: signed
```

The figures above are made up. The receipt carries the amounts in
`bundle.budget`, in lovelace, and the saved file in `bundle.saved`. The trace
of this step is a one-line summary; only the `how` JSON names it `run-cost` and
carries the amounts.
An amount or a collateral that cannot be known is said to be unknown, under the
transaction concerned; the fees are still given. An output the run spends that
the chain view does not hold refuses the run as
it builds, before any cost is said or anything is signed.

When a run that signs from a vault stops after signing, a plain terminal also
says what may still land, in which case the command is not to be run again;
what the ledger refused; what this run did not send; and what is on the chain,
with the fees taken if the scripts passed. It names the end of the last
validity window, or of the last finite one when some transactions have no end,
and says that running the command again is a new job. When nothing is of
unknown outcome, the chain's slot can be read and no known end has passed for a
transaction still to send, it also gives the commands that sign and send the
saved bundle. For a partly landed creation the run names the seed. If the
creating transaction was handed over and the node did not refuse it, the reason
line names the seed when the run's own lines do not. When the
submitter reported every transaction on the chain and the journal could not
confirm it, or bookkeeping failed, it says instead not to run the command
again, what the submitter reported and what became of the journal's check.
No moment is called safe.

When the bundle of the run is saved and can still go on, the same stop also
names `continue` of its own program with the whole hash of the bundle, on a
terminal and without a trace option. Otherwise the hash is in the receipt, as
`bundle.hash`. `continue` checks what the chain still lacks of that saved run
and sends it if it can still go through; see [finish a run that
stopped](continue-a-run.md). That is not a new job. When the outcome of a
transaction is not known, the words about it stay and come first.

Indentation reflects the event's scope. Transaction mechanics retain their
identifiers and elapsed times. A failure says
where it happened, and the five places are distinct: refused by the client
before anything was submitted, refused by local script evaluation before
anything was submitted, rejected by the ledger, refused by the provider, so
that no ledger judged the transaction, or an outcome that is not known, where
the transaction may or may not be on chain.

With `--trace-format json`, or a `file:PATH` sink, each event is one JSON
object on its own line, written as it happens: its `level` (`what` or `how`),
its `scope` (outermost first) and its `event` with that event's fields, in
full. The last line of every stream is `command-ended`, naming the command,
the outcome class of its receipt and its elapsed time. No event carries a signing key or the message of a thrown
exception: such a failure names only its type. A read the provider refuses by returning a refusal also carries, in a
`refusal` field beside its class, the refusal's name and the identities it
concerns, the same text the receipt's session evidence holds; the command's
reason publishes only the kind of the refusal. The provider's own message, which may quote the service, is replaced by
`<not published>`. Each call a session makes to the provider is one operation
record: its name, request, end and answered rows. One read can make several
calls: the path of a token asks the provider for the transactions of each step, one record
per call. The network time asks the provider nothing, because it is read
from the pinned time source, so it has no operation record; the trace names it
as one call that answers no entries. The records hold no answer's status, headers,
bytes or attempt count: the backend makes those requests, and its transport is
not observable from Singular. A failure of the machine's own
files, an unreadable token file or time source, is named by its class, never by a
path or by what the file held. The pinned time source's own bytes, its genesis and
era history, are part of a receipt only when the session validated the source,
digests and content included; a source that is read and refused is named by the
class of its refusal and its bytes are not published.

```sh
open-datum fold --pending "$pending" --state-dir ./reg --blueprint onchain/plutus.json \
  --state-token "$state_token" --koios-url "$koios_url" --network-magic 1 \
  --signing-key-vault alice.vault --passphrase-fd 3 \
  --trace how --trace-to stderr --trace-to file:fold.trace.jsonl 3< alice.passphrase
```

A sink that cannot be written, a closed standard error or a full disk loses
that sink's narration and nothing else: the other sinks, the receipt, the
journal and the exit status are as they would be with no narration at all.

## When the provider cannot be used

| What happened | What you see |
| --- | --- |
| A write omits its URL, network or signing key | configuration refusal before provider reads and key access, naming the missing setting |
| An old backend selector, socket flag or socket environment setting is supplied | its named removed-setting refusal before provider acquisition or registry effects |
| Mainnet magic is supplied for a write | configuration refusal; writes are restricted to test networks |
| The API cannot answer or the requested time network is unsupported | `node-unavailable` at startup, preserving the existing outcome and diagnostic |
| Time source identities, start, network or protocol major disagree | the specific time refusal; no unsigned body is supplied for signing |
| The API becomes unavailable after submission | an unresolved journalled result within the confirmation bound; recovery does not resubmit it by itself, and `continue`, which you run yourself, looks on the chain first and may hand the same transaction over again |

## Reading through an index

The former `--backend node` / `--backend indexer` comparison is retired. Ordinary
commands use the Koios path only. They do not create an in-memory chain index or
accept an ordinary node socket: the production node read adapter and the
in-memory indexer are removed with the provider migration, and no registry
command names a node backend. Private generated nodes and independent LSQ
probes remain test harness components behind the private facade; none of
them ships with the terminal.

An index must not fabricate transaction history for genesis-only allocations.
The retained private genesis-only control uses genuine initial ledger outputs
and refuses `coverage-incomplete`, naming their output references, with exit 12
and no registry write. Funding those allocations through a real transaction
creates full-block history that the accepting control can read. This is a
private source control, not a promise that every remote service detects all
missing history. Missing or inconsistent registry reconstruction remains a
refusal and must not become an empty registry.

## Public environment configuration

As an operator, I can supply each registry setting of [the section above](#giving-the-chain-the-contracts-and-the-registry-once) as a variable, for example `SINGULAR_STATE_TOKEN` when I omit
`--state-token`; an explicit command-line value takes precedence, and the config file comes after the variable. The token
names the registry, and never selects a provider. The chain and vault settings are the `CWT_` variables of the wallet commands (`CWT_KOIOS_URL`, `CWT_KOIOS_TOKEN_FILE`, `CWT_NETWORK_MAGIC`, `CWT_NETWORK_TIME`, `CWT_SIGNING_KEY_VAULT`, `CWT_VAULT_IDENTITY`, `CWT_PASSPHRASE`, `CWT_CONFIG_FILE`). `SINGULAR_CONFIG` names the config file. `SINGULAR_LOG=PATH` appends
phase events to a file alongside the narration sinks selected by `--trace`,
`--trace-to` and `--trace-format`. It does not replace those sinks or change
their command-line precedence. An empty phase-log path disables that sink.

<a id="test-harness-hooks"></a>

## Harness appendix: test hooks

Released `singular` and `open-datum` binaries carry no fault-injection or hidden trie-diagnostic hooks.
