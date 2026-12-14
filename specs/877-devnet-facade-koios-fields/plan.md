# Plan for issue 877

## Approach

The facade's archive answer (`answerArchive` in `Singular.Registry.Private.Facade`) already knows, for each asked
transaction, the archived block that holds it. The `tx_info` branch already writes the block hash, height and slot. The
`tx_cbor` branch writes none of them. Both branches gain the block's location and time; the epoch and the time come from
the same conversions the `tip` and `asset_txs` answers use.

A test in the off-chain registry suite asks the facade for a transaction in a known archived block and checks each key the
recorded preprod `tx_cbor` answer carries, and the value of each block key.

## Live boundaries

- `offchain/private-facade/Singular/Registry/Private/Facade.hs`, the `tx_cbor` and `tx_info` rows.
- The off-chain registry suite (`cage-tests`), which already stages the recorded Koios answers under `test/fixtures`.

## Slice

One slice, "facade transaction rows": the failing test first, then the change.

## Constraints

- Plain language in code, comments and messages; no issue numbers in shipped code.
- No dependency on any external Koios library.
- The rendered docs change only if a page names the facade's row keys.
