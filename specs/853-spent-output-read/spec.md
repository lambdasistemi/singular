# Live, spent or unknown: one provider read over output references

Issue 853. Model position: **Below**. The accepted Lean model contains no provider read and no chain
index; no Lean declaration binds this read, and it is declared uncovered by Lean. It changes no
registry transition, validator, script hash or transaction builder.

## User story

As the cardano-keri bundle inspector, before a bundle is signed I give the provider every input,
reference input and collateral its bodies name, and for each I see one of three answers: the output is
live, with its content; the output was spent, with its content and the transaction that consumed it;
or this provider does not know the reference. I then report "already spent by T" and "unknown to the
provider" as different findings, through Singular's provider interface and with no Koios-specific
code of my own.

## Requirements

- **every-reference-answered-in-order**: one answer per asked reference, in the order asked; a
  reference asked twice is answered twice. One unknown or spent reference never refuses the read.
- **live-answer-carries-content**: an unspent output answers live with the full ledger output, equal
  to what the existing exact-reference output read returns for it.
- **spent-answer-carries-content-and-consumer**: a spent output answers spent with the output exactly
  as its producing transaction created it and the id of the transaction that consumed it (as an
  input of a valid transaction, or as collateral of a transaction whose scripts failed).
- **spent-names-its-consumer-or-refuses**: a provider that sees a reference is spent but cannot name
  its consumer refuses the read with a named read failure carrying that reference. It never answers
  spent without a consumer, and never answers unknown for an output it knows is spent.
- **unknown-is-not-absence**: unknown means this provider does not know the reference (its producing
  transaction is not known, or the index is past that transaction's outputs). It is never presented
  as "not on chain".
- **backend-failure-is-named**: transport or decoding failures are named read failures, never one of
  the three answers.
- **chained-view-sees-staged-transactions**: through the chained view, a reference consumed by an
  earlier staged (unsent) transaction of the run answers spent by that transaction, with its content;
  a reference created by a staged transaction and not consumed by one answers live; any other
  reference answers as the underlying session does.
- **answer-is-evidenced-and-traced**: the answer carries the session's evidence like every other read
  and the provider trace records the call.
- **existing-reads-unchanged**: the existing output reads, including the refusal of a missing exact
  reference, keep their behaviour.
- **every-adapter-agrees**: the backend contract suite shows the three answers on every adapter it
  runs: the in-memory adapter and the generated development chain served through the private facade
  and the shared Koios wire, including the external development chain variant.
- **koios-fields-are-real**: every Koios response field the implementation depends on is shown in a
  response recorded from the public Koios service (a read, no chain write), decoded by the shipped
  wire code; the private facade serves the same fields.

## Rejections

Backend failure, an unreadable or inconsistent provider answer, and a spent output whose consumer
cannot be named are each a named read failure. A released session refuses as every read does.

## Out of scope

The bundle checking command of issue 849 adopting this read; the live paging client of issue 389; the
batched live/missing read of issue 851 (shares no result type unless the desk rules otherwise).
