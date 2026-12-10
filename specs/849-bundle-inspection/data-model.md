# Data for bundle inspection

Issue 849. Follows [the modules model](modules-model.md).

| Value | What it holds | Rule |
| --- | --- | --- |
| chain view | the tip, the live protocol parameters, every output the bundle's bodies name that the chain holds, and which of them are spent | read once per run through one session |
| finding | a check's name, its verdict and the numbers behind it | one per check per transaction, ten per transaction |
| transaction report | the transaction id and its findings | in the bundle's order |
| report | the reads made and the transaction reports | rendered as one JSON value; passes when every finding passes |

The check names are the ten of issue 849, spelled as there.
