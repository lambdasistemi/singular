# Exit statuses and refusals

Sources: the help of `singular registry create` "Output and exit status", `docs/wallet.md` "Exit statuses", `docs/singular-node.md`, `docs/registry-commands.md`.

| status | meaning |
|---|---|
| 0 | success |
| 2 | a command line the registry and bundle-check commands refused (the wallet commands use 1): it names the flag, prints the usage and where the help is; a mistyped command names the nearest command |
| 10 | refused before anything was sent |
| 11 | refused by the ledger |
| 12 | node unavailable |
| 13 | timeout |
| 14 | stale state |
| 15 | partial: something was sent and the run stopped; nothing is sent again (`recovery.md`) |
| 16 | another writer |
| 17 | proof missing |
| 18 | proof inconsistent |
| 19 | waiting for signatures (a staged bundle: expected) |

`singular wallet` commands (`docs/wallet.md`): 0 success, 1 a command line it could not read (nothing done), 20 seal refused, 21 sign-tx refused, 22 bundle check refused, 23 create refused (no vault made), 24 address refused, 25 sign refused (no witness file written, or some written and not removed), 27 send refused (nothing signed, sent or written). `singular wallet submit`: 0 success, 10 refused before anything was sent, 11 the ledger refused a transaction, 12 the provider could not be read, 13 accepted and not seen on the chain in time, 15 stopped partway (run it again to resume), 26 everything sent and the copy of the receipt in the `--receipt` file was not completed. `inspect`: 0 an answer, 1 an unavailable read, 2 refused evidence or an invalid command line.

Refusals the documents name: `missing --koios-url` (and one line naming the flag, variable and wallet configuration key that would give it); `CWT_PASSPHRASE is set and the network is preprod (network magic 1), but the variable is for development networks only: unset it and type the passphrase, or name --passphrase-fd`; `--signing-key-vault comes from the variable CWT_SIGNING_KEY_VAULT and --signing-key is on the command line, and only one of the two can be used`; `SINGULAR_KOIOS_URL was removed: the network and the Koios provider come from the wallet settings, ...` (the same for the other `SINGULAR_` names of the network, the provider, the vault and the passphrase), and the old vault flag, which is refused as a flag singular does not read; a write refused as the next write while an earlier transaction is unresolved (status 15); a reclaim before its window opens or after it closes ("saying when"); a deposit below the minimum ADA of the holding.
