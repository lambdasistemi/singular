# The provider and the network

Sources: `docs/singular-node.md`, `docs/offchain-chain-provider.md`, `docs/preprod.md`; the help of `singular registry create` and `docs/wallet.md`.

- `--koios-url URL`: the Koios API used to read the chain and to submit. `--network-magic N`: 1 for preprod, 42 for the generated development network. `--koios-token-file FILE`: a file holding a bearer token; its content is never printed and never opened by this skill.
- `--network-time DIR`: the directory with the pinned `time-manifest.json`, `shelley-genesis.json` and `era-history.cbor`; the default is the preprod recording packaged with the program (the help of `singular registry create`). A development network needs its own directory.
- These settings belong to the wallet library and are shared by every command, `singular wallet` included. Each can come from the flag, the variable (`CWT_KOIOS_URL`, `CWT_NETWORK_MAGIC`, `CWT_NETWORK_TIME`, `CWT_KOIOS_TOKEN_FILE`) or the key of the same name in the wallet configuration file (`--wallet-config FILE` or `CWT_CONFIG_FILE`, else `$XDG_CONFIG_HOME/cwt/config.yaml`), in that order. `singular.json` does not carry them, and the old `SINGULAR_` names of them are refused by name. A passphrase is never read from a file (the help of `singular registry create`).
- A redirect from the provider is not followed: give the address the service itself answers at.
- A missing setting is refused as `missing --koios-url` with one line naming the flag, the variable and the wallet configuration key that would give it.
- A user name, password, query or fragment in the address is not used, and the registry commands and `bundle-check` print only scheme, host, port and path. They refuse an address they cannot read by the name of the setting that gave it, without its value. `singular wallet submit` and `singular wallet send` given such an address, and `singular wallet` followed by an address, still repeat it whole (cardano-wallet-tools #126; `docs/singular-node.md`).
- The current provider session promises no coherent chain snapshot (`docs/singular-node.md`): a read can lag a write by a short time.
