# Replaying preprod registries: base and candidate agree

Requirement: replaying a preprod registry through the adapter gives the same registry state as the replay at the base.
Read-only: the public preprod service, no key, no signing, no submission. Base: `d38aca66e` (the Koios client). Candidate:
`78c444763` (the haskell-lockness adapter). Both are built from their own tree with the same toolchain.

## What was searched, and what replays

The replay engine is `Singular.State.Lineage.registryTrieState` (the registries of the current contract) and
`Singular.Registry.TrieState.Lineage.lineageTrieStateObserved` (the older line, which the manifest registry belongs to). Registries
looked at:

| registry | how it was found | the packaged command (`singular registry inspect`) at the base | whole replay |
|---|---|---|---|
| the manifest `docs/preprod.json` (policy `8ac9562f…`, token `bb41081f…`) | the manifest | refuses: `unknown-state-policy` | **refused**, identically on both (below) |
| `499291db….9e77ecf9…` (demo recording, v0.17.0), `….f82a1878…` (v1.0.0 demo take), `….16c036e2…` | the demo repository and the docs | unavailable: the registry's locator was not found | not replayable by the current contract |
| four of the six tokens under state policy `f2eda709…` (the policy of the current release table) | Koios `policy_asset_list` | unavailable: the registry's locator was not found (they are not state tokens) | no state output recognised |
| `f2eda709….ebec1270…` and `f2eda709….fb8dd058…` | the same listing | refused: `locator-foreign-application` (the locator names an application the release table does not publish) | **replay accepted**, identical on both (below) |

