# Modules model

| module | responsibility change | depends on |
|---|---|---|
| `Singular.Registry.LedgerProvider` (local-services) | owns the submission record shared by every provider (data model: Submission) | unchanged |
| `Singular.Provider.Koios.Http` (koios-http) | counts only attempts that sent a request; slice 2: a submission does not follow a redirect | unchanged |
| `Singular.Provider.Koios.Client` (lib) | `submitTx` reports requests sent, unanswered attempts, the returned id and (slice 2) the redirect | Http's Exchange |
| `Singular.Provider.Koios.Provider` (lib) | maps the client's submission to the shared record | Client, LedgerProvider |
| `Singular.CLI.Session` (cli) | classifies and journals from the record | LedgerProvider |
| `Singular.CLI.Submit` (cli) | classifies an uncertain refusal as uncertain | LedgerProvider |
| devnet provider, private facade, stubs (including open-datum's) | report one attempt, no redirect | LedgerProvider |

No new module. No dependency direction changes.
