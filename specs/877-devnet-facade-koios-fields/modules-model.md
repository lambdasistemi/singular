# Modules model for issue 877

| Module | Change | Depends on |
|---|---|---|
| `Singular.Registry.Private.Facade` | `tx_cbor` and `tx_info` rows carry the block's location and time ([data model](data-model.md)) | unchanged |
| a facade test module in the off-chain registry suite | new or extended; reads the recorded `tx_cbor` answer for its key set | the facade, the recorded answer |

No new library module.
