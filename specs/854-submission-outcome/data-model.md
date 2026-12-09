# Data model for issue 854

- **Client submission outcome**: accepted with the returned id; refused at the first answer with the server's text; refused
  after an unanswered attempt, with the server's text and the number of attempts (at least two).
- **Provider submission result** (`SubmitResult`): the existing accepted (returned id), refused, failed and wrong-network
  outcomes, plus uncertain: the reason in words (the refusal text and the attempt count). Uncertain means the transaction
  may or may not be on chain.
- **Invariant**: refused means the ledger refused the transaction and it is not on chain through this submission. A
  refusal that cannot exclude an earlier attempt's landing is uncertain, never refused.
- **Invariant**: accepted is reported only when the returned id equals the submitted id.
