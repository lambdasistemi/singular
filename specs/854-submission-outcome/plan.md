# Plan for issue 854

## Approach

The Koios client already knows how many attempts a submission took and retries a submission only when no answer arrived.
So a refusal answering an attempt after the first follows an unanswered attempt. The client reports that case as its own
outcome, with the refusal text and the attempt count. The ledger provider's submission result gains the matching outcome,
and the accepted outcome's id is compared with the submitted id where the result is turned into a report. The session's
report maps the new outcome to the class it already uses for "no answer".

## Live boundaries

- The Koios client's submission (`Singular.Provider.Koios.Client.submitTx`) and the provider over it
  (`Singular.Provider.Koios.Provider`).
- The ledger provider's result type (`Singular.Registry.LedgerProvider.SubmitResult`).
- The journalled submission in `Singular.CLI.Session` and the submit command in `Singular.CLI.Submit`.
- The development network provider (`offchain/devnet`), the test stand-ins, open-datum's callers and its refusal harness.

## Slice

One slice, "submission outcome": failing proofs first (a refusal after an unanswered attempt, an accepted answer naming
another id, each failing on the base), then the change, then every provider and caller.

## Constraints

- Plain language in code, comments and messages; no process words or issue numbers in shipped code.
- Help snapshots, parser corpora and documented flags do not change: no flag is added.
- The conformance suite and the rendered docs are touched only if a page names the submission outcomes.
