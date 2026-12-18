# Recordings added for the offline recovery story

Story unblocked: the offline recovery examples of the open-datum tests
(`RecoverySpec`: discovery of recorded transactions, the lost-acknowledgement
reconciliations, the rolled-back and excluded outcomes, idempotence), which read
the outputs at the recorded candidate address
`addr_test1vp338glqs9esyv36tvxjxtuvzq9rjj5cnuk4dtecrdtlc2gvmnf8q`.

## Why

The ledger provider read that haskell-lockness's Koios provider makes for an
address lists the output references, then asks `tx_cbor` for the producing
transaction of each one and cuts the output out of its bytes. The recorded set
held `tx_cbor` for 2 of the 26 producing transactions of that address (32 rows,
two pages), so the read was refused on the first unrecorded one and twelve
examples ended in `ReadFailure` (provider unavailable). The removed client read
the output from the listing row and asked `tx_cbor` for fewer transactions.

## What was read

Read-only, no token, no signing, one request at a time, one second apart, to
`https://preprod.koios.rest/api/v1/tx_cbor`: one `POST {"_tx_hashes": ["<id>"]}`
for each of the 24 ids without a recording. The service's schema revision
(`info.version` of `https://api.koios.rest/koiosapi.yaml`) was `v1.4.2` at the
time, the revision of every other recording. Transaction bytes are immutable once
on chain, so these answers are what the set would have held had they been recorded
with the rest. The existing recordings are unchanged.

## Command and output

```
nix develop --quiet -c python3 specs/880-lockness-provider/evidence/record_tx_cbor.py \
  https://preprod.koios.rest/api/v1 v1.4.2 <ids> offchain/test/fixtures/exchanges/preprod
```

The ids are the producing transaction ids of the rows of the two recorded
`address_utxos` pages of the candidate address, less the 2 already recorded.
The raw log is `recovery-recordings.log` beside this file: 24 lines, each with the
status, the answer size and `body-hash-equals-id=True`.

## Integrity check

For every answer the script requires exactly one row, the row's `tx_hash`
equal to the id asked for, and the blake2b-256 of the transaction body (the
first element of the CBOR transaction, found by the script's own CBOR item
skipper) equal to that id; otherwise it writes nothing and stops. Controls:
the same functions reproduce the sha256 of an existing recording and the body
hash of one of its transactions, and the recording format reproduces an
existing file but for its trailing newline (the script writes none, as the
existing files do).

## Not covered

The answers say what the service held for these transactions on 17 December
2026; the recovery story still replays them next to listings recorded on 4 and 8
October, so the set is not one snapshot of the chain.
