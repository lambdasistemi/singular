# Modules model — issue 851

| Module | Change | Responsibility |
|---|---|---|
| `Singular.Registry.LedgerProvider` (local-services) | changed | owns the new read's type and its `Session` field (data-model `ReferencedOutputs`, functions-model `referencedOutputs`) |
| `Singular.Provider.Koios.Provider` (lib) | changed | Koios answer to the read, batched |
| `Singular.Registry.ChainedView` (local-services) | changed | staged overlay of the read, same rule as the exact read |
| `Singular.Registry.ProviderTrace`, `Singular.Registry.SessionEvidence` (local-services) | changed | carry the read as they carry `outputs` |
| every other `Session` construction (cli recovery, test stubs and fixtures in `offchain/test`, `offchain/test/local-services-record`, `applications/open-datum/offchain/test`) | changed | supply the read |

Dependency direction unchanged: providers and wrappers depend on `LedgerProvider`; no new module.
