# Functions: signatures that change

Issue 849. Follows [the data model](data-model.md).

## New

| Name | Arguments | Result | Constraint |
| --- | --- | --- | --- |
| inspect bundle | the chain view, the decoded bundle | the report | pure, total; an unresolved input fails the checks that need it |
| read bundle chain view | the session, the decoded bundle | a read failure, or the chain view | reads only through the session |
| report passes | the report | a truth value | pure |

## Changed

| Name | Change |
| --- | --- |
| the command type and its reading | one more command |
| the program declaration | one more leaf |
