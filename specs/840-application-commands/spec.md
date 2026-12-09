# An application's own commands through Singular's packaged front door

Issue 840. This page is for the author of an application executable built on Singular, for the people who run such an
executable, and for the people who review the pull request.

## Story

As the author of an application executable, I write my program as one call to Singular's packaged front door with one
value that describes my application: the registry knowledge Singular already takes, what my application adds to a
registry's creation and fold, and my own commands, each declared once with its flags. A person running my executable
then gets, for my commands exactly as for Singular's: settings read from the command line, the environment and the
configuration file; the tracing flags and the log variable honoured; the passphrase asked once; help pages generated from
the declarations; a refusal said with my program's name, the command's usage and the hint, and exit status 2; and the last
resort handler for a failure no command reported.

As a person running that executable, Singular's own commands (registry inspect, registry create, the wallet commands and
submit) work in it as they work in `singular`.

As a person running `singular`, nothing changes: every help page, refusal, receipt and exit status is the same.

As the author of an application command that writes, I open the signer with one function Singular exports and get the
payer's address before my write starts, instead of writing the vault, passphrase and wallet sequence again.

Today an application with commands of its own composes these pieces again in its own executable, and each copy drifts:
one such executable accepts the tracing flags and ignores them, and never reads the log variable.

```mermaid
flowchart LR
    L[Command line, environment, configuration file] --> R[Singular's reader over Singular's and the application's declarations]
    R -->|refused| X[Program name, usage, hint, exit 2]
    R -->|help or version| H[Page generated from the declarations]
    R -->|Singular's command| S[Singular's runner]
    R -->|application command| A[The application's runner]
    S --> T[Tracer, provider, receipts, containment]
    A --> T
```

## Requirements

- **application commands run**: a command line naming an application command reaches that command's runner with the
  provider built from the composed tracer, after the environment and the configuration file filled the settings the line
  left out and the tracing flags were taken out and judged. Nothing in the application command's runner reads the
  tracing flags or the log variable itself.
- **flags declared once**: the flags an application command accepts are the flags of its declaration and nothing else.
  A flag that no command of the binary declares, or that the named command does not declare, is refused by name before
  any runner starts, with exit status 2.
- **help from the declarations**: the overview and every group page list the application's commands beside Singular's;
  each application command has a help page generated from its declaration; the version line names the application's
  program and version.
- **refusals name the program**: a refusal on an application binary starts with the application's program name, carries
  the usage of the command and the hint, and ends with exit status 2.
- **Singular's commands under an application**: in an application binary, each Singular command reads, runs and
  refuses as in `singular`, the program name aside; a flag only an application command declares is refused on a
  Singular command.
- **no shadowing**: an application command whose path is a path Singular already runs is refused when the binary is
  composed, with a sentence naming the path; it never replaces or hides Singular's command.
- **one application value**: the front door takes one value joining the registry application (name, executable, pin,
  decoder, holding rules), what the application adds to creation and fold (the host, whose fold contribution is the
  fold's application), and the application's commands. `singular` is this front door with the neutral value.
- **signer opened once**: one exported function takes the network and a signer setting and returns the signer ready to
  sign with its payment address, or the refusal sentence. For a vault it reads the passphrase once from its chosen source
  and opens the vault; the write commands' own signer opening is expressed through it, with the same refusals.
- **singular unchanged**: with the neutral value, every help page, refusal, receipt and exit status of `singular` is
  byte-identical to the base. The help snapshots and parser corpora of the off-chain suite pass unchanged, and the
  open-datum suite passes unchanged.

## Rejection behaviour

| Line | Result |
| --- | --- |
| an application command with a flag its declaration does not have | refused by name, exit 2, no runner started |
| a Singular command with a flag only an application command declares | refused by name, exit 2 |
| a path that is neither Singular's nor the application's | refused as not a command, with the nearest command hint |
| an application declaring a path Singular runs | refused when composed, naming the path |

## Non-goals

- The open-datum executable keeps its own composition: it replaces Singular's command set instead of adding to it, so
  moving it onto this front door changes its command set and is separate work.
- No new Singular command, and no change to what any existing command does.
- The application side (an application executable rewritten onto this front door) is separate work in its own
  repository.
