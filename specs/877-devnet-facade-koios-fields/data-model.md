# Data model for issue 877

- **Transaction row location**: `block_hash` (hex), `block_height`, `epoch_no`, `absolute_slot`, `tx_timestamp` (seconds),
  all of the archived block that holds the transaction.
- **Invariant**: every key of a recorded public `tx_cbor` row is present in the facade's `tx_cbor` row.
- **Invariant**: the location of a row equals that of the block it was archived in; two transactions of one block share it.
