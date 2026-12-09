# Functions: signatures that change

Issue 840. Follows [the data model](data-model.md).

## New

| Name | Arguments | Result | Constraint |
| --- | --- | --- | --- |
| neutral packaged application | none | the packaged application | Singular's program, neutral registry application, neutral host, no command |
| compose packaged application | the packaged application | a refusal sentence naming a colliding path, or the binary description the reader reads | pure |
| open signer | the network magic (32-bit word), the signer setting | a refusal sentence, or the signer ready to sign with its payment address | reads the passphrase at most once; refusals equal today's write refusals |

## Changed

| Name | Change |
| --- | --- |
| run packaged, run packaged with, run packaged via | take the packaged application in place of the registry application |
| run singular, run singular via | take the packaged application in place of the registry application |
| open write signer | same signature, expressed through open signer |

## Unchanged signatures

The shared invocation reader, the sources loader, the tracing set-up, `finish`, `stateWrite`, the last-resort handler
and the standard error probe.
