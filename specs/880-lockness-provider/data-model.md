# Data model

Issue: https://github.com/lambdasistemi/singular/issues/880

## Token path (replaces the history stream on the session)

- **path end**: either the checkpoint met (an output reference the caller gave, the newest one still on the chain), or
  the mint of the token when none is met.
- **path steps**: the transactions after the end, oldest first. Each step is a historical transaction as the replay
  consumes it today: its identity, its CBOR as received, the decoded transaction, every spent output, every reference
  output and every created output with its reference, and its script validity.
- Invariants: each step after the first spends the output holding the token that the previous step created; the first
  step spends the checkpoint met, or mints the token; every output in a step is the chain's bytes for that reference;
  the identity is the hash of the body as received.

## Session point

- A tip session holds no point; it records the point each answer states. A point session holds the point it was
  acquired at and names it in every request.
- The session binding the Koios client kept is removed where the stated point replaces it; where an export remains for
  importers it is listed in the pull request body.

## Refusal mapping

| haskell-lockness refusal | at acquisition | inside a session |
|---|---|---|
| unavailable point | named-point refusal | released-session read failure |
| wrong network | wrong-network acquisition refusal | the served-network read answers the network the refusal names; every other read is a backend read failure naming both networks |
| not covered | acquisition read failure keeping the reason | backend read failure keeping the reason |
| unavailable | acquisition read failure keeping the reason | provider-unavailable read failure; the reason is kept for library callers and withheld from what a command publishes |

A session at a named point refuses by name an answer stated at another point.

## Submission mapping

| haskell-lockness result | Singular result |
|---|---|
| submitted with id | accepted with the same id |
| rejected with the node's verdict | refused, with the verdict's text |
| not known with a reason | uncertain, with the reason |
| asked for another network | wrong network, before anything is sent |
