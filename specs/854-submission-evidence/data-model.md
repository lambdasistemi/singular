# Data model

## Submission (LedgerProvider)

What one submission came to and how it was sent.

| field | meaning | invariant |
|---|---|---|
| attempts | requests that left for the provider, the answered one included | at least 1 whenever a request left; 0 only when none did |
| unanswered | whether an attempt before the final one got no answer | false when attempts is 1 |
| redirect | the redirect answered to the submission: status and location (slice 2) | present only for a 3xx answer; nothing was sent to the location |
| result | the existing outcome (`SubmitResult`) | see below |

## SubmitResult, changed meanings

| outcome | when |
|---|---|
| accepted (id) | the provider accepted and named the submitted id |
| accepted another (submitted, returned) | the provider accepted and named a different id: a named refusal, never an acceptance |
| refused (text) | the provider's refusal with no earlier unanswered attempt |
| uncertain (text) | a refusal or unusable answer after an unanswered attempt: may have reached the node |
| failed, wrong network, undelivered (PR 837) | unchanged |

Representation (one record wrapping the outcome, or fields on the outcomes) is the commit owner's choice provided every
row above is observable by a consumer through `submitTx` and journaled by the session.
