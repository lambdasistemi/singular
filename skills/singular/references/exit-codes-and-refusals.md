# Exit statuses and refusals

Sources: the help of `singular submit` "Output and exit status", the help of `singular wallet sign`, `docs/singular-node.md`, `docs/registry-commands.md`.

| status | meaning |
|---|---|
| 0 | success |
| 2 | a command line the program refused: it names the flag, prints the usage and where the help is; a mistyped command names the nearest command |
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

`singular wallet sign`: 0 success, 1 the bundle was refused (nothing written), 2 a command line it refused. `inspect`: 0 an answer, 1 an unavailable read, 2 refused evidence or an invalid command line.

Refusals the documents name: `missing --koios-url` (and one line naming the flag, variable and config key that would give it); `SINGULAR_PASSPHRASE is set and the network is preprod (network magic 1), but the variable is for development networks only: unset it and type the passphrase, or name --passphrase-fd`; `--vault comes from the variable SINGULAR_VAULT and --wallet-skey is on the command line, and only one of the two can be used`; a write refused as the next write while an earlier transaction is unresolved (status 15); a reclaim before its window opens or after it closes ("saying when"); a deposit below the minimum ADA of the holding.
