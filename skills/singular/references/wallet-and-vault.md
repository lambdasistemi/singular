# Wallet and vault

Sources: `docs/wallet.md` (every wallet command's help, as the program prints it); `docs/singular-node.md` "Keeping your signing key in an encrypted vault, and signing offline"; the help of `singular wallet create`, the help of `singular wallet address`.

The signing key lives in one encrypted **vault** file. The wallet commands are the wallet library's, mounted under `singular wallet`; the registry commands read the same vault, network and provider settings (`provider.md`). `create`, `address`, `seal` and `sign` take no provider; `submit` and `send` do.

## Create (writes a vault; asks a passphrase)

```sh
singular wallet create --out alice.vault --network-magic 1
```

Makes a fresh key in a new vault under the passphrase and prints the key's enterprise address for the network. The vault file must not exist. The passphrase is asked at the terminal, or read from `--passphrase-fd N`, or on a development network from `CWT_PASSPHRASE`. **The person runs it and types the passphrase**; you never see it. After it, ask only for the printed address, which is public, and save it as the role's address.

An existing plaintext key is put into a vault with `singular wallet seal --signing-key FILE --out FILE`; the person runs it, and you never open the key file.

## Address (opens the vault)

```sh
singular wallet address --signing-key-vault alice.vault --network-magic 1
```

Prints the same address; opening the vault needs the passphrase, so the person runs it.

## The passphrase

At the terminal, or one line on `--passphrase-fd N`, or on a development network the variable `CWT_PASSPHRASE`; a command on preprod (magic 1), preview (2) or mainnet (764824073) refuses the variable (the help of `singular wallet create`). It is never an argument or a key of a config file, and no output, refusal or trace names it.

## Funding

A vault's address is funded by whoever runs the network: on the development network when the chain starts, on preprod by the deployment owner. A funded wallet can pay an address with `singular wallet send`, which spends; the person runs it.
