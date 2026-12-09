# Plan for bundle inspection in Singular

Issue 849. Follows [the specification](spec.md).

## Class

Changes behaviour: a new command. Every other command is unchanged.

## Strategy

The inspection exists in lambdasistemi/cardano-keri (`offchain/bundle-inspection/`, its executable and its tests, at
that repository's `origin/main`). It depends only on the ledger, the transaction tools, Singular's bundle decoding and
Singular's Koios client. It moves into Singular's library as the pure checks over a chain view, plus a reader that fills
that view through the ledger provider's session. A new command reads the bundle and the provider settings, runs the reader
and the checks, and prints the report. The tests move with it and run in the off-chain suite. The failure controls of
the original executable become tests.

The command is `singular bundle-check BUNDLE`, at the top level beside `submit`. It takes the provider settings `submit`
takes, and an optional report file.

## Open point the writer settles first

The original tells an output the chain never held from one already spent, through Koios. If the ledger provider's
session cannot tell the two apart, the writer files a question before changing the provider. Changing the provider
reaches every provider consumer (open-datum, conformance, node confinement).

## Constraints

- No KERI vocabulary in Singular. The registry tree names no application.
- Each build or test runs in a named, memory-capped scope.

## Slice

One slice, one pull request: the library module, the provider reader, the command with its declaration and help, the
tests including one failing control per check, the documented command surface and the help snapshots.
