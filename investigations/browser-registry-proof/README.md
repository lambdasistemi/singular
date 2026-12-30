# Can a web page create a Singular registry?

Yes, on a local devnet. One plain page, in Chromium, reads the chain, prepares the transactions that create a
registry, signs them with a throwaway key and submits them. The Cardano work is Singular's own Haskell library
compiled to WebAssembly. No registry rule, ledger rule or signature is written in JavaScript.

This folder is an experiment for [issue 931](https://github.com/lambdasistemi/singular/issues/931). It ships in no release.

## How it works

```mermaid
flowchart LR
    Page[Page] -->|one JSON document| Worker
    Worker -->|standard input and output| Program["Haskell program (WebAssembly)"]
    Program -->|this HTTP request, please| Worker
    Worker -->|sends it, returns the raw answer| Proxy[Local server]
    Proxy --> Devnet[Local devnet]
```

The program is one source, built twice: natively and for `wasm32-wasi`. It has no network or file access. When the
library needs the chain, the program writes the HTTP request it wants sent; the worker sends it and hands back the raw
answer. The page keeps every request and answer, so both builds can later be given exactly the same inputs.

Creating a registry takes up to three transactions: one to publish each of the two validators, if no output carries it
yet, and one to create the registry.

## What was observed

On 30 December 2026, with a devnet at protocol version 11 and Chromium 149, on a shared 56-core machine:

| Question | Observation |
| --- | --- |
| Does it compile? | The registry library, the provider libraries and the application's request builders compile for `wasm32-wasi` with warnings as errors. Only package descriptions changed, no Haskell module. |
| Does the page prepare the transactions? | Yes, all three. |
| Do both builds agree? | Same bytes, fee and execution units for all three, from the same recorded inputs. With the processing time one millisecond longer, the bytes differ and the comparison reports it. |
| Does it land? | All three were confirmed, and the native `singular registry inspect` reads the registry. With one digit of its name changed, it answers that the registry is unavailable. |

| Measure | Value |
| --- | --- |
| WebAssembly file | 33.8 MB; 5.8 MB with gzip |
| The same after `wasm-opt -Oz --strip-debug` | 11.4 MB; 4.4 MB with gzip |
| Loading from the same machine | 0.15 s to fetch, 0.08 s to compile |
| Preparing one transaction, over two runs | 7 to 11 s, most of it waiting for the devnet |
| Computing within that | about 2 s in the page, 0.3 s natively |

The waiting is particular to this devnet: the library waits for a validity window of at least ten seconds, and the
devnet's known future is short.

## Repeat it

From this folder, with Nix, Node 24 and a devnet from `offchain`:

```sh
nix develop ../../applications/open-datum/offchain -c ./build.sh native
WASM_LIBRARIES=... ./build.sh wasm     # build.sh says where the toolchain comes from
npm ci

head -c32 /dev/urandom > .work/throwaway.skey
nix run ../../offchain#devnet -- --protocol-version 11 \
  --fund-skey .work/throwaway.skey --fund-outputs 6 --fund-lovelace 200000000 > .work/devnet.json &

node site.js .work/site <the .wasm file> <blueprint> .work/devnet.json .work/throwaway.skey
node serve.js 8000 .work/site <providerUrl> <networkTimeDirectory> &    # both from .work/devnet.json
node drive.js http://127.0.0.1:8000/ .work/record.json .work/page.png
node compare.js .work/record.json <the native program> <the .wasm file>

nix run ../..#singular -- registry inspect --state-token <token> --key alice \
  --koios-url <providerUrl> --network-magic 42 --network-time <networkTimeDirectory>
```

The blueprint is `nix build ../../applications/open-datum/onchain#open-datum-blueprint`. `drive.js` needs
`PLAYWRIGHT_MODULE` and `PLAYWRIGHT_BROWSERS_PATH`; without them, open the page and press the two buttons.
Protocol version 11 comes from [pull request 929](https://github.com/lambdasistemi/singular/pull/929).

## What a real application would still need

- **`haskell-lockness`** keeps its transport interface in a private library and always links its HTTP client. The patch
  in `patches/` makes that library public and leaves the client out on wasm32. It belongs in that repository.
- **Forks.** The WebAssembly build uses the wasm32 forks collected by
  [cardano-ledger-wasm](https://github.com/lambdasistemi/cardano-ledger-wasm). The one that decides execution units is
  the Plutus evaluator, at the version the native build uses.
- **A proxy.** The devnet's HTTP service allows no cross-origin request, so the page is served from the same address.
- **Speed near a deadline.** Preparing has to finish inside the validity window it chose. A first version of this page,
  which restarted the program for every request, took 22 seconds and was refused by the ledger for that reason.

## Not tested

Browser wallets, other browsers, phones, preprod and mainnet, a public Koios service, and every registry operation
other than creation.
