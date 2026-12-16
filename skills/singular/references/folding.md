# Folding pending requests

Sources: `docs/folding-requests.md`, `docs/registry-commands.md` "Fold registrations and terminations into the registry"; the help of `open-datum fold`.

**Signs and spends** one transaction from the folder's wallet. Needs nothing from the person who booked.

- **Discover and fold:** `open-datum fold --blueprint plutus.json --registry ADDRESS --koios-url URL --network-magic N --signing-key-vault bob.vault`. The command finds the pending requests from the public approvals, orders them by the folder's take (greatest first; ties by output reference), skips those that cannot individually fold in the observed state, and builds the greatest fitting prefix. `--limit N` caps the number of automatically selected requests.
- **Choose the batch:** repeat `--pending REF`. The command builds exactly those requests in that order or refuses, naming the reason; it never trims an explicit batch, even with `--limit`.
- **Skips**, each with its reference and reason: a holder of an approval the application does not accept as a request; a request whose key is already registered; a termination whose key is not active; a deposit below the minimum the holding must keep; a request whose processing window has closed. The first individually foldable request for a key keeps it; later ones are skipped as duplicates. The registry's configuration output holds an approval but is not a request: neither folded nor listed.
- A failed public read, a failed registry replay or another construction failure stops the fold with its own reason; it never becomes an empty or shorter answer.
- **Receipt:** the registry's new root and state output; `folded` (each key, request kind and pending reference), `skipped` (reference and reason), what was left.

## Provider premise

The folder's discovery relies on the provider returning every request. Documented: a failed or incomplete read stops the fold with its reason, and a request that is not folded stays unspent (`docs/folding-requests.md`, "Choose a named batch" and "Read the fold receipt"). A provider that silently leaves a request out is not documented; what is known is that the request stays unspent.
