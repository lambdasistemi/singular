# Tasks

Issue: https://github.com/lambdasistemi/singular/issues/880

## adapter-package

- [ ] adapter-reads: tip and point sessions over a haskell-lockness provider, every read mapped
- [ ] adapter-refusals: expired-view and refusal mapping with recorded exchanges
- [ ] adapter-submission: submission through the haskell-lockness submitter, results mapped
- [ ] adapter-walk: the walk capability with resolved outputs, recorded checkpoint and no-intersection cases
- [ ] adapter-script-registration: the script-registration read, as the open decision is answered

## cutover

- [ ] session-walk-field: the session's history read replaced by the walk capability, wrappers and stubs moved
- [ ] replay-by-walk: registry replay and the staged view read the token path
- [ ] construction-sites: every construction site builds the adapter over haskell-lockness Koios
- [ ] facade-serves-lockness: the development network's facade answers every call the adapter makes
- [ ] delete-koios-client: Singular's Koios client, submission client, probe and every reference removed

## evidence-and-docs

- [ ] preprod-replay-comparison: read-only live replay comparison recorded with command and output
- [ ] provider-docs: provider documentation describes the haskell-lockness interface
- [ ] changed-exports-listed: every changed export listed in the pull request body
