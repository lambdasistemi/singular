# Tasks — issue 877

## Slice facade-transaction-rows

- [ ] rows-test: a hosted test reads the recorded `tx_cbor` key set and checks the facade's rows and block values; it fails on the base
- [ ] cbor-rows: `tx_cbor` rows carry the block's location and time
- [ ] info-rows: `tx_info` rows carry the epoch and the time
- [ ] conversion-failure: a block whose epoch or time cannot be computed fails the answer; the follower's archive document is unchanged
