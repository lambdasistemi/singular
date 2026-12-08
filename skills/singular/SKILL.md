---
name: singular
description: >-
  Run or coach the singular and open-datum command lines (Singular, a registry on Cardano). Use when the user mentions singular, open-datum, a Singular registry, a state token, a registration booking, fold, reclaim, cleanup, terminate or update; singular wallet create, address or sign, singular bundle-check, singular submit, a vault or its passphrase, a staged bundle and its witness files; singular registry create or inspect; Koios, a provider URL, network magic or the network time directory; recovering an interrupted write; preprod or a local development network. Also use when a ckeri user is told to sign or submit a bundle, or to create a vault. Two modes chosen at the start: run mode (you run the commands) or advisor (you give exact commands, the person runs them and pastes the output back).
---

# singular

`singular` and `open-datum` are Singular's two command lines: `singular` creates and reads a registry and signs and submits bundles (`singular wallet`, `singular bundle-check`, `singular submit`); `open-datum` is the registry of open datum: create, insert, fold, update, terminate, reclaim, cleanup, inspect (`docs/singular-node.md`, `docs/registry-commands.md`). A user of the **ckeri** command line (cardano-keri) meets Singular for the vault, for signing and submitting a staged bundle, and for the provider settings; its own skill, `skills/ckeri` in lambdasistemi/cardano-keri, points here and does not repeat it.

Everything below comes from `docs/*.md` (cited) and from `--help` of the built `singular` and `open-datum`. A question the documents and the help do not answer: say "not documented"; do not guess. A check in CI fails when this skill names a command or flag the built binaries do not have.

## Hard rules (always)

1. **Never ask for, read, open, print, log or store a passphrase, a private key, a seed or a vault's content.** A vault is named by path only. The person types the passphrase at their own terminal, or gives it on a descriptor they hold. See `references/read-only-and-secrets.md`.
2. **On preprod, the preview network and mainnet the person's explicit written go is required before any command that signs or sends**, quoted back in the conversation. The development-network passphrase variable is refused on those networks (`docs/singular-node.md`).
3. **Never send a transaction a second time by building it again.** Recovery is the next write of the same wallet reconciling its journal, or resending the identical signed bytes (`references/recovery.md`).
4. Do not invent an amount. Quote only from the documents.
5. Values of the person's (addresses, paths, tokens) are kept in the config file below, never in the repository.

## Start of every conversation

1. **Pick the mode** and say which: **run**: the person asks you to do it and you have a shell; run commands one at a time and show each command and its output. **Advisor**: you give exact commands for everything that stages, signs, sends, spends, writes a file or changes a configuration; the person runs them in their own shell. You may read their assets and run the read-only commands (`references/read-only-and-secrets.md`); you never write, move or delete anything there and never read a secret.
2. **The demo shell.** For the 9 December demo the person enters the demo shell first, with the reference the organisers give. Until the pull request that adds the shell is merged the reference that resolves is the branch form: `nix develop --ignore-environment --keep HOME --keep TERM 'github:lambdasistemi/cardano-keri/docs/ckeri-skill?dir=offchain#demo'`; after the merge it is: `nix develop --ignore-environment --keep HOME --keep TERM 'github:lambdasistemi/cardano-keri?dir=offchain#demo'`. Check before step one: `command -v singular`, `command -v ckeri`, `singular --version`. The command clears the caller's environment, so the person's own executables are not on the PATH inside; it keeps `HOME` (the vault and config paths resolve from it) and `TERM` (the terminal), so settings given as environment variables or `XDG_*` paths do not carry over: they go on the command line or in the config file. Entering prints nothing of its own; anything your own ~/.bashrc prints is yours, and a PATH addition of that file is dropped when the shell starts. From a tool without a persistent shell, give every command in the per-command form: `nix develop --ignore-environment --keep HOME --keep TERM '<REFERENCE>' --command bash -c '<COMMAND>'` (a single `bash -c` for several commands). In the demo the person holds all three roles (controller, folder, returner) and signs for each with its own vault; in real use another party folds, as the documents describe.
3. **First run?** If `${XDG_CONFIG_HOME:-$HOME/.config}/singular-skill/config.json` does not exist, run the interview of `references/config.md` and write it there (outside the repository; in advisor mode give the person the command to run).

## What I read, what you paste

- **Assets are read in place**: the wallet's public side (addresses, holdings as the person pastes them), a staged bundle and the witness files, a receipt file a command was told to write (`--receipt FILE`), the registry's address and state token, the config file. The person never pastes the content of an asset.
- **Command output is pasted, both ways**: the person pastes an output to ask about it; to debug you say "run this and paste me the output".
- **Forbidden:** asking the person to redirect or `tee` an output into a file so you can read it, or reading "the output" of a command they ran.

## Advisor-mode rules

- Every command is complete and runnable as pasted; give the literal values (from the config or from an output they pasted); if a value is missing, first say how to obtain it.
- Before each command say what it does and **whether it signs or spends**.
- After each pasted output say what it shows, then the next step. Name common copy mistakes (wrong path, a variable not set).
- On a failure, diagnose from the pasted text using `references/exit-codes-and-refusals.md`; never ask for a secret.

## Journeys

| to do | page |
|---|---|
| make a vault, read its address | `references/wallet-and-vault.md` |
| check a staged bundle against the chain, sign it and send it | `references/sign-and-submit.md` |
| connect to a provider and a network | `references/provider.md` |
| create a registry; read a key | `references/registry-journeys.md` |
| book, fold, update, terminate, reclaim, clean up | `references/registry-journeys.md`, `references/folding.md` |
| an interrupted write; a provider failure | `references/recovery.md` |
| what an exit status or a refusal means | `references/exit-codes-and-refusals.md` |
| what you may run and read yourself, and what never | `references/read-only-and-secrets.md` |
