Not for mainnet. Do not deploy Singular or open datum on mainnet until on-chain verification and an independent audit are complete.

# Singular

A permissionless registry on Cardano for unique identities and independent application state.

## Start here: play Demo 1

As a Cardano developer who knows `cardano-cli`, wallets, faucets and Koios but not Singular, you can play Demo 1, a registry from creation to termination in sixteen steps, and watch every step either succeed or be refused where the page says it will. The [Demo 1 page](docs/demo1.md) says what the play shows and where to play it: the step-by-step page of [singular-demo](https://github.com/lambdasistemi/singular-demo), with a copy button on every block; its Nix shell, which holds `singular`, `open-datum` and a private development chain; and its Ubuntu kit for a machine without Nix. To play it in a browser with nothing installed, open the [Killercoda scenario](https://killercoda.com/paolino/course/killercoda/demo1-steps); to watch it without running anything, open the [recorded run](https://lambdasistemi.github.io/singular-demo/demo1/run/).

## Install

From the release after 0.13.1, without Nix. On a Mac with Apple Silicon:

```sh
brew install lambdasistemi/tap/singular
```

On Linux on x86_64, download `singular-X.Y.Z-x86_64-linux.deb` or `singular-X.Y.Z-x86_64-linux.rpm` from the [releases page](https://github.com/lambdasistemi/singular/releases) and install it with your package manager, or run the AppImage of a command. Each of them gives `singular`, `open-datum` and `devnet`, the private development node Demo 1 starts, and, except the AppImages, the deployment blueprint the commands take as `--blueprint`. The [install page](docs/install.md) has the commands, the checksums and the tarballs that hold all three in one folder.

## Who this is for

**An application developer** wants keys that are unique across everyone using the application — names, identifiers, handles — without running a registrar. They supply their application policy ID. Folding an approved registration delivers a unique representative token to the application's holding. The application controls changes to that holding. Once a termination is folded, the key is permanently reserved.

**A user of open datum** books a key and its initial payload. The request waits for a folder. If the processing deadline passes, the refund wallet can reclaim the registration during its reclaim window. Once that window closes, anyone can clean it up. The [command guide](docs/registry-commands.md) explains what each participant receives.

**A folder** — anyone at all — collects pending requests and applies them to the registry in one transaction. There is no owner to sign, no privileged actor, and no way to fold a request that does not satisfy the protocol.

**A resolver** wants to know whether a key is active and where its application state currently lives. It authenticates the registry entry, finds the NFT, and reads the application's own output. A key that is retired or in a pending terminal request yields no live state.

**A Cardano developer who wants to try it** plays the whole thing on a private test chain from a page of steps to copy, signing with a vault wallet whose key stays sealed in a file on their machine, or signing on another machine. The [Demo 1 page](docs/demo1.md) says what the play shows and links the steps.

## How the parts fit

Alice books a key. Bob folds the request, and Alice can then update the payload in its holding. When Alice books termination the holding releases its active token into a pending request. Bob's next fold burns the token and permanently ends the key.

```mermaid
stateDiagram-v2
    [*] --> Pending: Alice books registration
    Pending --> Live: Bob folds registration
    Pending --> [*]: Reclaim or clean up expired registration
    Live --> Live: Controller updates the payload
    Live --> Ending: Controller books termination
    Ending --> Terminal: Anyone folds termination
```

Read [the current registry protocol](docs/registry-protocol.md) for the boundary between Singular and its application. [Demo 1](docs/demo1.md) shows what the participants do. The [historical responsibilities](docs/overview.md), [lifecycle](docs/lifecycle.md) and [certification design](docs/certification.md) record the earlier proposal.

## Design status

The current command journeys and their observed evidence are described in the [conformance record](docs/conformance-evidence.md). The record gives the measured revision, the requirements it covers and each outstanding comparison. The aligned models and their retained reference definitions build with the pinned Lean compiler; their proofs establish their stated model propositions.

The old executable corpora and playable simulator have been retired. The documentation archive carries the retained model source and its checksums. The economics paper keeps its historical model revision and proof references; those references do not describe the current library's theorem inventory.

[Build and serve the documentation](docs/building.md) with the pinned Nix toolchain.
