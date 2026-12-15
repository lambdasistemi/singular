# Singular's own registry journeys (open datum)

Sources: `docs/registry-commands.md` (cited by section), `docs/folding-requests.md`, `open-datum <command> --help`, the help of `singular registry create`. Roles in the document: Carol creates, Alice books and may take back, Bob folds, anyone cleans up. Every write is signed from a vault (`--signing-key-vault FILE --passphrase-fd N`), or staged for an outside signer (`--wallet-address ADDR --bundle FILE`, see `sign-and-submit.md`).

| journey | command | who | signs and spends |
|---|---|---|---|
| create a registry ("Create a registry") | `open-datum create --blueprint plutus.json --koios-url URL --network-magic 1 --signing-key-vault alice.vault`; `singular registry create` alone composes no application and refuses before it sends anything | Carol | publishes missing validators (one transaction each) and creates the registry: spends |
| book a registration ("Book a registration") | `open-datum insert --blueprint plutus.json --registry ADDRESS --key my-key --payload payload.json --koios-url URL --network-magic N --signing-key-vault alice.vault`; optional `--deposit`, `--tip`, `--refund-address`, `--payload-schema` | Alice | locks the deposit and the tip in a pending registration |
| fold ("Fold registrations …") | `open-datum fold --blueprint plutus.json --registry ADDRESS --limit 20 --koios-url URL --network-magic N --signing-key-vault bob.vault`, or `--pending REF` repeated to choose the batch | Bob | one transaction; Bob's wallet pays the fee and keeps what each request holds above its deposit |
| update a live holding | `open-datum update --blueprint plutus.json --state-token POLICY.NAME --holding TXID#IX --koios-url URL --network-magic 1 --signing-key-vault alice.vault --payload new.json` | Alice | replaces the payload; no registry state is spent |
| terminate permanently, then fold it | `open-datum terminate --blueprint plutus.json --state-token POLICY.NAME --holding TXID#IX --koios-url URL --network-magic 1 --signing-key-vault alice.vault`, then Bob folds with `--pending TXID#IX` | Alice, Bob | the protected deposit is donated to the treasury; terminal for good |
| take back ("Take a registration back …") | `open-datum reclaim --blueprint plutus.json --registry ADDRESS --pending REF --koios-url URL --network-magic N --signing-key-vault alice.vault` | Alice, inside the reclaim window; the refund address must be the wallet that runs it | everything returns to the refund address |
| clean up | `open-datum cleanup --blueprint plutus.json --registry ADDRESS --pending REF --koios-url URL --network-magic N --signing-key-vault carol.vault` | anyone, after the window | the deposit returns to the refund address; the runner keeps the rest |
| read a key (the person runs it: it can use their trace sink and token file) | `singular registry inspect --registry ADDRESS --key my-key --koios-url URL --network-magic N`, or `open-datum inspect --registry ADDRESS --key my-key --koios-url URL --json --query-work` | reader | none |

Facts the document gives:

- The seed of a created registry is the wallet's largest ada-only output; `--seed` names another. The receipt names the registry's address, its state token, the seed, the registry's root, the application policy, each validator with the output carrying its reference script, and every transaction sent.
- A booking holds the deposit (2,000,000 lovelace unless `--deposit` says more; one below the minimum ADA of the holding is refused, naming it), the tip (`--tip`, nothing by default) and its approval. The receipt names the pending registration, its approval, the key, the deposit, the tip, the refund address and three times: booked, processing deadline, end of the reclaim window.
- Until the processing deadline only a fold can spend a pending registration; after it and until the reclaim window ends only the refund address can take it back; after the window anyone can clean it up.
- `inspect` exits 0 on an answer, 1 on an unavailable read, 2 on refused evidence or an invalid command line.

For the fold's discovery rules and what the receipt lists: `folding.md`.

## Not documented

- A total price for creating a registry: the docs give the amounts of each command and no total. Quote only what a receipt shows.
- Finding an expired registration other than through the fold's discovery or a known output reference (`--pending REF` of `open-datum cleanup`): no other search is described. A request that discovery did not list stays unspent and can be cleaned up after its window with its reference.
