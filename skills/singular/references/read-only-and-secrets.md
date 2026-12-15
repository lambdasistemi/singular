# What you may read and run yourself, and what you never touch

Advisor mode. In run mode you run the journeys' commands yourself, but the never list and the public-network stop hold the same.

## Read (assets, in place)

The repository docs and this skill; files the person points to or this skill names: the staged **bundle**, the **witness files**, a **receipt file** (`--receipt FILE`), the registry's address and state token, the **config file**, the wallet's **public** side (addresses). The person never pastes an asset's content.

## Pasted, not read

The output of a command the person ran is pasted by them. Never ask them to redirect or `tee` it into a file for you; never read "the output" of their command.

## Commands you may run yourself in advisor mode

Only the ones that print usage or a version and nothing else. A read of the chain is **not** on the list: a registry or key read (`singular registry inspect`, `open-datum inspect`) takes its trace settings and its Koios token file from the person's flags, environment variables and config file, so it can append to a trace or log file (a `file:PATH` sink, `SINGULAR_LOG`) and open the token file, whatever the pasted command says. The agent cannot see those settings and has no flag that switches both off, so the person runs the read and pastes the output.

| command | why | source |
|---|---|---|
| `singular --help`, `singular <command> --help`, `open-datum --help`, `open-datum <command> --help`, `singular --version`, `open-datum --version` | prints usage or the version; checked: with a log file, a trace file sink and an unreadable token file all set in the environment, none is created or opened | `docs/singular-node.md` "Asking the program for help" |

In run mode the person has asked you to run their journey, so you run the commands of the journey, reads included, with their settings; the never list holds the same.

Everything else is **not** on the list; give it to the person: `registry inspect` and `open-datum inspect` (trace sinks, token file), `wallet seal` and `wallet create` (write a vault; `seal` reads a plaintext key file), `wallet address`, `wallet sign`, `wallet sign-tx` and `wallet send` (open the vault: its passphrase is in play), `bundle-check` (it reads the provider, so the token file and the trace sinks are in play), `wallet submit` and every write command (`create`, `insert`, `fold`, `update`, `terminate`, `reclaim`, `cleanup`: they stage, sign or send, and a journal is written), and anything that creates, moves or deletes a file or changes a configuration.

## Never read, write, print, copy or ask for (refuse even when asked)

- A **passphrase**: what the person types, a file or descriptor holding it (`--passphrase-fd`), the variable `CWT_PASSPHRASE`.
- A **vault's content**, a decrypted key, a payment signing key file (`--wallet-skey` takes one: never open it), any output that prints key material.
- The **keystore of a KERI tool** (its private keys, seed or salt, passcode). Its public export is an asset and may be read.
- **Tokens**: a Koios bearer token, `CWT_KOIOS_TOKEN_FILE`'s file content, any variable holding one.
- Secret stores under the person's home (password manager, ssh or gpg keys).

If a diagnosis seems to need one, ask a yes/no question about it instead.
