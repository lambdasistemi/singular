# The registry protocol

An application needs a permanent, unique key. Its controller wants to change the data held under that key, and a reader wants to know which output currently holds it. Singular records registration and permanent termination. The application controls the payload and authorizes changes to its holding.

```mermaid
sequenceDiagram
    participant A as Application controller
    participant Q as Pending request
    participant F as Independent folder
    participant R as Registry state
    participant H as Application holding
    A->>Q: Book approved registration for a key
    F->>R: Fold public request and register key
    R->>H: Deliver active token and initial datum
    A->>H: Update payload under application rules
    A->>Q: Move active token into a termination request
    F->>R: Fold request, burn token and retire key
```

A booking can wait, expire, or lose a race with another booking. The successful registration fold delivers the active token. An application update spends the holding while the registry state stays in place. Booking termination moves the active token out of the live holding. The next successful fold permanently reserves the key.

## Choose the operation

| You want to | Use | Observe |
| --- | --- | --- |
| Register a key in open datum | Book with `open-datum insert`, then fold | The booking receipt names a pending output. After the fold the key has a live holding. |
| Read current state | `singular registry inspect` or `open-datum inspect` | The neutral reader identifies custody. Open datum also decodes the live payload or recognizes pending termination. |
| Change the payload | `open-datum update` with the controller's wallet | The successor holding carries the same active token and its new payload. |
| End a key permanently | `open-datum terminate`, then fold | The booking donates the protected deposit. The fold burns the active token. A later registration cannot revive the key. |

[Run the commands](registry-commands.md), [follow the terminal transition](retirement.md), or [inspect a recorded run](demo1.md). The [consumer conformance record](consumer-conformance.md) identifies the model, measured revision and outstanding comparisons. The [validator reference](onchain-api-reference.md) describes the on-chain registry modules.

The [creation cost measurements](creation-cost.md) compare separate recorded builds (0.16.0 and 0.17.0). Each row belongs to its recorded blueprint and publication set.
