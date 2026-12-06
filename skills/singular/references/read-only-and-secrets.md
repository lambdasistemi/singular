# What you may read and run yourself, and what you never touch

Advisor mode. In run mode you run the journeys' commands yourself, but the never list and the public-network stop hold the same.

## Read (assets, in place)

The repository docs and this skill; files the person points to or this skill names: the staged **bundle**, the **witness files**, a **receipt file** (`--receipt FILE`), the registry's address and state token, the **config file**, the wallet's **public** side (addresses). The person never pastes an asset's content.

## Pasted, not read

The output of a command the person ran is pasted by them. Never ask them to redirect or `tee` it into a file for you; never read "the output" of their command.

## Read-only commands you may run

A command counts when its `--help` shows it needs no vault and sends nothing and writes no file.

| command | why | source |
|---|---|---|
| `singular --help`, `singular COMMAND --help`, `open-datum --help`, `open-datum COMMAND --help`, `singular --version`, `open-datum --version` | prints usage or the version | `docs/singular-node.md` "Asking the program for help" |
| `singular registry inspect`, `open-datum inspect` | "Reads the registry address and a key without a signer or blueprint"; reports the key's state | `singular registry inspect --help`; `docs/registry-commands.md` "Read a key" |

Everything else is **not** read-only; give it to the person: `wallet create` (writes a vault), `wallet address` and `wallet sign` (open the vault: its passphrase is in play), `submit` and every write command (`create`, `insert`, `fold`, `update`, `terminate`, `reclaim`, `cleanup`: they stage, sign or send, and a journal is written), and anything that creates, moves or deletes a file or changes a configuration.

## Never read, write, print, copy or ask for (refuse even when asked)

- A **passphrase**: what the person types, a file or descriptor holding it (`--passphrase-fd`), the variable `SINGULAR_PASSPHRASE`.
- A **vault's content**, a decrypted key, a payment signing key file (`--wallet-skey` takes one: never open it), any output that prints key material.
- The **keystore of a KERI tool** (its private keys, seed or salt, passcode). Its public export is an asset and may be read.
- **Tokens**: a Koios bearer token, `SINGULAR_KOIOS_TOKEN_FILE`'s file content, any variable holding one.
- Secret stores under the person's home (password manager, ssh or gpg keys).

If a diagnosis seems to need one, ask a yes/no question about it instead.
