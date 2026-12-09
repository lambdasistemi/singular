# Read a transaction by its exact id through the session

Issue: https://github.com/lambdasistemi/singular/issues/852

## Story

As an application that knows a transaction id (for example the minting
transaction named by a mint record), I read that transaction through the
ledger-provider session and get its complete bytes, the decoded transaction and
its script-validity flag, or a named refusal; I never need the Koios client to
read a known transaction.

## Requirements

- exact-id-served: for an id the provider knows, the session returns exactly
  one transaction whose id is the asked id; its bytes decode to the returned
  transaction and the transaction's body hashes to the asked id.
- unknown-id-refused-by-name: for an id the provider does not know, the read
  refuses with `MissingTransaction <asked id>`; it never returns another
  transaction and never succeeds empty.
- mismatched-body-refused: when the backend serves bytes whose body hashes to a
  different id, or that do not decode, the read refuses by name; it never
  returns them.
- validity-carried: the returned validity flag is the backend's flag for that
  transaction, not a default.
- every-implementer-answers: the Koios provider, the private facade and the
  synthetic raw-chain ledger answer the read; test stubs and wrappers carry it.
- read-is-traced: the provider trace wrapper records the read under the name
  `transaction`, like every other session read.
- released-session-refused: a read through a released session refuses exactly
  as the other session reads do.

## Model position

Below. No Lean definition covers provider reads; the read supplies ledger facts
under the fold and changes no transition. The contract above is bound to tests
only and is declared uncovered by the model.

## Out of scope

Reading several ids in one call; resolving the transaction's inputs or
reference outputs (that is `history`); spent-versus-unknown outputs (#853);
live-output batch reads (#851); the live Koios client (#389).
