# The devnet Koios facade answers transaction rows with the keys Koios returns

Issue: https://github.com/lambdasistemi/singular/issues/877

This page is for people who run a Koios client against Singular's development network, and for the reviewers of the
pull request.

## Story

As an integrator whose Koios client was written against the public Koios service, I point it at Singular's development
network. The client asks `tx_cbor` for a transaction and reads, from the row, the block that holds it: the block hash and
the slot. On the public service the row carries them. On the development network it does not, so the client cannot
resolve an output or confirm an inclusion. After this change the development network answers with the same keys, so the
same client works on both.

```mermaid
flowchart LR
    C[Koios client] -->|POST tx_cbor, tx_info| F[devnet Koios facade]
    F -->|reads| A[archive of devnet blocks]
    A -->|block hash, height, slot| F
    F -->|epoch and time from the slot| F
    F -->|rows with the Koios keys| C
    K[recorded preprod tx_cbor answer] -.->|key set the test requires| T[facade test]
    T -->|asks| F
```

## Requirements

- **cbor-row-carries-block**: a `tx_cbor` row from the facade carries `block_hash`, `block_height`, `epoch_no`,
  `absolute_slot` and `tx_timestamp`, and each holds the value of the archived block that holds the transaction.
- **info-row-carries-block-time**: a `tx_info` row from the facade carries `epoch_no` and `tx_timestamp` for that block,
  besides the block keys it already has.
- **existing-keys-stay**: every key the facade emits today on those rows is still emitted, with the same value.
- **key-set-from-recording**: the keys the test requires of a `tx_cbor` row are read from the committed recorded preprod
  answer `offchain/koios-ledger-provider/test/fixtures/koios/preprod/tx_cbor-08b0dfdcc4b1e901.json`, never written out by
  hand. A key the recording carries and the facade does not emit fails the test.
- **values-from-the-block**: the time is the start of the block's slot in seconds, and the epoch is the epoch of that
  slot, computed the way the facade already computes them for `/api/v1/tip` and `/api/v1/asset_txs`.
- **no-invented-location**: when the facade cannot compute the epoch or the time of a block, the `tx_cbor` or `tx_info`
  answer fails, as the `tip` answer does today. It never omits the row or a key and never writes a placeholder value.
- **follower-unaffected**: the archive document the chain follower publishes for each block gains no new way to fail.
- **can-fail**: the test fails on the base commit and passes after the change. It uses no network.
- **hosted**: the test runs in a hosted CI job.

## Out of scope

- Keys of `tx_info` rows that the facade does not emit today and that are not the block's location or time (fees,
  certificates, withdrawals and the rest of the public `tx_info` row).
- Other endpoints of the facade.
- Any change to Singular's own Koios client.

## Model position

Below the model. The facade is the development network's read service; the change is the wire representation of where a
transaction sits. No Lean transition, authorization, state effect, token or witness changes.
