# Functions model — issue 851

New `Session w m` field, appended after the last field (the shared-record order agreed with issues 852 and 853):

| Name | Arguments | Result |
|---|---|---|
| `referencedOutputs` | `references :: NonEmpty TxIn` | `m (Either ReadFailure (Evidenced w ReferencedOutputs))` |

Constraint: `Left` only for a failure other than a missing reference (spec.md, "a missing reference is not a
failure").
