# Modules for application commands

Issue 840. Follows [the plan](plan.md). The values are in [the data model](data-model.md), the signatures in
[the functions model](functions-model.md).

| Module | Change | Responsibility |
| --- | --- | --- |
| a new module of the command-line library for the packaged application | new | the joined value, the declaration of an application command, the neutral value, and the composition check that refuses a colliding path |
| the front door (`Singular.CLI.Root`) | changed | takes the joined value; reads, refuses, helps and dispatches over Singular's and the application's commands; refusal prefix and containment name the application's program |
| the command reading (`Singular.CLI.Command`) | changed | the binary description and the reader extended with the application's declarations and flags; Singular's own reading unchanged |
| the write session (`Singular.CLI.Session`) | changed | the write signer opening expressed through the exported signer opening |
| the packaged executable (`offchain/cli/Main.hs`) | changed | passes the neutral value |

Dependency direction: the new module depends on the command reading, the options, the session and the host of the state
commands; the front door depends on the new module. The registry library depends on none of them.