The two registries of the last row are the replayable preprod registries of the current contract that exist; the shipped
command stops at the application check before replaying them, so the replay comparison below calls the library replay on both
trees, with the state output and root read the way the reader reads them (the live holding of the token and its datum's root).

## How the programs were built and run

Every command below is the one that was run, taken from the session record; the scratch directory is `$T/scratch` with
`T=/code/.lanes-tmp/keri-m1/singular-880/commit-owner`, and every compile ran under `systemd-run --user --scope -p MemoryMax=…
-p MemorySwapMax=0 timeout …`. The base tree is a detached checkout of `d38aca66e` at `$T/base-tree`; the candidate tree is the
repository worktree at the head named above. The sources in this folder are the final ones that were compiled.

History programs (`replay-compare-base.hs.txt`, `replay-compare-candidate.hs.txt`), compiled from `offchain/` of each tree:

```
nix develop --quiet -c cabal exec -O0 -- ghc -O0 -XGHC2021 -XPackageImports -outputdir $T/scratch/cand-o -o $T/scratch/compare-candidate $T/scratch/CompareCandidate.hs   # candidate tree
nix develop --quiet -c cabal exec -O0 -- ghc -O0 -XGHC2021 -XPackageImports -outputdir $T/scratch/base-o  -o $T/scratch/compare-base      $T/scratch/CompareBase.hs        # base tree
./compare-<base|candidate> https://preprod.koios.rest/api/v1 <policy hex> <name hex>      # from $T/scratch
```

Replay programs (`replay-whole-*.hs.txt` and `replay-state-*.hs.txt`). The package environment of each tree was captured from
`cabal exec` and two lines were removed so the library sources could be compiled in, hidden modules included:

```
cd offchain   # candidate tree, then base tree
nix develop --quiet -c cabal exec -O0 -- bash -c 'cp "$GHC_ENVIRONMENT" $T/scratch/<cand|base>.env'
grep -v 'base16-1.0-\|package-id singular-registry' $T/scratch/<cand|base>.env > $T/scratch/<cand|base>2.env
EXT="-XGHC2021 -XPackageImports -XDerivingStrategies -XDuplicateRecordFields -XOverloadedStrings -XRecordWildCards -XStrictData"
nix develop --quiet -c ghc -O0 $EXT -package-env $T/scratch/<cand|base>2.env -ilib -ikoios-http/src \
  -outputdir $T/scratch/<rcand-o|rbase-o> -o $T/scratch/<name> $T/scratch/<source>
```

with `<name>` and `<source>` being `replay-candidate` from `ReplayCandidate.hs`, `replay-base` from `ReplayBase.hs`,
`replaystate-candidate` from `ReplayStateCandidate.hs` and `replaystate-base` from `ReplayStateBase.hs` (the `replay-whole-*` and
`replay-state-*` files here). The base programs are compiled from `offchain/` of the base tree against `base2.env`, the candidate
programs from `offchain/` of the candidate tree against `cand2.env`.

Runs, from `$T/scratch`, each as `./<name> https://preprod.koios.rest/api/v1 <policy hex> <name hex> [corrupt-root]` with a timeout of
900 s and the shell function `run` that wrote the `# <side> <time> <argument>` header lines kept in the `*-runs.txt` files:
`replay-<side>` for the manifest registry, `replaystate-<side>` for the two registries of policy `f2eda709…`, in the order
base, candidate, base (control: base, candidate). The packaged command was run as printed in the header lines of
`replay-packaged-command-runs.txt`, with `timeout 300`, its output through `jq -S -c 'del(.sessionEvidence)'`.

What is not recorded: the shell history is not kept apart from the session record, so the compile of the first, rejected versions of
the sources (they failed to compile on name clashes and were edited) is not in this folder; only the commands of the final builds
above are.

## Comparison 1: the two replayable registries

Each program (`replay-state-base.hs.txt`, `replay-state-candidate.hs.txt` beside this file; renamed so no formatter reads them)
builds its provider the way the shipped command does, opens a session at the latest point, reads the token's live holding,
decodes its root, selects `TrieSelection identity point root`, replays with `registryTrieState` and prints: the selected state
output, the observed root, the replayed trie's root and coverage, the genesis, every fold, every key and its leaf state, and
whether the replay was accepted.

Runs (`replay-state-runs.txt`): base, candidate, base again, for each registry, one to seven seconds apart:

| registry | state output | root (observed = replayed) | genesis | folds | keys | leaf | runs equal |
|---|---|---|---|---|---|---|---|
| `ebec1270…` | `e5e998fc…#0` | `171a8b15f39f33f4…` | `0359540c…` | 1 | 1 | active | base, candidate, base: identical (SHA-256 of the printed lines `7353728133b0…` each) |
| `fb8dd058…` | `c9c1730d…#0` | `23815001421858fd…` | `dba1639f…` | 1 | 1 | active | base, candidate, base: identical (`f3348a08aad7…` each) |

Observed: the first and the last base run, with the candidate run between them, selected the same state output and the same root.
That is three observations of the service's view of the tip, a few seconds apart; a service that lags behind the chain could hide a
transaction that landed in between, so this shows agreement, not that the registry did not move. Full output is in
`replay-state-runs.txt`.

Control that reaches the replay: the same programs with the first byte of the root changed before the selection
(`replay-state-control-runs.txt`): both sides refuse with `StaleState … (StaleRoot …)` for both registries, identical on both
(SHA-256 `460f4c7878f9…` and `6ec9fbacd2ba…`). So the programs do reject a wrong root, through the replay.

## Comparison 2: the manifest registry (`docs/preprod.json`)

Policy `8ac9562f5fb6be9b9b913ae2ad2cc1d9e038f7f7039256f1ac9f7a62`, token
`bb41081f54d9c2cad883dbefe690affb0db49cff800e7574822fd1f57d76e778`. It belongs to the older line and does not replay under the
current library on either tree:

- the token's whole history (`publicHistory`): 32 resolved outputs, 5 transactions with the same ids in the same order, equal on both
  (section "History of the manifest registry" below);
- selection: the same state output `c8c5be03…#0` and the same observed root `b203676f…` on both;
- the replay of that selection: refused identically on base, candidate and base again, the same text:
  `UndecodableRequest … (Just 03933597c0fd71f2…) (ActionCount 1 0)` (SHA-256 of the printed output `d6452f5f84990e…` each);
- control reaching the replay: the root with its first byte changed is refused `StaleState … StaleRoot` identically (`0d454c68408f63…`).
Raw runs: `replay-preprodjson-runs.txt`, `replay-preprodjson-control-runs.txt`; programs `replay-whole-base.hs.txt`,
`replay-whole-candidate.hs.txt`. The refusal is a fact of the current library on this registry, equal on both sides; it says nothing
about state.

## Comparison 3: the shipped command

`singular registry inspect --state-token <policy>.<name> --key alice --koios-url https://preprod.koios.rest/api/v1 --network-magic 1 --json`
on the base binary and on the candidate binary (build of `78c444763`), for both replayable registries, with the `sessionEvidence`
member (session ids and timestamps) removed and keys sorted (`replay-packaged-command-runs.txt`): the same `locator-foreign-application`
refusal, exit 2, byte-identical on the two binaries for each registry (SHA-256 `ad34ea9ae6fc…` and `bffa976b0632…`).

## Control that the providers differ where they differ

A token no output holds (the last digit of the manifest token's name changed; `replay-compare` programs of the first record): the base
answers an empty history, the candidate refuses by name (`HistoryWalkRefused "no live output holds the token"`). Behaviour difference
recorded in the changed-exports list.

## Not covered

- Registries with more history: the two replayable registries have one fold and one key each.
- The shipped command's own answer for a key (active, terminal or never registered) on these registries: it refuses before the replay.
- Reads other than the history and the live holding (outputs of other queries, protocol parameters, tip) are covered by the adapter's
  recorded exchanges and the development-network journeys.

## History of the manifest registry

Programs `replay-compare-base.hs.txt` and `replay-compare-candidate.hs.txt` (`publicHistory` only), run 2026-12-17T23:16:15Z and 23:16:22Z; `cmp` of the two outputs: identical.

```
resolved outputs: 32
transactions: 5
  transaction TxId {unTxId = SafeHash "6222eea4cbfc7b7a4882d13caba5d12a1963c32b08a2220b81526882ab1f1920"}
  transaction TxId {unTxId = SafeHash "03933597c0fd71f289af95320a0215e2594e12fc56223c1fde386749d39b8ecf"}
  transaction TxId {unTxId = SafeHash "c978a48652debfcf6de08739ba4beafae0bd979fa654d4f234e7cba3d67e459c"}
  transaction TxId {unTxId = SafeHash "33279a6d1268819b20991e251de2733c64db7aa9664ae38aea4ef9558a3400ad"}
  transaction TxId {unTxId = SafeHash "c8c5be03023b828cffd1dc623b345c3ef061f73b0d7ddb1b8b4d924d2a1c57a3"}
outputs digest (sha256 of the shown map): 090b05c95c818fd5a73de4f7ff99b62a99936d6f615522a47b2a51a92ee280b6
transactions digest (sha256 of the shown list): 131e4375608e27397a152898837f88362c8097340bad7364f3c719f4a45436c2
```
