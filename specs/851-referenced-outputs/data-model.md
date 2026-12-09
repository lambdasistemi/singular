# Data model — issue 851

`ReferencedOutputs` (exported by `Singular.Registry.LedgerProvider`):

| Field | Type | Invariant |
|---|---|---|
| `liveOutputs` | `Outputs` | ascending by reference; each element's reference was asked; each reference once |
| `missingReferences` | `[TxIn]` | ascending; each element was asked; each once; disjoint from the references of `liveOutputs` |

Together the two fields name every distinct asked reference exactly once.
