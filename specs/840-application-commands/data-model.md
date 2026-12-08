# Data for application commands

Issue 840. Follows [the modules model](modules-model.md).

## The packaged application

| Field | What it holds | Rule |
| --- | --- | --- |
| program | the program's name, one-line summary, version and overview footer | names refusals, help pages, the version line and the last-resort handler |
| registry application | the existing registry application value (name, executable, pin, decoder, holding rules) | unchanged type |
| host | the existing host of the state commands (scripts, creation steps, fold contribution) | the fold contribution is the fold's application value |
| commands | the application's commands, in the order the overview lists them | no two share a path; none has a path Singular runs |

The neutral packaged application: Singular's program, the neutral registry application, the neutral host, no command.

## An application command

| Field | What it holds | Rule |
| --- | --- | --- |
| path | the group words above the command, then its name | a group word may be one of Singular's groups; the full path is not one of Singular's commands |
| declaration | the existing leaf declaration: summary, description, settings shape, positional word, environment, examples, notes | its settings shape is the only list of the flags the command accepts |
| reading | from the filled command line to a refusal or a run | pure: no file, terminal, environment or provider is touched |
| run | from the composed provider environment to an exit status | its receipt and exit status are its own; containment is the front door's |

## State rules

- The flags the binary reads are Singular's plus every flag an application command's settings shape names.
- A Singular command refuses a flag only an application command declares, as it refuses any flag outside its own.
