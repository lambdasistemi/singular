# Read transactions by their exact ids through the session

Issue: https://github.com/lambdasistemi/singular/issues/852

## Story

As an application that holds a transaction id (for example the booking
transaction a fold spent, whose minted tags the fold then burned), I read that
transaction through the ledger-provider session and get its complete bytes, the
decoded transaction and its script-validity flag. If the provider's archive
does not hold it I am told so, by id, and that is never presented as proof that
the transaction does not exist. A malformed answer from the provider is a named
refusal, never a transaction. I never need a Koios client to do this.

The token-path read cannot serve this case: it starts from the one live output
holding a token and refuses once the token has been burned.

## Requirements

- several-ids-in-asked-order: one call takes a non-empty list of ids and answers
  one entry per asked position, in the asked order. An id asked twice is
  answered at both positions.
- held-transaction-served: for an id the archive holds, the entry carries that
  id, the complete transaction bytes, the bytes decoded, and the script-validity
  flag the bytes carry. The decoded transaction's id is the asked id.
- not-held-is-not-absence: for an id the archive does not hold, the entry says
  the archive does not hold that id. The name and the documentation say it is
  not a proof of absence. It is an entry, not a refusal, and it never fails the
  other entries of the same call.
- malformed-answer-refused: when the provider's answer has the wrong number of
  entries, carries a body that is not the asked id's, or carries bytes that do
  not decode as a Conway transaction, the whole read refuses by name. No entry
  is returned.
- read-failures-named: a provider refusal, an unavailable provider and a
  released session refuse the read the way the token-path read refuses them.
- one-backend-interface: the read goes through haskell-lockness's existing
  transaction read. No Koios client code is added to Singular; Koios is named
  only where the provider is constructed.
- wrappers-carry-the-read: every wrapper and every construction of a session
  (trace wrapper, chained view, session evidence, test stubs, fixtures) carries
  the read. The trace wrapper records it under the name `transactions`.
- burned-token-read-on-devnet: on a development network, a transaction that
  minted a token later burned is read by its id through the session, and an id
  no transaction has is answered not held.
- documented: the chain-provider page and the module documentation name the
  read, its order, duplicates and the not-held meaning.

## Model position

Below. No Lean definition covers provider reads. The read supplies ledger facts
and changes no transition, refusal or registry effect. The requirements above
are bound to tests only.

## Out of scope

Resolving the read transaction's spent or referenced outputs (that is the
token-path read). Walking a burned token's path. Any change to another read.
A Lockness change: a missing or defective seam read goes to the desk.
