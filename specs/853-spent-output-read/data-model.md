# Data model

- **OutputStatus** (new, three cases):
  - live: carries the full ledger output;
  - spent: carries the full ledger output as created and the consuming transaction id;
  - unknown: carries nothing.
- **ReadFailure** gains one case: the consumer of a spent reference could not be named; carries the
  reference.
- Answer: a list of (reference, OutputStatus) pairs, same length and order as the nonempty request,
  under the session's evidence wrapper.
Invariant: an answer's references equal the request's references position by position.
