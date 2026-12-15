# First-run interview and configuration file

The skill keeps the person's values in one file outside the repository: `${XDG_CONFIG_HOME:-$HOME/.config}/singular-skill/config.json`. In advisor mode give the person the command that writes it (it is a write); in run mode write it yourself and read it back. **Paths only: never a passphrase, key, seed or vault content.**

| field | question | notes |
|---|---|---|
| `network` | "The local development network (magic 42) or preprod (magic 1)?" | the help of `singular registry create`: "1 for preprod, 42 for the generated development network". Mainnet: refuse. |
| `network_magic` | derived | 42 or 1 |
| `koios_url` | "Which Koios-compatible provider URL?" | the development network prints its `providerUrl` when it starts |
| `koios_token_file` | "Is there a file holding a bearer token? Its path." | optional; never opened by the skill |
| `network_time_dir` | "Which directory holds the pinned time-manifest.json, shelley-genesis.json and era-history.cbor?" | the development network prints its `networkTimeDirectory`; the default on preprod is the recording packaged with the program (the help of `singular registry create`) |
| `blueprint` | "Where is the plutus.json for the application?" | `--blueprint FILE` |
| `vaults` | "Which vault file does each role use?" | paths only |
| `registry` | "The registry's address, or its state token (POLICY.NAME)?" | printed by `create` |

A field the person lacks stays absent. The written go for a public network is not a field: it is a message, quoted each time. Singular's own config file `singular.json` (`docs/singular-node.md`) is a different file: it fills in the registry settings (state directory, blueprint, registry, state token, narration) for the person's commands and is never read for a passphrase. The network, provider and vault settings are the wallet library's: the flags, the `CWT_` variables or the wallet configuration file (`--wallet-config FILE`).
