# Modules model

| Module or package | Responsibility after the change | Depends on |
|---|---|---|
| `cardano-wallet-tools:wallet` (external) | the wallet command tree, its settings, signer, submitter, exit table, docs page | haskell-lockness |
| Singular command root (`Singular.CLI.Root`, `Singular.CLI.Command`) | adds the `wallet` command from the mount; no `submit` command | wallet library |
| Singular wallet mount (new, small) | Singular's `WalletMount` value: invocation `singular wallet`, any Singular-specific names in front of the canonical ones | wallet library |
| Singular settings (`Singular.CLI.Options`, `Singular.CLI.Sources`) | registry-only settings; refusal of removed names; network/provider/vault obtained from the wallet library | wallet library |
| Registry write path (staging, journal, session) | unchanged evidence; signer and submitter hooks bound to the wallet library's | wallet library, haskell-lockness |
| Deleted | `Singular.CLI.Vault`, `Singular.CLI.Passphrase`, `Singular.CLI.Sign`, file-submit of `Singular.CLI.Submit`, detached-witness parts of `Singular.Registry.Signing`, `Singular.Registry.Bundle`, `Singular.Registry.Submit` | — |

Dependency direction: Singular depends on the wallet library; the wallet
library never on Singular. The registry core without a backend stays buildable
without the wallet library if it is today (`registry-core-without-backend`).
