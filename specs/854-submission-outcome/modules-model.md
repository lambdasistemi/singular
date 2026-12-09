# Modules model for issue 854

| Module | Change | Depends on |
|---|---|---|
| `Singular.Provider.Koios.Client` | the submission outcome gains "refused after an unanswered attempt" with the refusal text and the attempt count | unchanged |
| `Singular.Registry.LedgerProvider` | `SubmitResult` gains the uncertain outcome ([data model](data-model.md)) | unchanged |
| `Singular.Provider.Koios.Provider` | maps the client's new outcome to the provider's; the trace of a submission names its attempts | client |
| `Singular.CLI.Session`, `Singular.CLI.Submit` | the uncertain outcome and an accepted answer naming another id are reported as "outcome not known" | ledger provider |
| development network provider, test stand-ins, open-datum callers and refusal harness | handle the new outcome | ledger provider |

No new module. The command layer stays the only place that turns a result into a report.
