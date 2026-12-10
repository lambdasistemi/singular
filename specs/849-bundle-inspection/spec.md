# Check an unsigned bundle against the chain before signing it

Issue 849. This page is for the person who signs a Singular bundle with an external wallet, for the authors of
applications that hand bundles to external signers, and for the people who review the pull request.

## Story

As the holder of an external wallet, I am handed the unsigned bundle a Singular command staged. Before I sign it, I run
one Singular command on the bundle with the same chain settings `submit` takes. It reads the chain through Singular's
ledger provider and checks every transaction of the bundle, in the bundle's order, with what earlier transactions of the
bundle create laid over the chain. It prints one JSON report: what it read, the numbers behind every check and each
verdict. It exits 0 when every check of every transaction passes and 1 when one fails. It opens no key and sends
nothing. A line it cannot read is refused with exit status 2, as every Singular command refuses.

As the author of an application, I stop carrying my own copy of this inspection, and I call Singular's command instead.

```mermaid
flowchart LR
    B[Unsigned bundle] --> I[Singular's bundle inspection]
    C[Chain through the ledger provider: tip, parameters, named outputs] --> I
    I --> R[JSON report: reads, numbers, verdicts]
    R -->|all pass| S[Exit 0: sign it]
    R -->|one fails| F[Exit 1: do not sign]
```

## Requirements

- **the ten checks**: inputs resolved, inputs unspent, minimum fee, script integrity, signed size, execution budget,
  collateral, balance, payer, validity, each with the meaning issue 849 states. A check that cannot be computed because
  an input is not resolved fails; it is never skipped.
- **bundle order**: a transaction may spend what an earlier transaction of the same bundle creates; those outputs are laid
  over the chain in the bundle's order and are not read from the chain.
- **through the provider**: every chain read goes through Singular's ledger provider and session, never a Koios client
  directly.
- **report and statuses**: one JSON report on standard output (and to a file when asked); 0 when every check passes, 1
  otherwise, 2 for a refused line; no key opened, nothing submitted.
- **every check can fail**: for each of the ten checks, a test makes that check, and no other, fail on an altered bundle
  or chain view; the controls are in the test suite, not in the shipped command.
- **declared like every command**: the command has a help page, a usage line, an entry in the overview and in the
  documented command surface, and is read by the shared invocation reader with the environment and the configuration
  file.
- **singular unchanged elsewhere**: every other command's help, refusals, receipts and statuses are unchanged; the help
  snapshots change only by the new command's entries.

## Decisions open to review

- Where the command stands: beside `submit`, at the top level, because it takes a bundle and the chain settings and no
  key, as `submit` does. The command's name is recorded in the plan.

## Non-goals

- The checks a particular application's journeys make on its own receipts (counts of refusals, window bounds stated in a
  receipt) stay with that application.
- Removing the copy in the application's repository is separate work there.
