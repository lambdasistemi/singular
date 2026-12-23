# An interrupted write; a provider failure

Sources: `docs/cli-recovery.md`, `docs/registry-commands.md` "When a command is interrupted", the help of `singular wallet submit`.

Every transaction is journalled as `prepared` before it is sent, under the step that names it, with what its first output must hold once on the chain. The **next write of the same wallet** reads the journal against the chain before it builds anything:

| what happened to the earlier transaction | what the next write does |
|---|---|
| the node took it and the answer was lost; or the process was killed after the send | on the chain with its scripts succeeded: records it once as confirmed and observed, names it under `reconciled`, goes on, whether or not its outputs have been spent since |
| it is on the chain and its scripts failed | records it as `rejected` (the collateral was taken, the work was not done), goes on |
| it is on the chain, its first output is spent and the provider holds no copy of it | stops, saying the provider cannot show whether its scripts succeeded: status 15, or 14 when the journal already says confirmed |
| it never reached the node | stops with status 15, names it under `unresolved` with the case `unknown`, builds nothing, sends nothing, leaves the journal as it was |

A transaction the chain does not show cannot be told from one the network has not delivered yet: the next write keeps naming it and stops for as long as it may still be included. Once the tip has reached the validity upper bound its body carries, two minutes have passed since it, an input the transaction spends is still unspent and it is still not on the chain, the next write records it as `excluded`, names it under `excluded` and goes on. **Waiting is the way out.** If the provider does not show the transaction and nothing it would spend is unspent, the write keeps stopping: something else spent it. Nothing is ever sent a second time.

For a bundle signed outside: running `singular wallet submit` again with the same bundle and witnesses sends only what the chain does not hold; an expired body is refused by name (rebuild the bundle).

For a provider failure on a submission that the chain would accept: do not build anything new. Resend the identical signed bytes through the provider's `/api/v1/submittx` while the validity window is open; one body at a time, each confirmed before the next. When the window has passed unsent, stop and ask the deployment owner.
