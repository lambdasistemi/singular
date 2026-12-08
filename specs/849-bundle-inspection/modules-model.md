# Modules for bundle inspection

Issue 849. Follows [the plan](plan.md). Values in [the data model](data-model.md), signatures in
[the functions model](functions-model.md).

| Module | Change | Responsibility |
| --- | --- | --- |
| a bundle inspection module in the registry library | new | the ten checks over a chain view and a bundle, the report, pure |
| a bundle chain view reader beside the session | new | fills the chain view of a bundle through the ledger provider's session |
| the command reading, the declaration and the help | changed | the new command, its settings and its help page |
| the command dispatch | changed | runs the reader and the checks, prints the report, sets the status |

The inspection module depends on the ledger and the bundle decoding only. The reader depends on the provider. The command
depends on both.
