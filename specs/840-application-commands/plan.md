# Plan for application commands in the packaged front door

Issue 840. Follows [the specification](spec.md).

## Class

Changes behaviour: a new public interface of the command-line library and a new capability of the front door. Singular's
own commands keep their behaviour; that half is shown by unchanged suites.

## Strategy

The front door already reads a whole command line through the shared invocation reader, over a binary description (its
program declaration, the flags it reads and its retired variables). The application's declarations are added to that
description: its commands join Singular's program declaration, and the flags they declare join the flags the binary
reads. Singular's command reading runs first; a path it does not run goes to the application's command reading.

An application command is declared once: where it stands in the command tree, its declaration (summary, description,
settings shape, positional word, examples, notes), and how its filled settings become a run. The flags it accepts are
derived from the settings shape of its declaration.

The front door's one value carries the registry application, the host and the commands. The neutral value is Singular's
program with the neutral registry application, the neutral host and no command, so the `singular` binary is unchanged.

The signer opening of the write commands becomes one exported function; the write path calls it.

## Constraints

- The reading stays free of effects: every refusal happens before anything is read or submitted.
- Tracing set-up keeps its containment: nothing it does changes a receipt, a journal, an outcome class or an exit status.
- No change to the help snapshot fixtures, the parser corpora, or the open-datum suite.
- The registry library does not learn about the command line: the joined value lives in the command-line library.
- Each build or test runs in a named, memory-capped scope.

## Slice

One slice, one pull request: the joined value, the application commands in reading, help and dispatch, the exported
signer opening, and the checks below.

Checks the slice adds, in the off-chain suite (run by the hosted `cage-tests` job):

- a stand-in application with one reading and one writing command, run through the packaged front door with an
  in-memory provider: its command reaches its runner with the environment and the configuration file applied, its trace
  flags honoured, and its log variable read;
- its refusals (a flag outside its declaration, a flag of the application given to a Singular command, an unknown
  path) with their texts and exit status 2;
- its help pages and version line from its declarations;
- a declaration colliding with a Singular path refused when composed;
- the exported signer opening against a sealed vault fixture: the address equals what `wallet address` prints for the
  same vault and network, a wrong passphrase gives the same refusal the write commands give today.
