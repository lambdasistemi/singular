# Wallet and vault

Sources: `docs/singular-node.md` "Keeping your signing key in an encrypted vault"; the help of `singular wallet create`, the help of `singular wallet address`.

The signing key lives in one encrypted **vault** file. The wallet commands are local: they take no provider, blueprint or registry setting (the help of `singular wallet`).

## Create (writes a vault; asks a passphrase)

```sh
singular wallet create --vault alice.vault --network-magic 1
```

Draws a fresh key, seals it in a new vault under the passphrase, prints the key's enterprise address for the network. It refuses a path that exists. The passphrase is asked twice at the terminal, or read from `--passphrase-fd N`, or on a development network from `SINGULAR_PASSPHRASE`. **The person runs it and types the passphrase**; you never see it. After it, ask only for the printed address, which is public, and save it as the role's address.

## Address (opens the vault)

```sh
singular wallet address --vault alice.vault --network-magic 1
```

Prints the same address; opening the vault needs the passphrase, so the person runs it.

## The passphrase

At the terminal with the echo off, or one line on `--passphrase-fd N`, or on a development network the variable `SINGULAR_PASSPHRASE`; a command on preprod (magic 1), preview (2) or mainnet (764824073) refuses the variable (the help of `singular wallet sign`). It is never an argument or a key of the config file, and no output, refusal or trace names it.

## Funding

A vault's address is funded by whoever runs the network: on the development network when the chain starts, on preprod by the deployment owner. Funding is not a command of Singular.
