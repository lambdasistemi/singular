# A submission whose outcome is not known is never reported as refused

Issue 854. This page is for the person who submits a Singular transaction, for the authors of applications that report
submissions to their users, and for the people who review the pull request.

## Story

As the holder of a wallet, I submit a signed transaction through Singular. The provider gets no answer to the first
attempt, so it sends the same transaction again, and the second attempt is refused because its inputs are already spent.
The first attempt may have reached the chain. Singular tells me the outcome is not known and names the transaction id, in
the words and with the status it already uses when no answer arrived. It never tells me the transaction was refused,
because a person told "refused" submits again and may pay twice.

As the same person, when the provider answers "accepted" but names a transaction id other than the one I submitted,
Singular does not report my transaction as accepted. It tells me the outcome is not known and names both ids.

As the author of an application built on Singular (cardano-keri), I read these outcomes from Singular's submission result
and stop keeping my own submission path to get them.

```mermaid
flowchart LR
    S[Signed transaction] --> A1[Attempt 1: no answer]
    A1 --> A2[Attempt 2: refused]
    A2 --> U[Outcome not known: may or may not be on chain]
    S --> B[Answer: accepted, other id] --> U
    S --> C[Answer: accepted, same id] --> OK[Accepted]
    S --> D[First answer: refused] --> R[Refused by the ledger]
```

## Requirements

- **refusal after an unanswered attempt is uncertain**: when an attempt of a submission got no answer and a later attempt of
  the same submission is refused, the submission result says the outcome is not known, with the refusal's text and the
  number of attempts. The command reports it as it reports a submission with no answer (same exit status, same
  "may or may not have been accepted" class, journal entry `submit-unknown`), never as a ledger refusal.
- **a refusal at the first answer stays a refusal**: a refusal answering the first attempt is reported as today.
- **the returned id is checked**: an accepted answer carries the id the provider returned. When it equals the submitted id the
  submission is accepted as today; when it differs, the outcome is not known and the report names both ids.
- **attempts in the trace**: the provider trace of a submission names how many attempts it took.
- **every provider and caller follows**: every provider of Singular's interface (the Koios provider, the development
  network provider, the test stand-ins) and every caller (Singular's commands, open-datum) handles the new outcome; no
  caller reads it as accepted or as a ledger refusal.
- **singular unchanged elsewhere**: a submission accepted at the first attempt, a refusal at the first answer and a
  submission with no answer at all keep their status, text, journal entry and receipt.

## Not in this change

- Following a redirect posts the submission twice and counts one attempt: issue 819, the transport beneath this. Redirects are
  not added to the result or the trace here.
- Whether the uncertain transaction reached the chain is not looked up here; the existing confirmation and recovery commands
  answer that.
