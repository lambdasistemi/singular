# A submission says how it was sent, and an uncertain refusal stays uncertain

Issue 854. For the person who runs a Singular command that submits, for the authors of applications that send their
transactions through Singular's submit core (cardano-keri among them), and for the reviewers of the pull request.

## Story

As an operator, I run a Singular command that submits a signed transaction through the Koios provider. The provider's
first request gets no answer, the transport sends the identical bytes again, and the second request is answered with a
refusal (for example "inputs already spent", because the first request did reach the node). Today the command reports a
ledger refusal and journals `rejected`. I want the command to say the outcome is uncertain, journal `submit-unknown`, and
tell me how many requests were sent, so that I check the chain before spending the inputs again instead of believing the
node refused my transaction.

As an operator, the provider answers my submission accepting a transaction id that is not the one I signed. I want that
reported as a named refusal carrying both ids, never as an acceptance of mine.

As an operator, the provider answers my submission with a redirect. I want the result to say so, with the status and the
location named, and I want the signed bytes not to be sent to that location.

As the author of an application calling `submitBuilt`, I read the number of requests sent, the redirect and the returned
id from the submission result and the journal, instead of carrying my own Koios submission code.

## Requirements

- **attempts are requests sent**: the submission result carries the number of requests that left for the provider, the
  answered one included. An attempt the transport starts with no time left sends nothing and is not counted.
- **unanswered attempts are recorded**: the result says whether any attempt went unanswered before the final one.
- **an uncertain refusal stays uncertain**: a refusal, or an answer that cannot be used, that follows an unanswered attempt
  is reported as uncertain: the session journals `submit-unknown`, the trace says transport failure, the command reports
  `Partial`, never `LedgerRefusal`; `singular submit` reports the body as uncertain, never as `ledger-refusal`. A refusal
  with no earlier unanswered attempt keeps today's ledger-refusal report.
- **the returned id is checked**: an acceptance naming the submitted id is an acceptance. An acceptance naming another id is
  a named refusal carrying both ids; the session journals it as `rejected` with both ids and never waits for
  confirmation of either.
- **a redirect is recorded, not followed**: a redirect answer to a submission ends that submission after one request; the
  result names the status and the location; no request goes to the location; reads keep following redirects.
- **the journal carries the evidence**: the session's journal entry for a submission names the attempts, whether any went
  unanswered, the redirect when there was one, and the returned id when it differs.
- **every provider fills it**: the devnet provider, the Koios provider, the private facade and every stub report one
  attempt and no redirect unless their transport says otherwise.

## Non-goals

- The signed-bundle receipt's evidence fields (issue 835's lane): this ticket changes only how `singular submit`
  classifies an uncertain refusal, not the receipt's layout.
- The classification of a submit service that cannot reach its node (issue 836, PR 837). This ticket composes with its
  `SubmitUndelivered` result when that lands first; neither replaces the other.
- Resubmission. An uncertain outcome never authorizes an automatic resubmission (constitution VII.5).

## Lean position

Below the model. The Lean model does not describe submission transport, attempts or provider answers; no transition,
refusal or state effect of the model changes. Constitution VII.5 ("uncertain submission ... MUST NOT be relabelled a
ledger refusal") is the governing rule, and today's code breaks it. Declared uncovered: no Lean statement covers the
submission result; the evidence is executing tests at the transport, provider and session boundaries.
