# Tasks

Issue: https://github.com/lambdasistemi/singular/issues/880

## adapter-package

- [x] adapter-reads: tip and point sessions over a haskell-lockness provider, every read mapped
- [x] adapter-refusals: expired-view and refusal mapping with recorded exchanges
- [x] adapter-submission: submission through the haskell-lockness submitter, results mapped
- [x] adapter-walk: the walk capability with resolved outputs, recorded checkpoint and no-intersection cases
- [x] adapter-script-registration: the script-registration read, as the open decision is answered

## cutover

- [x] session-walk-field: the session's history read replaced by the walk capability, wrappers and stubs moved
- [x] replay-by-walk: registry replay and the staged view read the token path
- [x] construction-sites: every construction site builds the adapter over haskell-lockness Koios
- [x] facade-serves-lockness: the development network's facade answers every call the adapter makes
- [x] delete-koios-client: Singular's Koios client, submission client, probe and every reference removed

## evidence-and-docs

- [x] preprod-replay-comparison: read-only live replay comparison recorded with command and output
- [x] provider-docs: provider documentation describes the haskell-lockness interface
- [x] changed-exports-listed: every changed export listed in the pull request body
