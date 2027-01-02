# Changelog

## [5.0.0](https://github.com/lambdasistemi/singular/compare/v4.0.0...v5.0.0) (2027-01-02)

**What changes for you**

Registries made since 1.2.0 use the same contracts, and the formats of journals and saved bundles have not changed: leave both where they are. This is a major version because some inputs that 4.0.0 took are now refused, and because programs that use the changed parts of the library have to change.

*At the command line*

* **A run signed from a vault that stopped can be finished** with `singular registry continue` or `open-datum continue`, if its missing transactions can still go through. Nothing is built again, and only what the chain still lacks at the last look before each send is sent. This also works for a run that 4.0.0 left stopped, unless the ledger refused it or 4.0.0 gave it up. 4.0.0 prints no line for it: take the hash from `bundle.hash` in its receipt. A run signed with a key file cannot be continued.
* **Do not simply repeat a creation that stopped.** Without its seed the same command can make a second registry. If the creation was sent and may have landed, the stop names the seed, on the screen and in the receipt: look whether the registry was made, and run it again only with that seed.
* **An earlier run that can still land holds the next write of the same journal.** 4.0.0 gave up the whole saved run when one missing transaction had expired, even if another could still land. Now the next write stops with status 19 and says until when. A run the ledger refused does not hold the next write, but if one of its transactions can still land, the receipt carries a `warning`; a terminal without a trace option shows it before anything is built. Throw the refused bundle away: sending a creation or a booking from it can make a second one.
* **You see the cost first.** At a terminal without a trace option, a vault run shows it before signing and an export before writing the bundle. The receipt of such a run has it in `bundle.budget`.
* **Give the address your wallet shows.** Addresses with a stake part, which 4.0.0 refused, are accepted. Pointer addresses, a rare old kind, are now refused as `--refund-address` and `--wallet-address`. A booking already made with one can now be taken back with `open-datum reclaim` or `cleanup`.
* **`open-datum reclaim` and `cleanup`** refuse a booking of another registry than the one `--state-token` names, and say which it is.
* **If a script reads the ledger's own words out of a refusal**, change it: a refusal now gives the status, the kind of verdict if it is recognised, and up to eight known failure names. There may be none.
* **The DEB and the RPM install under `/opt/singular`** and can be used on a computer that has Nix. If you have Nix and an older Singular package, the new one does not install at first: it prints the lines to run. Do not remove the older package before that.

*In a program built on Singular*

| changed | what to do |
| --- | --- |
| `Env` of `Singular.CLI.Failure` has two new fields, `envSigningNotice` and `envProgram` | set them where you build it; `\_ -> pure ()` says nothing; `envProgram` is what a printed command begins with |
| `Host` has a new field, `hostInspects` | set it where you build a `Host` |
| `StagedRun` has three new fields, `srTakesSeed`, `srHandOver` and `srSeedShown` | give each run fresh `IORef`s, holding `False`, `\_ -> pure (pure ())` and `pure ()` |
| `TxSubmitted` has a new last field, `submitFee` | add it where you build or match by position; `Nothing` when not known |
| new cases: `Costed` (trace), `RegistryContinue`, `OpenContinue` (commands), `WalletTooSmall`, `NothingReadable` (refusals), `HoldsNoDatum` (skip reasons) | add them where you list every case |
| `parseEnterpriseAddress` is gone | use `signerAddress` of `Singular.CLI.FlagGroup`; it takes the address as `Text`, not `String` |
| `Reconciliation` has a new field, `rcWarnings`; `unjudgedMembers` is gone from `Singular.CLI.Receipt` | add the field where you build one; take the members from `bundleMembers` and the state from `bundleStates` |

### ⚠ BREAKING CHANGES

* **cli:** Singular.CLI.Failure.Env has a second new field, envProgram :: Text, the words a printed command begins with, for example "singular registry". A program that builds Env itself has to set it.
* **cli:** Singular.CLI.State.Host has a new field, hostInspects :: ScriptHash -> IO Bool. A program that builds a Host has to set it.
* **cli:** the commands have new cases, RegistryContinue in Singular.CLI.Command and OpenContinue in open-datum's Command. A case that lists every command has to add them.
* **library:** Singular.State.Refusal has two new cases, NothingReadable and WalletTooSmall; open-datum's Refusal has WalletTooSmall; SkipReason of Singular.State.Fold has HoldsNoDatum. A case that lists every one has to add them.
* **cli:** parseEnterpriseAddress is gone from Singular.CLI.Registry. Use signerAddress of Singular.CLI.FlagGroup, which takes the address as Text, not String, and also accepts one with a stake part.
* **cli:** Singular.CLI.Session.StagedRun has two more new fields, srHandOver :: IORef (ConwayTx -> IO (IO ())) and srSeedShown :: IORef (IO ()). A program that builds a StagedRun has to set them; `\_ -> pure (pure ())` and `pure ()` do nothing.
* **cli:** `Singular.CLI.Receipt` no longer exports `unjudgedMembers`, so take a saved run's members from `bundleMembers` and its state from `bundleStates`; `Reconciliation` of `Singular.CLI.Reconcile` has a new field `rcWarnings`, so code that builds one gives it a list, empty when there is nothing to say.
* **cli:** Trace.TxSubmitted has a new last field, submitFee :: Maybe Integer, in lovelace, Nothing when it is not known. It is strict, so a record without it does not compile, and a match by position takes one more argument. Session.StagedRun has a new field, srTakesSeed :: IORef Bool; give each run a fresh one holding False.
* **cli:** Trace's how-events have a new constructor, Costed Text Value, written as run-cost. A case that lists every constructor has to add it, and a reader of traces that refuses unknown events has to know it.
* **cli:** Singular.CLI.Failure.Env has a new field, envSigningNotice. A program that builds Env itself has to set it; `\_ -> pure ()` says nothing.

### Features

* **cli:** compute what a run's transactions take out of the payer's wallet ([446f6ab](https://github.com/lambdasistemi/singular/commit/446f6abecf7ae537bfeea2de7514b85c4d252435))
* **cli:** finish a vault run that stopped, and say what to do when a creation's outcome is unknown ([d0a94eb](https://github.com/lambdasistemi/singular/commit/d0a94eb6bd7edd129f1936ddc4e27f3c020f62d7))
* **cli:** go on with a run that was saved as a bundle ([649cd9b](https://github.com/lambdasistemi/singular/commit/649cd9ba5e81087c206f34236770a994ee798101))
* **cli:** narrate what continue reads and sends ([353bcc1](https://github.com/lambdasistemi/singular/commit/353bcc14032f4f245496d3dcef328db2b90615da))
* **cli:** open-datum continue ([fd15e5f](https://github.com/lambdasistemi/singular/commit/fd15e5f2fcec6bbff2e3eac9b052c93112b10f7c))
* **cli:** reckon what a run costs before it is sent ([04b6ffd](https://github.com/lambdasistemi/singular/commit/04b6ffd8a8dd77c8b7575d41e065d06d649a6ed0))
* **cli:** say what a run costs before anything is signed ([321c44a](https://github.com/lambdasistemi/singular/commit/321c44acee9eb24dfb390bbe69f9918e867868ce))
* **cli:** say what a stopped vault run leaves, and the fee of each sent transaction ([c56bb8f](https://github.com/lambdasistemi/singular/commit/c56bb8f0794b3ba7500e4824ec6ee61278c92dcb))
* **cli:** singular registry continue ([2140dc2](https://github.com/lambdasistemi/singular/commit/2140dc25c722c4234b6eed1a9f3811e907f853c9))
* **cli:** trace each signature of a vault run, and name the bundle when signing is refused ([45e5abb](https://github.com/lambdasistemi/singular/commit/45e5abb6a250f7c26426e00f0853a55fd886295d))


### Fixes

* **cli:** a creation seen in a block is not a registry made ([ace17c6](https://github.com/lambdasistemi/singular/commit/ace17c6e206b202a35274295426422b6c79a6767))
* **cli:** a key-file creation with an unknown outcome says what to do before running again ([126ae06](https://github.com/lambdasistemi/singular/commit/126ae06a147ad4b0756b9d8d9dc92a67fbfe7ea9))
* **cli:** a refused seed does not show what became of a creation ([07e3ee3](https://github.com/lambdasistemi/singular/commit/07e3ee3cfd288f51b06f3d8ae5dba0c4fe47c56f))
* **cli:** a run whose windows cannot follow one another is stopped before it is paid for ([24eb9bd](https://github.com/lambdasistemi/singular/commit/24eb9bdeccc09120c535d25d02ceb5b49a7083e3))
* **cli:** a vault create that stops names its seed ([2300590](https://github.com/lambdasistemi/singular/commit/2300590b7ea45840ba547c2ad35118184298393d))
* **cli:** a vault create that stops says how to run it again ([95e5e58](https://github.com/lambdasistemi/singular/commit/95e5e58b67407e0a165acc2ee192d45d4df12c9d))
* **cli:** a vault run that stops names the command that goes on with it ([0fe8134](https://github.com/lambdasistemi/singular/commit/0fe813435c69911b0d156596276564c488fb2243))
* **cli:** accept an ordinary wallet address with a stake part ([1a9d514](https://github.com/lambdasistemi/singular/commit/1a9d51450d24deaafb69e271832c64b12cdc6f72))
* **cli:** compile the session module without full laziness ([07ac066](https://github.com/lambdasistemi/singular/commit/07ac0663bc644425da7cf09c8e76b0db58c6cdbc))
* **cli:** continue says what it knows when it stops, and waits for a later window only at its turn ([9ee1940](https://github.com/lambdasistemi/singular/commit/9ee19403fbb50abc0b81df4becce9b0bdd4a2504))
* **cli:** continue stops before paying for a run it can see will not finish ([731fed2](https://github.com/lambdasistemi/singular/commit/731fed230772b2208ac9e53543f4ee11795b6ec8))
* **cli:** continue takes the vault of the run and no other signer ([1b2549c](https://github.com/lambdasistemi/singular/commit/1b2549cfff06ec53b858d1383bd9d3ddb73a86e0))
* **cli:** do not call another registry's booking unreadable ([8a23f94](https://github.com/lambdasistemi/singular/commit/8a23f9455a2bf5ef853753a584bbef78a922e14b))
* **cli:** keep a path and a reason whole at the terminal ([4f5986c](https://github.com/lambdasistemi/singular/commit/4f5986c0f65724a329734261a7e34f0a87577766))
* **cli:** let Singular's own reading refuse an unusable signer setting ([d65961c](https://github.com/lambdasistemi/singular/commit/d65961c54e2e673266a5128f534a686e9645b508))
* **cli:** name a waiting bundle's address only for the journalled bytes ([771f4e8](https://github.com/lambdasistemi/singular/commit/771f4e8f0cb8dd2ef0a0246763c49002d6c67b2f))
* **cli:** name the bookings an automatic fold cannot read ([4754014](https://github.com/lambdasistemi/singular/commit/47540140ebd5a6ce0a8ef3538815e2a0e3f669f9))
* **cli:** name the first seed when continue advises a creation again ([b483549](https://github.com/lambdasistemi/singular/commit/b483549288d8cb7f2303853958c8da0c9d13867b)), closes [#933](https://github.com/lambdasistemi/singular/issues/933)
* **cli:** name the first seed when continue advises a creation again, and wait longer for a test node ([4411762](https://github.com/lambdasistemi/singular/commit/441176243f00973b5ec02469b87b38aeedfeda96))
* **cli:** name the saved bundle when signing raises ([5f762bb](https://github.com/lambdasistemi/singular/commit/5f762bbe84d919fa2a7c2673e5d48755b85dc7e7))
* **cli:** no creation is run again without its seed ([4439509](https://github.com/lambdasistemi/singular/commit/4439509e10033ad5f9f12595b14d045690399939))
* **cli:** repeat no secret of an address when settings are refused ([25af4c8](https://github.com/lambdasistemi/singular/commit/25af4c8f84ff152b7fbfbbbc0b7aba3aaa49f08a))
* **cli:** repeat no secret of an address when settings are refused ([137b469](https://github.com/lambdasistemi/singular/commit/137b469f79f6477b421ad6aca5665869107e66b7))
* **cli:** say the cost truthfully and keep what a refusal knows ([261737c](https://github.com/lambdasistemi/singular/commit/261737cc40580473b832465bc3d49b7a7c6fad41))
* **cli:** say the signing notice only where the sent lines are said ([09da7b5](https://github.com/lambdasistemi/singular/commit/09da7b5e246fdac4b35dce952791a9b7aa5068d6))
* **cli:** say what an empty address does not show, and whose bundle waits ([33ad9f9](https://github.com/lambdasistemi/singular/commit/33ad9f92b3b9afc5b4a5d57f8d00e3095140ca33))
* **cli:** say which address a wallet with nothing to spend was judged by ([e2f6686](https://github.com/lambdasistemi/singular/commit/e2f668615f475db9d42b0204a8252c204b01a135))
* **cli:** take the address an ordinary wallet shows, refuse a pointer refund address ([8ec760d](https://github.com/lambdasistemi/singular/commit/8ec760d78871bfed2f593b37961f3d03b53702a7))
* **cli:** tell a person the seed, not to run a creation again blind ([7805b5b](https://github.com/lambdasistemi/singular/commit/7805b5b4c9ef4e46762462a14f2f452ee52f1347))
* **cli:** the end a person waits for is shown whole ([79bcdad](https://github.com/lambdasistemi/singular/commit/79bcdad759f7b9f0d34a4fd9d1bb33337bb0a4ef))
* **cli:** word a built transaction's effects as what should be once on the chain ([a53ac59](https://github.com/lambdasistemi/singular/commit/a53ac59d1e4eae898363d6564ce45bb55c974dc3))
* **devnet:** start the node without a thread the system can refuse ([ea09932](https://github.com/lambdasistemi/singular/commit/ea09932d8737f78feed1b4b191fdcd982185681c))
* **devnet:** start the node without a thread the system can refuse ([5d9ab86](https://github.com/lambdasistemi/singular/commit/5d9ab86f9d78e676cd0e3409f1c488a508593c61))
* hold the next write while a saved run can still land ([c2a61c6](https://github.com/lambdasistemi/singular/commit/c2a61c66ecdd0b26b2c3d63609bd23535b65c70e))
* hold the next write while a saved run can still land ([1ca7817](https://github.com/lambdasistemi/singular/commit/1ca7817a0c07e94a3f34d24ec8ff3d3690f5e5fb))
* keep an address's secrets out of a vault or key file refusal ([d4e9002](https://github.com/lambdasistemi/singular/commit/d4e900236aa990f0128a4d74be82459da2d2ddbb))
* keep an address's secrets out of a vault or key file refusal ([3316b31](https://github.com/lambdasistemi/singular/commit/3316b313e364a6324ccb9cd87d3525b8eafe0a65))
* **open-datum:** compare the registry on the one reading of the booking ([81c6f91](https://github.com/lambdasistemi/singular/commit/81c6f91d1ec88e075da5070ede4ad84e9fa12e1a))
* **open-datum:** judge an external signer before the target lock ([81bf3e0](https://github.com/lambdasistemi/singular/commit/81bf3e0226489ba3ec298b46e2f8435cac926aa0))
* **open-datum:** reclaim and cleanup refuse a booking of another registry ([d1d2cd2](https://github.com/lambdasistemi/singular/commit/d1d2cd2fc7f1a56dc43135c5dba4644677627212))
* **open-datum:** reclaim and cleanup refuse a booking of another registry ([8703ce2](https://github.com/lambdasistemi/singular/commit/8703ce23b780749b1138a3d28a7fc107ae216168))
* **open-datum:** refuse a pointer address for a refund and a signer ([ca3697f](https://github.com/lambdasistemi/singular/commit/ca3697fee304c9227c1ad8c7e02b206dcc1545f6))
* **open-datum:** say what to do when the booking cannot be read ([4d2a6f0](https://github.com/lambdasistemi/singular/commit/4d2a6f0f230e8c492d2c6beafd1facdcf2cd4933))
* **open-datum:** speak only for this run when the booking cannot be read ([1be420f](https://github.com/lambdasistemi/singular/commit/1be420f9ca31c3695e2e712c1f80431f2931f00b))
* **open-datum:** take back a booking with a pointer refund address ([ef14df2](https://github.com/lambdasistemi/singular/commit/ef14df24709dd269314796c43311366ae1a8dc8e))
* **packaging:** keep the DEB and the RPM out of /nix ([d77f031](https://github.com/lambdasistemi/singular/commit/d77f0314ff00bee250ce6a1ebedebed119bcee6c))
* **packaging:** keep the DEB and the RPM out of /nix ([6fd9035](https://github.com/lambdasistemi/singular/commit/6fd90354ee0382be578d7a83306bc5be0e457518))
* readable lists and refusals at the terminal, and a short wallet told with its figures ([32e0285](https://github.com/lambdasistemi/singular/commit/32e0285f22ac77ce58af159c59eb6258360b6ba7))
* say that an unfollowed redirect was one ([a80ce05](https://github.com/lambdasistemi/singular/commit/a80ce05afeff3d266ca66b7ede09b51f3ee8dc65))


### Documentation

* call 1028 seconds the sum of the node library's limits, not a bound ([5cbae7d](https://github.com/lambdasistemi/singular/commit/5cbae7dbb7f858de3933b741af0ff873126d4676))
* choose the amount when emptying a pointer address ([cea95bb](https://github.com/lambdasistemi/singular/commit/cea95bb099ab06c9a9713f43f8593adf1a89a8e5))
* **cli:** a failed creating transaction does not rule the registry out ([13e4cd8](https://github.com/lambdasistemi/singular/commit/13e4cd8ac48d85df49b352b3475130a3a83dae58))
* correct older sentences of the settings page ([fcfd865](https://github.com/lambdasistemi/singular/commit/fcfd8655bf165ea70e126bb462782c20bde10432))
* finish a run that stopped ([9b29364](https://github.com/lambdasistemi/singular/commit/9b29364e317d5ebc412980e08c6ae19d6af4c16e))
* give the seed when a stopped creation is run again ([25ae9a8](https://github.com/lambdasistemi/singular/commit/25ae9a89b92f6f1271b0f6d7eaafcc47032aceaa))
* **install:** say which bundles a pull request builds, and name the library changes of this release ([65ecdf7](https://github.com/lambdasistemi/singular/commit/65ecdf7c39066aaf2399070a7299e81ce6ab3fd2))
* keep the first seed where the chain does not show the transaction that made it ([cdbe92f](https://github.com/lambdasistemi/singular/commit/cdbe92f8699a00ae4c36b47f97cd0615ea82efa9))
* keep the write counts beside continue's confirm timeout ([1508eac](https://github.com/lambdasistemi/singular/commit/1508eac1e2acfa4b519867108122f989ce0303a9))
* limit the guide's promise to the interrupted transaction ([13609f7](https://github.com/lambdasistemi/singular/commit/13609f7f432d599fc9f0c292bce2cf9547d8e4d0))
* name continue in the settings table and the quoted help ([e54c969](https://github.com/lambdasistemi/singular/commit/e54c969d6993feb04e0734f9078605ecd150dc39))
* say how a vault or key file that cannot be opened is named ([d91d2db](https://github.com/lambdasistemi/singular/commit/d91d2db03be9a27fe5568b072d84cd227d833fdf))
* say how to run a creation again when the first seed is gone ([27c688d](https://github.com/lambdasistemi/singular/commit/27c688d22349689e394bf9e29b5f328ecc456fa5))
* say the receipt path is shown only when the receipt was written ([0cdf92c](https://github.com/lambdasistemi/singular/commit/0cdf92c59c80405c66720f18568863902d24054e))
* say what the recovery controls run ([0bd36c6](https://github.com/lambdasistemi/singular/commit/0bd36c62dc8a974d4569a220087b1f2c16e45fea))
* say when continue shows the path of its receipt ([48e8282](https://github.com/lambdasistemi/singular/commit/48e8282774a55c2702d991769c381abdf846627d))
* say which addresses the commands take ([94a1c89](https://github.com/lambdasistemi/singular/commit/94a1c89bd675b91e9a244fca70c27acd2d9c07b7))
* three phrases about running a creation again ([2360049](https://github.com/lambdasistemi/singular/commit/236004917a1f69f43d9d9eb7e229e2e71604c1bd))
* warn that running create again can make a second registry ([ead88e1](https://github.com/lambdasistemi/singular/commit/ead88e1ee4845fb738dd33d1c29e993cc6c52b8d))
* what continue does and does not promise when a vault run stops ([eb37e51](https://github.com/lambdasistemi/singular/commit/eb37e51575d8415dc51a29d5eec86bc5deaf656a))
* what continue needs, where a window ends, what the list promises ([49ee118](https://github.com/lambdasistemi/singular/commit/49ee118d27add29b953a398043b33720eccf7a74))


### Automation

* build the Mac bundle for releases and manual runs only ([38f3144](https://github.com/lambdasistemi/singular/commit/38f3144a5666cf30c16e80a7babe3cba2a6e11ab))
* check every release bundle before running the platform's own ([4fe916d](https://github.com/lambdasistemi/singular/commit/4fe916dde39adfd4d9b81bf3dbce68d2913fa29e))
* check every release bundle before running the platform's own ([37b0d7a](https://github.com/lambdasistemi/singular/commit/37b0d7a0738b3be0fe859b0d53b5ca3441f82e72))
* give the batch limits job sixty minutes ([ff1e036](https://github.com/lambdasistemi/singular/commit/ff1e036262bdf84dbbf31e44d6def6fde2edc0e4))
* merge the macOS bundle change into the repeated-setting branch ([c570fb8](https://github.com/lambdasistemi/singular/commit/c570fb885c675eaf6e3a6d3445c7f0ffc09e787e))
* remove the nested store links that stop the runner's cleanup ([65721fc](https://github.com/lambdasistemi/singular/commit/65721fcb23632cd8dd185d27e3cc3d92e3f3b216))
* say only what a manual run did and require an answer about the Linux bundle ([bf13517](https://github.com/lambdasistemi/singular/commit/bf13517945be7ec2c53062db414c44fd4e5e4d60))

## [4.0.0](https://github.com/lambdasistemi/singular/compare/v3.2.0...v4.0.0) (2026-12-23)

**What changes for you**

Registries made with 3.2.0 use the same contracts, and the formats of journals and saved bundles have not changed: leave both where they are. This is a major version because some commands refuse input they took before, and because programs built on Singular have to change.

*At the command line*

* **`singular wallet sign-tx`** refuses a key that the transaction does not list as a required signer, with status 21. To sign with it all the same, add `--allow-unlisted-key`.
* **Mainnet addresses are refused.** Registry writes support test networks only; an external signer's address or an `open-datum insert --refund-address` of mainnet is now refused with status 2, so give a test address. `singular bundle-check` refuses a saved bundle whose signer is of the other kind of network than the bundle.
* **The provider's address** has to be an http or https address without an `@` after its host; anything else ends the registry commands with status 2. They and `bundle-check` print only its scheme, host, port and path. `singular wallet submit` and `send` can still repeat an address they cannot read, so keep secrets out of it and use `--koios-token-file`.
* **If a key-file write times out**, run it again only when the message says that the transaction did not land and tells you to retry. Otherwise look for the transaction first: it may still land. Never retry on status 13 alone.
* **After an interrupted key-file write**, the next write that uses the same journal asks the chain for the transaction itself. It no longer stops for good because the transaction's first output has been spent since. If the provider cannot show whether the scripts succeeded, the write still stops and says so.
* **On a Linux computer that has Nix, do not install the DEB or the RPM**; use the tarball. Removing the package can delete files that your Nix uses, and Nix's garbage collection can delete the package's files. 4.0.0 does not repair this ([#912](https://github.com/lambdasistemi/singular/issues/912)).

*In a program built on Singular*

| changed | what to do |
| --- | --- |
| `providerUrl` is a `ProviderAddress`, no longer a `String` | make it with `providerAddress` of `Singular.Registry.ProviderAddress` and handle `Nothing`; print it with `shownAddress`; use `addressAsGiven` only to connect |
| `anyAddress` and `signerAddress` | pass the network magic of the run first |
| `WaitStage` has a new case, `UndecidedConfirmationWait` | treat it as uncertain: the transaction may have landed; `waitClosedAt` is `Nothing` |
| `Singular.CLI.Recovery` has no `Inclusion`, `inclusionOf` or `excludedAt` any more | use `Standing` with `placesOf` and `standingOf` of `Singular.Registry.Standing`, and `excludedBy`; `rollbackEvidence` takes a `Standing` |
| `Singular.CLI.Reconcile` has no `LiveAt` any more; `rollBack` and `recoverInclusion` changed | call `sighted` once and pass its result to both |
| the `Recovery` record has a new field, `recUnshown` | add it where you build or match the record by position |

In a receipt, `included` under `reconciled.recovery` now means included with successful scripts; `false` alone does not say that the transaction is missing from the chain.


### ⚠ BREAKING CHANGES

* **wallet:** singular wallet sign-tx refuses a key that is not a required signer of the transaction, status 21, unless --allow-unlisted-key is given (cardano-wallet-tools v0.14.0)
* **open-datum:** anyAddress takes the network magic first. A program that called `anyAddress address` calls `anyAddress magic address`, with the magic of the network the run is for, and gets a refusal for an address of the other network.
* **cli:** signerAddress takes the network magic first. A program that called `signerAddress address` calls `signerAddress magic address`, with the magic of the network the run is for, and gets a refusal for an address of the other network.
* `providerUrl` in `ProviderSettings` is now a `ProviderAddress` (`Singular.Registry.ProviderAddress`), not a `String`. A program built on Singular makes one with `providerAddress`, which gives `Nothing` for a text that is no http or https address, prints it with `shownAddress`, and reads the text as given with `addressAsGiven`. Showing an address or the settings no longer gives the text as given. An address with an `@` after its host is no longer accepted.

### Features

* **library:** a confirmation has one more ending, `UndecidedConfirmationWait` in `WaitStage`, when a window has closed and the chain does not show whether the transaction landed; a `case` that lists every stage has to add it ([6143b3f](https://github.com/lambdasistemi/singular/commit/6143b3f647d3964c039c29472389b78b23dc819b))
* **wallet:** singular wallet sign-tx refuses a key that is not a required signer of the transaction, status 21, unless --allow-unlisted-key is given (cardano-wallet-tools v0.14.0) ([6143b3f](https://github.com/lambdasistemi/singular/commit/6143b3f647d3964c039c29472389b78b23dc819b))
* **wallet:** singular wallet sign-tx takes --expected-key-hash and refuses a key with another hash ([6143b3f](https://github.com/lambdasistemi/singular/commit/6143b3f647d3964c039c29472389b78b23dc819b))


### Fixes

* **cli:** refuse an external signer's address of another network ([24345c8](https://github.com/lambdasistemi/singular/commit/24345c81abf6b7ec31cb2783e53886b66abd8ed4))
* **confirmation:** a spent first output no longer reads as not on the chain ([cfb7362](https://github.com/lambdasistemi/singular/commit/cfb73621775edf98734ecf5f04a1752dd024806b)), closes [#908](https://github.com/lambdasistemi/singular/issues/908)
* **confirmation:** decide a closed window on what the chain includes now ([5380f62](https://github.com/lambdasistemi/singular/commit/5380f62679b5e3a6068cf36f07c032402760cdc0))
* hide the provider address in refusals and seal its type ([51cb501](https://github.com/lambdasistemi/singular/commit/51cb501ba4a636fec3c96e36bac94c84982b60d3))
* **measurement:** keep the batch measurement clear of the epoch end ([db9b605](https://github.com/lambdasistemi/singular/commit/db9b6054dedc0c1173e1e9ba00907d02f711d5a0))
* **measurement:** read the node's refusal whole, and print the run's duration ([3a86f32](https://github.com/lambdasistemi/singular/commit/3a86f328362a5d005c3a376543ce92011979420f))
* **open-datum:** refuse a refund address of another network ([110f9e8](https://github.com/lambdasistemi/singular/commit/110f9e8715d7ec4649939f4c77dda4dd2b666010))
* **recovery:** after an interrupted write whose transaction landed, later writes of the registry go on also when its first output has been spent since ([546dd88](https://github.com/lambdasistemi/singular/commit/546dd882ca79f92de9f52fdcf50c4853ced70fe5))
* **recovery:** settle a transaction by its inclusion and script result ([df9b29f](https://github.com/lambdasistemi/singular/commit/df9b29fca61344d034dc80b0ed6cbd56d4312255))
* show the address flag's value only when it is an address ([06882e2](https://github.com/lambdasistemi/singular/commit/06882e26f253018edddfe065d5d4564cd1d7932e))
* show the provider's address without user, password, query or fragment ([77666e6](https://github.com/lambdasistemi/singular/commit/77666e6985c194aceddfa7004dbca26aab8ea682))
* treat a mistyped web address as an address wherever it is repeated ([882ccd3](https://github.com/lambdasistemi/singular/commit/882ccd3691e28aa547bb87ed0a56c0c840bc78cd))
* **wallet:** singular wallet sign compares the opened key with the bundle's signers before it signs, and the refusal names the key's address ([6143b3f](https://github.com/lambdasistemi/singular/commit/6143b3f647d3964c039c29472389b78b23dc819b))
* **wallet:** singular wallet sign names an output by the overlay as it names an input ([6143b3f](https://github.com/lambdasistemi/singular/commit/6143b3f647d3964c039c29472389b78b23dc819b))


### Documentation

* a redirect is not followed, and a signer's address is of the network ([d4daa8f](https://github.com/lambdasistemi/singular/commit/d4daa8f90b019cb7e89926ec3bcde19a19a86570))
* confine the closed-window endings to a key-file write ([b860650](https://github.com/lambdasistemi/singular/commit/b860650380ee51b04ecf59af259529eefa23ff3e))
* keep the DEB and the RPM off computers that have Nix ([7ff1f58](https://github.com/lambdasistemi/singular/commit/7ff1f58572ebc0b1a729ecbd25754e436feb1e31))
* list the standing module in the API reference ([d479342](https://github.com/lambdasistemi/singular/commit/d479342dc9196ba76c719bd5fc57a1b79ba61e2a))
* regenerate the wallet page for cardano-wallet-tools v0.14.0 ([6143b3f](https://github.com/lambdasistemi/singular/commit/6143b3f647d3964c039c29472389b78b23dc819b))
* say how an interrupted write is settled in the skill too ([546dd88](https://github.com/lambdasistemi/singular/commit/546dd882ca79f92de9f52fdcf50c4853ced70fe5))
* say what the commands print of the provider's address ([9989d52](https://github.com/lambdasistemi/singular/commit/9989d528e15045e8a8f279a3209e45d4d04be0ac))
* say when the packages and a computer's Nix collide ([2590ddb](https://github.com/lambdasistemi/singular/commit/2590ddb27dfcf38b88175ad04216189546fedb84))
* the package warning holds for every release with these packages ([e871f12](https://github.com/lambdasistemi/singular/commit/e871f12887d2559ad9d5ded965cccd6e3d336352))
* the refund address is of the network too ([d1644e0](https://github.com/lambdasistemi/singular/commit/d1644e0a7c1295f80c9aac6d333ffe6bea0e2e11))
* the three ways a confirmation ends when its window closes ([fd8b660](https://github.com/lambdasistemi/singular/commit/fd8b6602d7bb96373f8d3fab2cab15c166d220bf))


### Automation

* hold the triggers of the workflow that always cancels ([133b2d9](https://github.com/lambdasistemi/singular/commit/133b2d9d22c9e621e17bfa207b774f2bc069074f))
* name every concurrency setting in one table ([0aa56c6](https://github.com/lambdasistemi/singular/commit/0aa56c6d31f8e46982791cc1eb4d7f74e2bc3d69))
* no later run cancels or drops a run outside a pull request ([f107d63](https://github.com/lambdasistemi/singular/commit/f107d6344c614f0d2b0fa8816f46fb1ebd567b00))
* the recorded archive must package the application at the release's version ([7b404b9](https://github.com/lambdasistemi/singular/commit/7b404b968ca019740487d3347330525f22463b72))
* the recording and version-sync apps carry every tool they run ([1061846](https://github.com/lambdasistemi/singular/commit/1061846cd7bae2bdf4b30b5c4634095576ed2e9c))
* the release pull request records the previous release in the contract table ([e7c763e](https://github.com/lambdasistemi/singular/commit/e7c763ed2c2e8faca0ae80a617fdb694ed293526))
* the version sync records with a read-only token ([0b6f155](https://github.com/lambdasistemi/singular/commit/0b6f1559587ac62337ed44fbb5ba726b245b645f))

## [3.2.0](https://github.com/lambdasistemi/singular/compare/v3.1.0...v3.2.0) (2026-12-22)


### Features

* export how a command ends when a wait gives up ([d00cfc1](https://github.com/lambdasistemi/singular/commit/d00cfc1850cd36949756544211d970bb0398f521))
* move to cardano-wallet-tools v0.13.1 with version 2 bundles ([6369607](https://github.com/lambdasistemi/singular/commit/63696077ac771692f7f0ba637e1446f8aada799c))
* name the producers of a staged run's transactions ([c7c36e1](https://github.com/lambdasistemi/singular/commit/c7c36e1102df7eb11f5cbca30e86ccb064285d70))
* print the mounted wallet tree's help through the wallet library's renderer ([71d9fad](https://github.com/lambdasistemi/singular/commit/71d9fadc0ecadd049e3f68efda7da170c07f1e8e))
* write version 2 bundles that carry their producers ([1e115e1](https://github.com/lambdasistemi/singular/commit/1e115e1987b06950189114c311b165e198fdc12a))


### Fixes

* a staged refusal is not replaced by a failure to reread the journal ([72e2d64](https://github.com/lambdasistemi/singular/commit/72e2d6413676b049914586b9c9098e1eae3b98b9))
* a staged refusal keeps the command's reason ([0ab904e](https://github.com/lambdasistemi/singular/commit/0ab904ecfa6c01799b8a50d80cbd824d2aa8b4ed))
* a staged run reads its journal before it signs or writes a bundle ([d491b0b](https://github.com/lambdasistemi/singular/commit/d491b0bc1de1a4953a86e2d53ba372fcd77ecbe2))
* a staged run that refuses keeps the command's own reason ([e47a863](https://github.com/lambdasistemi/singular/commit/e47a86359f865037c8535975e3a65ebdac285b77)), closes [#894](https://github.com/lambdasistemi/singular/issues/894)
* name every asked producer when the read fails and say what an invalid one made ([57bbc60](https://github.com/lambdasistemi/singular/commit/57bbc60ee5f0674250b7388ca1b297f8d5223485))
* **wallet:** `singular wallet send` never spends an output that carries a reference script or a datum (cardano-wallet-tools v0.13.1) ([160fadb](https://github.com/lambdasistemi/singular/commit/160fadbba576049715cae33d6e4a20398438ad68))
* **wallet:** a vault-signed write, once its transaction is accepted, retries a failed read for up to 600 seconds and ends with status 13, no longer 15, if the transaction is never seen ([160fadb](https://github.com/lambdasistemi/singular/commit/160fadbba576049715cae33d6e4a20398438ad68))
* **wallet:** signing a bundle refuses a signer address of another network than the bundle's ([160fadb](https://github.com/lambdasistemi/singular/commit/160fadbba576049715cae33d6e4a20398438ad68))
* **wallet:** submitting a bundle refuses the same witness given twice ([160fadb](https://github.com/lambdasistemi/singular/commit/160fadbba576049715cae33d6e4a20398438ad68))


### Documentation

* drop the status named for a later write that cannot check a bundle ([8548a2b](https://github.com/lambdasistemi/singular/commit/8548a2b4f5f0211d255a418fbed73fcc1c9b3935))
* name cardano-wallet-tools v0.13.0 in the identity controls and the fixture provenance ([6db2e8e](https://github.com/lambdasistemi/singular/commit/6db2e8e788de5e6af272ad2230cc1893988eff44))
* name the wallet release in the identity controls and the fixture provenance ([5cf6786](https://github.com/lambdasistemi/singular/commit/5cf678641d31cbccc17dcc3ca30f34dfaa338707))
* name the wallet release the identity controls use ([fd98df0](https://github.com/lambdasistemi/singular/commit/fd98df0ad631700576fa9ed19b03256645ab01bc))
* name the wallet release v0.9.1 in the identity controls and the fixture provenance ([51a67c2](https://github.com/lambdasistemi/singular/commit/51a67c2f4693be444e99f8f6622df8ddc8c2a937))
* point a caller who catches a wait failure to waitEnding ([bd0457d](https://github.com/lambdasistemi/singular/commit/bd0457d19dd658f421ba38e553e776b744bcf60c))
* regenerate the wallet page for cardano-wallet-tools v0.12.1 ([56ff10f](https://github.com/lambdasistemi/singular/commit/56ff10f4931d3daba3cc96c5750456e88e724b11))
* regenerate the wallet page for cardano-wallet-tools v0.13.0 ([eb53059](https://github.com/lambdasistemi/singular/commit/eb5305945f2cf33349ff1bcc0221b54a210ab974))
* regenerate the wallet page for cardano-wallet-tools v0.8.0 ([a88e0a0](https://github.com/lambdasistemi/singular/commit/a88e0a0ec5e3c59ef9886970fb00d0679aa2af3c))
* say how a vault-signed write ends when the chain is slow to show it ([160fadb](https://github.com/lambdasistemi/singular/commit/160fadbba576049715cae33d6e4a20398438ad68))
* say only what holds about how a vault-signed write ends ([ae0f749](https://github.com/lambdasistemi/singular/commit/ae0f749459975ea1e16b20bec2508f4ce053a70e))
* **specs:** plan the move to cardano-wallet-tools v0.8.0 ([a690a24](https://github.com/lambdasistemi/singular/commit/a690a24e2ff3455db131b7a2905e8caf3a47bf3f))
* **specs:** record the move to cardano-wallet-tools v0.10.0 ([9623a24](https://github.com/lambdasistemi/singular/commit/9623a24539654652598d7d0b913fb69b35046732))
* **specs:** stamp the wallet tools tasks and record the v0.9.0 retarget ([721f8d1](https://github.com/lambdasistemi/singular/commit/721f8d193cc78f9988580bc8ab1fccda1d1de2e7))
* treat the rule set package site as a sibling project site ([82671c2](https://github.com/lambdasistemi/singular/commit/82671c26c66aab87aa4aa5144ec67ef246a114d9))


### For programs that build on Singular

* `Singular.CLI.Session.bundleOfRun` takes one more argument, the last: the producers of the outputs its transactions use (`Singular.CLI.BundleProducers.readProducers` reads them). A program that calls it has to pass them.

## [3.1.0](https://github.com/lambdasistemi/singular/compare/v3.0.0...v3.1.0) (2026-12-18)


### Features

* **provider:** read transactions by exact id through the lockness adapter ([c5075d5](https://github.com/lambdasistemi/singular/commit/c5075d52d05a63f567149cb252854bde767ac44d))
* **provider:** read transactions by exact id through the session ([978197c](https://github.com/lambdasistemi/singular/commit/978197cc1e0df232ec5c897a7b4060a40af3d41c))
* **provider:** the session carries a read of transactions by exact id ([f3e7d18](https://github.com/lambdasistemi/singular/commit/f3e7d18d8214c49f5ca7095495ef15e2c34ad40d))
* **provider:** the trace names the transaction read ([d8bb1f5](https://github.com/lambdasistemi/singular/commit/d8bb1f5657e43708c1cae895c5f447fa61ae170e))


### Documentation

* **provider:** the chain-provider page names the read of transactions by exact id ([cf7e673](https://github.com/lambdasistemi/singular/commit/cf7e673d4fe564825c5d56942b8810fa67d5a047))
* **specs:** mandate for reading transactions by exact id through the session ([a9b189f](https://github.com/lambdasistemi/singular/commit/a9b189ffaa44c6c8a11fbeb5918c4cdaa7b16489))
* **specs:** stamp the transaction read tasks ([1cda53e](https://github.com/lambdasistemi/singular/commit/1cda53e5c64296d74304da999c5c7687555967b3))

## [3.0.0](https://github.com/lambdasistemi/singular/compare/v2.0.0...v3.0.0) (2026-12-18)


### ⚠ BREAKING CHANGES

* the package koios-ledger-provider, its test-support sublibrary and the singular-koios program are removed. The ledger provider session has no history field, and HistoryRange, HistoryBlock and HistoryStream are removed; read a token's path with tokenPath. HistoryFailure loses HistoryDependencyCycle, MissingInBlockParent, DuplicateSpend and HistoryOrderMismatch. ChainedView loses chainedHistory and chainedHistoryStream.

### Features

* ledger provider over haskell-lockness ([e967b2d](https://github.com/lambdasistemi/singular/commit/e967b2d25d8875a34fc1387cd7abc7c0a68aed3b))
* **ledger-provider:** read a unique token's path through the session ([774a42e](https://github.com/lambdasistemi/singular/commit/774a42ea01b19cc6db4d68a8b1ac18f369e61540))
* **lockness-provider:** record each operation asked of the provider ([f59c34d](https://github.com/lambdasistemi/singular/commit/f59c34de3a0e52c09ec7aabf7179de9c4603a62e))
* **lockness-provider:** sessions and named refusals over haskell-lockness ([a7f5c61](https://github.com/lambdasistemi/singular/commit/a7f5c61481223b019b6674c44d277b1f1da8668a))
* **lockness-provider:** submit through haskell-lockness's submitter ([980e55b](https://github.com/lambdasistemi/singular/commit/980e55bef30a3969008742da731bba64794b0513))
* **lockness-provider:** walk the path of a unique token ([2429308](https://github.com/lambdasistemi/singular/commit/242930836798e7ec68950d91675f408e8008b22e))
* **registry:** commands read and submit through haskell-lockness ([13f5c32](https://github.com/lambdasistemi/singular/commit/13f5c324ab71215a058ffdcadf0f37d43d474698))
* **registry:** replay reads the state token's path ([ce74051](https://github.com/lambdasistemi/singular/commit/ce740519dfdadf388c2f26b478aec3ba3c7b4490))
* remove the Koios client; the chain is read through haskell-lockness alone ([f1dd3fe](https://github.com/lambdasistemi/singular/commit/f1dd3feb0cf4ae6e16f9e01ef0f678ffbd2e37ec))


### Fixes

* **docs,test:** name the two revisions the loader refuses on, and the record unit as coded ([688e921](https://github.com/lambdasistemi/singular/commit/688e921c09898a9bb2dc08048d26f0a074dabbcf))
* **docs,test:** say what the provider records, and assert what the loader refuses ([982dcea](https://github.com/lambdasistemi/singular/commit/982dcea355471daf228244c0fc5ac6c255b59dc2))
* **ledger-provider:** the staged view's token path stays connected ([cebb3d2](https://github.com/lambdasistemi/singular/commit/cebb3d22867d4d23c7e13df8607cd374c8bb7862))
* **lockness-provider:** a failed transaction spends its collateral ([1cc399d](https://github.com/lambdasistemi/singular/commit/1cc399da631666eebb04f04b0840d32d90310165))
* **lockness-provider:** a refused output is named ([ee8f014](https://github.com/lambdasistemi/singular/commit/ee8f014fb2e1fd4b95aa85970ce556947cf1ae08))
* **lockness-provider:** classify the adapter's session and copy its package ([020adf1](https://github.com/lambdasistemi/singular/commit/020adf1a4e4631353e6430d70eae315692c6b1fd))
* **lockness-provider:** one mapping for every refusal while acquiring ([bc4f8a6](https://github.com/lambdasistemi/singular/commit/bc4f8a6cc35bb226ebc7d7e60a0122bd86022bb8))
* **lockness-provider:** register the adapter package where packages are listed ([9953ed1](https://github.com/lambdasistemi/singular/commit/9953ed1af723e30e6795b3505ccdb80544eeb4b6))
* **lockness-provider:** the served network is read when it is another one ([2564ada](https://github.com/lambdasistemi/singular/commit/2564adaca16308dff722f08e7ca0983ac572cb2b))
* **registry:** a refused confirmation read ends the wait ([cccb5b1](https://github.com/lambdasistemi/singular/commit/cccb5b15d44a565561eb8189f02d337207c13d65))
* **replay:** a step whose scripts failed is read by its collateral ([5996244](https://github.com/lambdasistemi/singular/commit/5996244970f275504b63ba9f18d498d1e1f4e941))


### Documentation

* **conformance:** the measured reading work is calls and rows ([4e4d124](https://github.com/lambdasistemi/singular/commit/4e4d1243f5db1c07b4c123ecf79e064c08551874))
* **evidence:** name the scratch directory generically ([3a37da1](https://github.com/lambdasistemi/singular/commit/3a37da1288db8a40609c1313e1d9be7273447231))
* **evidence:** record how the replay comparison programs were built and run ([f56e976](https://github.com/lambdasistemi/singular/commit/f56e976b85f46f796de9e2fdb9deb96dcc73e930))
* **evidence:** replay two preprod registries and the manifest registry on both sides ([08f8e43](https://github.com/lambdasistemi/singular/commit/08f8e43dcd60ffd4aa888f0b58b76718c0682321))
* **evidence:** the preprod registry replays to the same history through the adapter ([17ed9d2](https://github.com/lambdasistemi/singular/commit/17ed9d26f5eab1ec5969fb1e27eb221a3c421c65))
* **provider:** a stake address the service has never seen is not registered ([98575e1](https://github.com/lambdasistemi/singular/commit/98575e1aa7f4986e631ff755055a98d793fb3493))
* **specs:** mandate for the ledger provider over haskell-lockness ([d38aca6](https://github.com/lambdasistemi/singular/commit/d38aca66e53b59d52ab2a93f6c5cab853110c301))
* **specs:** the mandate as the provider change was decided, tasks done ([10f9fab](https://github.com/lambdasistemi/singular/commit/10f9fab852b8be939e3f2eb761a03f744daed298))

## [2.0.0](https://github.com/lambdasistemi/singular/compare/v1.2.0...v2.0.0) (2026-12-16)


### ⚠ BREAKING CHANGES

* `singular wallet` is the cardano-wallet-tools wallet tree and Singular's own wallet code is gone ([#691](https://github.com/lambdasistemi/singular/issues/691)).

### Features

* a registry write signs and submits through the wallet library; the bundle, submit and sign code of Singular is deleted ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([71cca7b](https://github.com/lambdasistemi/singular/commit/71cca7b761a587d53833a7232f0d81a8e9324979))
* a registry write's key file is the shared signing key, signed by the wallet library's signer and sent by its submitter; the old flag is refused by name ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([6a8ddc2](https://github.com/lambdasistemi/singular/commit/6a8ddc25f959385677472e6fca34d3a66d4b84cd))
* mount the shared wallet command tree; remove top-level submit ([9fba9bc](https://github.com/lambdasistemi/singular/commit/9fba9bc65ab6611b31bf2d3a94fbe0e80885dd8b))
* mount the wallet command tree under wallet and read network and provider from its settings ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([9fa0ba2](https://github.com/lambdasistemi/singular/commit/9fa0ba276064a43f0f3ff970bb7331f0b7704112))
* the vault of a registry write is a setting of the wallet library; the wallet signs through the library's signer ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([7556d42](https://github.com/lambdasistemi/singular/commit/7556d42c8ef3c5505dcc148883812e28081d746b))
* the wallet commands are the shared wallet tree ([2379542](https://github.com/lambdasistemi/singular/commit/237954236a719bac03ef4008776efa67ea6132b4))
* the wallet page is the mounted tree's own, the docs, skill and tools name singular wallet submit and the shared vault settings, the vault controls of the retired commands are gone ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([2c7e9ec](https://github.com/lambdasistemi/singular/commit/2c7e9ec6f9c9fcb9b0766563362a178dc199c2f5))


### Fixes

* a configuration file that cannot be read is refused whole, the journey reads the wallet receipt it gets, the help check masks only the overview's version row ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([be3efb9](https://github.com/lambdasistemi/singular/commit/be3efb94a82dc619535bc75a052c7733bce62b29))
* a registry write carries the passphrase the shared settings resolved and opens the vault without reading the environment ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([81841f6](https://github.com/lambdasistemi/singular/commit/81841f665d3e67d62a2e0ce7abcaf6066447d2e7))
* a registry write reads the development passphrase as the wallet library does, as UTF-8 ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([5ee556a](https://github.com/lambdasistemi/singular/commit/5ee556a8f1c00516485800194e16e869d8950f54))
* open-datum --version names the wallet library as singular does ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([0924887](https://github.com/lambdasistemi/singular/commit/09248873e2d851aa6c2d7ed94ae10f824dbad6e8))
* open-datum reads the payment key file from the wallet configuration file and refuses the old flag by its replacement, the facade answers a node's rejection in the submission API's shape, the removed key variable is refused by name ([#691](https://github.com/lambdasistemi/singular/issues/691), closes [#883](https://github.com/lambdasistemi/singular/issues/883)) ([df7e0cd](https://github.com/lambdasistemi/singular/commit/df7e0cd7f1682644ba210c867afa709cc032e24c))
* the devnet Koios facade gives transaction rows the block keys Koios returns ([6fa9dfe](https://github.com/lambdasistemi/singular/commit/6fa9dfee7e0ca4bb125faa01f797aab0afe4ef00))
* the effect census follows the submit journey and the observing fixture ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([80649bf](https://github.com/lambdasistemi/singular/commit/80649bf0bfe1333f3d2151eda844eb1ee8dd1dec))
* the help names the accepted passphrase variable, an unused import is gone, the signing hook of a registry write is documented ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([8e5ff72](https://github.com/lambdasistemi/singular/commit/8e5ff72dd50576b5d2fbc2e5dd324eca9ad93096))
* the hosted checks follow the wallet mount: format, version lines, signing control inputs ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([9aa1c64](https://github.com/lambdasistemi/singular/commit/9aa1c646ecf743650e638ce170b29161a97fc83b))
* the journeys' readers name the network as a shared setting, as the registry address no longer does ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([e01e8b9](https://github.com/lambdasistemi/singular/commit/e01e8b962fde20c90bba39e24f5ced1ce39dda75))
* the no-pin refusals read the bundle decoder where the wallet library keeps it, the submit journey checks the refusal sentences, the dead sends and the chain, the removed exports name their replacements ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([28749c1](https://github.com/lambdasistemi/singular/commit/28749c14aacf3f2fb5d327fc555e00e92605f22c))
* the registry command library does not list packages it does not use ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([415ca29](https://github.com/lambdasistemi/singular/commit/415ca2984aabdd36ebc4d97ca2014f525b7950a0))
* the release checks read the two-line version identity, the documented command lines carry the network magic and the receipt rule, the contract tests do not list a package they do not use ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([9fa21fd](https://github.com/lambdasistemi/singular/commit/9fa21fd786f0fc441a4755dbe87e4beb9d74e3c2))
* the release checks read the wallet library's version line by one rule that keeps accepting the single line of releases published before it, with controls over the real printed forms ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([cbe43e5](https://github.com/lambdasistemi/singular/commit/cbe43e53989c4bbc84436fe785757a2321e1324b))
* the release-bundles Nix route step names each program literally so the hosted command checks resolve it ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([bdc8cb1](https://github.com/lambdasistemi/singular/commit/bdc8cb1927748652974bf52b85ad8c0a21f3bd00))
* the removed key variable is refused by name beside the shared one, in singular and in open-datum ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([18a5f05](https://github.com/lambdasistemi/singular/commit/18a5f05c7510db695440b711f68fa3928ebe6eeb))
* the retired settings and the shared network apply to every command, the wallet help check leaves out the program's version row ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([b3fd687](https://github.com/lambdasistemi/singular/commit/b3fd687143f822e224d57357e4811230a28c6426))
* the submit journey counts the posts the devnet facade received, per transaction, and shows it sees a second post; the removed exports map the vault-opening flow ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([0153bbf](https://github.com/lambdasistemi/singular/commit/0153bbf8228374ca17486c8e6b71ebe9111e36ac))
* the wallet help check does not ask the mounted tree for its own version ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([8f52a06](https://github.com/lambdasistemi/singular/commit/8f52a0622803a6dc2f83332ab4604078333661c9))
* the wallet version line must be a three-part release and a whole commit, and the controls reject a malformed one ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([2d792fd](https://github.com/lambdasistemi/singular/commit/2d792fd5e49c778cd132c83705be7a2d0fb0333e))


### Documentation

* devnet Koios facade transaction rows carry the block keys ([a638607](https://github.com/lambdasistemi/singular/commit/a6386079156231867ea7493542f391aa7798fe69))
* gate and failure rules for the devnet facade transaction rows ([4ce31d7](https://github.com/lambdasistemi/singular/commit/4ce31d771760cfe6e7827e4c4ce1b503a217fc4e))
* plain wording and the component build's directory in the gate ([53d049d](https://github.com/lambdasistemi/singular/commit/53d049d4e4134e6aefebf077e728c1d9f41ae313))
* **specs:** mandate for mounting the shared wallet command tree ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([8a9543f](https://github.com/lambdasistemi/singular/commit/8a9543f135e5ffd4a475eebe49117a04742fc191))
* **specs:** stamp the tasks of the wallet mount ([#691](https://github.com/lambdasistemi/singular/issues/691)) ([06cf732](https://github.com/lambdasistemi/singular/commit/06cf732242d20edf066051631e7a380e7974b277))

## [1.2.0](https://github.com/lambdasistemi/singular/compare/v1.1.0...v1.2.0) (2026-12-14)


### Features

* **chained-view:** the several-reference read through the staged transactions ([9dd9624](https://github.com/lambdasistemi/singular/commit/9dd96241586c504c3c87383dc111e06cc7e5df11))
* **cli:** a staged write refused at its startup read carries the evidence that read left ([d1ce0ab](https://github.com/lambdasistemi/singular/commit/d1ce0aba32b5f751add8cfc2084e446d37e9285f))
* **cli:** an application's own commands run through the packaged front door ([02599dd](https://github.com/lambdasistemi/singular/commit/02599dd4ca5653c81891c4c14b5e4bb727831b9e))
* **cli:** bundle-check reads an output that is not live as unresolved, follows the validity flag, and says an unwritable receipt as every command does ([064fea3](https://github.com/lambdasistemi/singular/commit/064fea3b11d3a746766a6f6b8fce316d6c811c58))
* **cli:** bundle-check writes its report as a receipt and refuses an undecodable bundle first ([a8bcaac](https://github.com/lambdasistemi/singular/commit/a8bcaac63891d3afa48ab5c46f331598d30c5e09))
* **cli:** singular bundle-check reads an unsigned bundle against the chain ([3c56294](https://github.com/lambdasistemi/singular/commit/3c5629423a1916f144b7bb94a1872786812d108a))
* **cli:** the receipts of registry inspect and the staged writes carry the session evidence ([00b8bff](https://github.com/lambdasistemi/singular/commit/00b8bffab99e62dd562e608affe11237ae1e3b5b))
* **model:** application creation binds the genuine state script ([c04ca18](https://github.com/lambdasistemi/singular/commit/c04ca18f6801d820e7227906415d08ebe2d4abbc))
* **model:** the generic state script names its application in its datum ([a70498d](https://github.com/lambdasistemi/singular/commit/a70498d0fb2da7c67751de669f683e142790bcd3))
* **model:** the state token's name commits the application, and a locator records the opening ([ae6bf97](https://github.com/lambdasistemi/singular/commit/ae6bf977e22f26d0af42011e4ad24af10b2434df))
* **offchain:** every wrapper of a session carries the several-reference read ([5e3adf9](https://github.com/lambdasistemi/singular/commit/5e3adf93724f3e72e45d077ab0fda2f3726fde3b))
* **offchain:** the reader verifies the locator, the configuration and the state before it concludes an absence ([35814f2](https://github.com/lambdasistemi/singular/commit/35814f224d6efb2bb7a18954495c072a92ee7a74))
* **offchain:** the session-site census reads every package of the repository ([2210b3d](https://github.com/lambdasistemi/singular/commit/2210b3dd5d015e5af1e7a7a7cc48ae1027003118))
* **offchain:** the state builders and encoders follow the one state script that opens a registry with its application ([afa0057](https://github.com/lambdasistemi/singular/commit/afa0057bb7500c196817efe19661d36bc7ee7c73))
* **onchain:** one state script for every registry, its name commits the application, genesis writes a locator ([c95e2b5](https://github.com/lambdasistemi/singular/commit/c95e2b52853e69ef01d70eaa6550263fe3e20291))
* **open-datum:** the creation opens the registry from the seed and its own policy, and a configuration record is never spent ([3cabb4c](https://github.com/lambdasistemi/singular/commit/3cabb4c4b3373a7b10a740c87a4fbacfda78c0b3))
* **open-datum:** the request validator is applied to the state script hash, and the creation names only the seed and the output ([931b9fb](https://github.com/lambdasistemi/singular/commit/931b9fb7ebe4fa6043bcdbc4e00a4c60e2c7a738))
* **provider:** the Koios session reads several output references in batches ([59f4538](https://github.com/lambdasistemi/singular/commit/59f45383afa6235d681336b673b5129a286a0fef))
* **provider:** the Koios several-reference read reads once per producer set and per address ([450418f](https://github.com/lambdasistemi/singular/commit/450418fc4e305385b6d11ac9679bac569bb4f4b7))
* **provider:** the Koios several-reference read repeats the exact read's rules ([d8e7520](https://github.com/lambdasistemi/singular/commit/d8e752070b9ea97a3a5888f1adb631f5cf29dffe))
* **provider:** the narrated trace of a refused read names the refusal ([aa90b26](https://github.com/lambdasistemi/singular/commit/aa90b26f43291259ab1dab2e991a05210a6ad9a5))
* record release 1.1.0 in the packaged contract table ([8280da7](https://github.com/lambdasistemi/singular/commit/8280da7b53f992daa2c4e919cdd7177d2345bffb))
* record release 1.1.0 in the packaged contract table ([96fbf5d](https://github.com/lambdasistemi/singular/commit/96fbf5d925f3c2f5d8163998930bfba45073e6e3))
* **submission:** report an unknown outcome as not known, never as refused ([e9267c9](https://github.com/lambdasistemi/singular/commit/e9267c98b4f86414dee933b4200d7ce45736406f))


### Fixes

* **cli:** a declaration that would hide a command is refused when composed ([59ff163](https://github.com/lambdasistemi/singular/commit/59ff163b91f7393ec3db224b809b47e78b105874))
* **cli:** a staged command refused by a provider failure keeps the session evidence ([4547c97](https://github.com/lambdasistemi/singular/commit/4547c97293eaf0937f62ff8d2a31dbdc248545fe))
* **cli:** a staged command that refuses before it acquires a session says it had no session evidence ([f2e06ad](https://github.com/lambdasistemi/singular/commit/f2e06ada60306df5567c772f41a3c402939e0e7e))
* **cli:** a submitted event names the slot the bundle was planned at, not a tip it did not observe ([162133a](https://github.com/lambdasistemi/singular/commit/162133af17ad0e85fa9474d9adcf32483e693dc4))
* **cli:** a vault run and singular submit show each transaction as it is signed, submitted and confirmed ([507f23d](https://github.com/lambdasistemi/singular/commit/507f23dc93a0e94012c8e8d64e94832d605d038f))
* **cli:** a wait that gave up ends as a receipt, a window is closed only when it truly is, and a failure shows no result keys ([7d2baa0](https://github.com/lambdasistemi/singular/commit/7d2baa05343f1dbd8b46176dc84f86729654118e))
* **cli:** a wait that gave up ends as a timeout receipt, and a window the chain passed ends as closed ([e1fe75b](https://github.com/lambdasistemi/singular/commit/e1fe75b9aebb2bdfc3dbf10836617816d26c8cc0))
* **cli:** a window is called closed only when its upper slot was resolved and the chain is past it ([a485936](https://github.com/lambdasistemi/singular/commit/a48593680b16600385814a1cd7efe777c468342c))
* **cli:** at a terminal a command's receipt is a short summary and a file ([a8e6791](https://github.com/lambdasistemi/singular/commit/a8e6791f51a9ac167fe3113185a119bbfdd67296))
* **cli:** at a terminal a command's receipt is a summary and a file ([b03ae2a](https://github.com/lambdasistemi/singular/commit/b03ae2ade8d73810bce087e713cff3a7e743099d))
* **cli:** bundle-check says an unwritable receipt in the running program's name ([4f457af](https://github.com/lambdasistemi/singular/commit/4f457afb6197b01501f8d1fc112ad51120591c49))
* **cli:** each transaction of a vault run and of singular submit is narrated through the run's tracer ([22f31a0](https://github.com/lambdasistemi/singular/commit/22f31a0be8ff16fd92c6bd1e1d57c7deec3562f5))
* **cli:** nested groups in any declaration order, and Singular's in-run refusals in the application's name ([9db5648](https://github.com/lambdasistemi/singular/commit/9db56482edee0ba8928ff4b21498f7f3918c15ae))
* **cli:** the automatic receipt file is private, and a failed diagnostic never changes the outcome ([134c4a6](https://github.com/lambdasistemi/singular/commit/134c4a627e66389ba0eadb43f74ec68a90d83ba4))
* **cli:** the narration of a send reads nothing of its own ([72088b3](https://github.com/lambdasistemi/singular/commit/72088b3b65456003bb4fbd35041af1d0cc188b6e))
* **cli:** the packaged executable builds, lints and passes the ownership census ([b755e5d](https://github.com/lambdasistemi/singular/commit/b755e5d79863084330a565e35ba8cdf862364b0d))
* **cli:** the summary shows a command's result keys only when it succeeded ([e98ed63](https://github.com/lambdasistemi/singular/commit/e98ed63c2f54da5846ecba37532d6ec05e7c31a7))
* **conformance:** the merged project names the two new packages under offchain/ ([b2c1144](https://github.com/lambdasistemi/singular/commit/b2c1144aa30673d1b063a1ca901e4f824ba258a5))
* **docs:** a main library's package record names its package ([9e6f991](https://github.com/lambdasistemi/singular/commit/9e6f9913da69d12f1c8384565e8efe22602a8cce))
* **docs:** the API reference follows the Koios modules and the interface package ([31a63c6](https://github.com/lambdasistemi/singular/commit/31a63c6a25150091372f3984e45f44cc4ddac2bc))
* **koios:** a batch never exceeds the rows the service answers in one request ([9ec7275](https://github.com/lambdasistemi/singular/commit/9ec7275c5d5c331b3719bb1254689c120199c9eb))
* **koios:** hold each wire amount to the output-value domain before summing ([186fe5e](https://github.com/lambdasistemi/singular/commit/186fe5e650a4d9d6cbc248601210bdd8767bbc0b))
* **koios:** hold every unpaged answer to the smaller of the page size and the row cap ([07a8411](https://github.com/lambdasistemi/singular/commit/07a84114e0c1dd8e5baf9d5bd7e731339933e67c))
* **koios:** refuse an asset_utxos row that does not hold the asked asset ([4d0c102](https://github.com/lambdasistemi/singular/commit/4d0c102faf70bf87c306062a9d4e9665e8fb49ed))
* **koios:** refuse an unpaged 206 before reading its body ([28ef974](https://github.com/lambdasistemi/singular/commit/28ef974e49cd5334312f358b1fa2266130872059))
* **koios:** refuse an unpaged answer that says it is partial ([fc9c804](https://github.com/lambdasistemi/singular/commit/fc9c8042afc4d837c6b4e18868e5205dddb37deb))
* **koios:** send a batch of references in requests of at most one page ([7518d2b](https://github.com/lambdasistemi/singular/commit/7518d2b097cfcaa502b5d44db241a3febdcba7ce))
* **model:** an active reader answer needs the state evidence ([b798073](https://github.com/lambdasistemi/singular/commit/b798073bf134d269f9d85066f5f2e13b9b2e3822))
* **model:** genesis names another script as application; creation shows the root datum ([f3ebf71](https://github.com/lambdasistemi/singular/commit/f3ebf71a541b3ba65d524c6d9ec3c2f1e53b944b))
* **model:** ledgers and checkers follow the design that names the application in the state token ([d24b1f5](https://github.com/lambdasistemi/singular/commit/d24b1f578a3f4272713d337f983639a289cc8dea))
* **model:** one creation transaction, the configuration at the application's policy, and the history of a registry's opening ([eb8845b](https://github.com/lambdasistemi/singular/commit/eb8845bcb328a403587bcfcbc682b895d13f042a))
* **model:** reader inventories follow the reader statements, and the restated investigation statements are declared ([3a09dad](https://github.com/lambdasistemi/singular/commit/3a09dad20b25f29f76e4bf97f0ac8ad2bb151fce))
* **model:** the axiom audit lists the configuration-at-other-credential refusal ([5639361](https://github.com/lambdasistemi/singular/commit/56393613e3c08e9b32577312d6b274cdaf066aeb))
* **model:** the configuration spend guard at the address creation writes, a complete census of the reader's evidence, and the same locator for the life of a registry ([d938136](https://github.com/lambdasistemi/singular/commit/d938136d4c71d61d3ff24fbfaf679ef467048ae0))
* **model:** the dropped-mint control edits the configuration mint guard as now spelled ([ff61738](https://github.com/lambdasistemi/singular/commit/ff617387e1c1d1007a21f524a35c2cf6ed1663db))
* **model:** the open-datum reader corpus check expects the 51 generated rows ([05fa2c6](https://github.com/lambdasistemi/singular/commit/05fa2c67606aa05e45ac81ea352796308e63e1d2))
* **model:** the registry statements name the genesis transaction of the history, not a free witness ([61b52f5](https://github.com/lambdasistemi/singular/commit/61b52f59560047dc5fcfdfde9c4e7868f697ce82))
* **nix:** record the commit time as lastModified for the CHaP 887d73ce lock entries ([8e9fdf4](https://github.com/lambdasistemi/singular/commit/8e9fdf474147c4a49d6c6197f63b9b50a81d6ad2))
* **nix:** record the commit time as lastModified for the CHaP 887d73ce lock entries ([48cee8b](https://github.com/lambdasistemi/singular/commit/48cee8bbc70f653c841c5af378a66bf91d9a68b6))
* **offchain:** a program that composes no application refuses to create a registry before it sends anything, and the rows bind what they name ([90ce169](https://github.com/lambdasistemi/singular/commit/90ce1695f95c5b3cf1f2923fbeffbc33053aa89c))
* **offchain:** fixture worlds that answer a reference supply the several-reference read ([cc98fe6](https://github.com/lambdasistemi/singular/commit/cc98fe6a37bba4920ced935e432aa0abad6221ec))
* **offchain:** tag the backend suite, repair open-datum's cabal stanza, regenerate the IO sites ([49b3e0f](https://github.com/lambdasistemi/singular/commit/49b3e0f31803c3c524f554bd756a7e4dc3805f8b))
* **offchain:** the provider loop, the fixture refresh and the decision table follow the moved corpus ([4e073f2](https://github.com/lambdasistemi/singular/commit/4e073f2fd19df815b21a3a31bbfbaa4ab92aa870))
* **offchain:** the reader recognises the configuration by its record and refuses a negative term, and never narrows a locator's output index ([d6fbef3](https://github.com/lambdasistemi/singular/commit/d6fbef35bc2db5695b1afd10648a6001cd921b96)), closes [#863](https://github.com/lambdasistemi/singular/issues/863)
* **offchain:** the release-agreement case asks only the releases that serve the record's own contract ([765361a](https://github.com/lambdasistemi/singular/commit/765361a4b96f69e181dcc089f31fa609c1f0c918))
* **offchain:** the release-agreement case asks only the releases that serve the record's own contract ([b76ee45](https://github.com/lambdasistemi/singular/commit/b76ee455d190775c9130a230ccc70d5a74e66da7))
* **offchain:** the releases of the record's own contract are read from its application row, and the case checks them against the rows ([67500d8](https://github.com/lambdasistemi/singular/commit/67500d805eca65c738f1bf385cd482bb581797f0))
* **open-datum:** drop the dependencies of the copied test helpers ([6a00098](https://github.com/lambdasistemi/singular/commit/6a0009881d2f415641d9dd59e7e0ff7cac366582))
* **open-datum:** the five terms of a configuration are natural numbers, in the creation and in the reader of the record ([1fd3622](https://github.com/lambdasistemi/singular/commit/1fd3622c385d4a44529721e441bc17a075ade042)), closes [#863](https://github.com/lambdasistemi/singular/issues/863)
* **open-datum:** the no-pin refusals executable no longer lists the backend package it does not import ([e20c19c](https://github.com/lambdasistemi/singular/commit/e20c19c829fb2ddc320f0b292e2a11d0d571def6))
* **provider:** a refusal is published as a bounded allowlist of its safe fields ([c37b390](https://github.com/lambdasistemi/singular/commit/c37b390a0985286ccaf4342560097405afaa7779))
* **provider:** an answer is published only when its read began and ended answered, and a local failure is named by its class ([49435b3](https://github.com/lambdasistemi/singular/commit/49435b3c6399cee70123e12965d87ae060cfc986))
* **provider:** each submission's end settles its own exchange, whichever submissions overlap ([9565a38](https://github.com/lambdasistemi/singular/commit/9565a38b3ceafe61180e493c7c36179a1a01f37f))
* **provider:** the Koios read batches the distinct producers of the whole ask ([cce391f](https://github.com/lambdasistemi/singular/commit/cce391f2f8857009d71ff5fec436e4bea429c9bc))
* **provider:** the public refusal names its call as the code does and keeps a decoding position's quoting ([1a643a8](https://github.com/lambdasistemi/singular/commit/1a643a8a274c0ced163c9bd804462d5e8c9014ae))
* **provider:** the raw bytes of a pinned time source are published only when the source validates ([126ed26](https://github.com/lambdasistemi/singular/commit/126ed263f3730298b068e5004b01dba74a4460e4))
* **release:** the bundle reads the interface package's data directory ([ce38e74](https://github.com/lambdasistemi/singular/commit/ce38e749bd741ccc5ecb0672b28ac030d32cb198))
* **submission:** check the returned id at the provider and say the outcome is not known ([73318ad](https://github.com/lambdasistemi/singular/commit/73318ad9ec0bd5b39c20d7ca8d1dbda4bc15ad0e))
* the launcher keeps no record of its exchanges and no archive of archives ([fff520e](https://github.com/lambdasistemi/singular/commit/fff520e6a3b01042cecff33b7a24eb6506b5d208))
* the smoke observer appends and keeps each event under one lock ([0daccc0](https://github.com/lambdasistemi/singular/commit/0daccc0231c04feaf620607c2a9147040946f61b))
* **tools:** the application of a build is its request validator with the state validator hash applied ([c0fd442](https://github.com/lambdasistemi/singular/commit/c0fd4426de25619d98b6e497c618d1ceed18b692))
* **tools:** the decision table resolves a moved recording without rewriting a receipt ([19d17a9](https://github.com/lambdasistemi/singular/commit/19d17a932717c101a15cbcdf68ebbfc221f95300))
* **tools:** the decision-table controls and the provider loop clean up after themselves correctly ([f38a4d5](https://github.com/lambdasistemi/singular/commit/f38a4d5e2b5e1c71ac5210038aaa92f77dc6001b))
* **tools:** the installed journeys compare with the configuration-token creation reference ([ab09a90](https://github.com/lambdasistemi/singular/commit/ab09a9018febcaeee986ca7696b80961bf03fa68))
* **tools:** the inventories and the open-datum project follow the package split ([9dc1050](https://github.com/lambdasistemi/singular/commit/9dc10502bbf43da0a7b49471b4371d86ff5bae35))
* **tools:** the journeys name a registry by the state token its creation reports, and compare creations with a reference of this design ([d57e603](https://github.com/lambdasistemi/singular/commit/d57e6030c94e0a28e3e5244c0dad8261fd83090e)), closes [#855](https://github.com/lambdasistemi/singular/issues/855)
* **tools:** the journeys read the application policy of a registry as the request validator with the state hash applied, and create every registry through the application ([fa643b2](https://github.com/lambdasistemi/singular/commit/fa643b2135246334a7e67a2d1fd9427b42e2daad)), closes [#855](https://github.com/lambdasistemi/singular/issues/855)
* **tools:** the over-declared change control plants its own retained title ([904a8c0](https://github.com/lambdasistemi/singular/commit/904a8c003cbe2f0bfd5229679ba722fdb0636677))


### Documentation

* **389:** plan the unpaged-answer refusal and the read-only smoke ([279ecaf](https://github.com/lambdasistemi/singular/commit/279ecafff8bf775b868c221bdc4a237613920962))
* **koios:** a split utxo_info is identified by reference, not by position ([62878fe](https://github.com/lambdasistemi/singular/commit/62878fea37018989ccb259e41e5d90e91231f679))
* **koios:** link the smoke evidence by file, not by directory ([e8c2b57](https://github.com/lambdasistemi/singular/commit/e8c2b573c8d2589a2959cf71f62f1351f018897e))
* **koios:** name the executables and directories of the smoke instead of local paths ([8c22d8b](https://github.com/lambdasistemi/singular/commit/8c22d8b0b456526b83eb671b8e3a405353cb7916))
* **koios:** phase logs for every form of the smoke, and where session facts are recorded ([d462f75](https://github.com/lambdasistemi/singular/commit/d462f75875e3343aeb2284a176fdc3c4b084412e))
* **koios:** record the read-only public preprod smoke of the client calls and commands ([b0a6ac1](https://github.com/lambdasistemi/singular/commit/b0a6ac1944764bc8318811e512f28a096bb29047))
* **koios:** the client page links the backend sources by repository URL ([4b3417a](https://github.com/lambdasistemi/singular/commit/4b3417a5d05a2dd3ddf6dbc2babdec371a5e1578))
* list the bundle inspection module in the API reference ([01d89e5](https://github.com/lambdasistemi/singular/commit/01d89e54bb8c324daca3144ac4c16c4046108f7b))
* **model:** the reader's state evidence covers every answer that rests on a registry ([e17c61c](https://github.com/lambdasistemi/singular/commit/e17c61c55803581ebb314a9026d1356a159884fb))
* **skill:** an agent skill for singular and open-datum, with a check that it names only what the built programs have ([0a84b05](https://github.com/lambdasistemi/singular/commit/0a84b05feb7eb17285d690a21fdf45efe2080791))
* **skill:** cite the help of a command without writing it as a command line; lint the check ([8a0750c](https://github.com/lambdasistemi/singular/commit/8a0750cbc91d385b7dc30ce16b466b537534ff35))
* **skill:** judge each command line by the program's own usage ([982975c](https://github.com/lambdasistemi/singular/commit/982975cd6a0a3f58f4fd8ba9b3d7438523a4cb49))
* **skill:** leave another program's command line out of the flag rule ([6e4a029](https://github.com/lambdasistemi/singular/commit/6e4a029cd4ae7721289f37e8e1ac31d69a2112ad))
* **skill:** name the demo shell by its subdirectory flake reference ([fdb9dd7](https://github.com/lambdasistemi/singular/commit/fdb9dd7fb07ed3c61d8231b9f4228b15ebe655a4))
* **skill:** name the demo shell entry with the environment cleared ([e345239](https://github.com/lambdasistemi/singular/commit/e34523959c781f49846a5bd8948f8ba32c7aec67))
* **skill:** refuse extra words after a command that takes no operand ([10fea5a](https://github.com/lambdasistemi/singular/commit/10fea5a9025b7f78fd44f645effefb71e0588f03))
* **skill:** repairs from the first rehearsal ([b6ee475](https://github.com/lambdasistemi/singular/commit/b6ee475bb854a194e1fa622d79c578f21072b7ee))
* **skill:** the demo shell sets its PATH last, after the person's own startup file ([1ffe981](https://github.com/lambdasistemi/singular/commit/1ffe98161ecd68a33dcad27d946381a77e519864))
* **skill:** unlisted command words and shell redirections in the line check; provider notes ([6b27d24](https://github.com/lambdasistemi/singular/commit/6b27d2489c9328dce092b1729ae4a5e7526481ba))
* **skill:** valid YAML frontmatter, no agent-run chain reads, whole-path command check ([608e1be](https://github.com/lambdasistemi/singular/commit/608e1beed22f1ec72b713ef02a0ecd8ca901139d))
* **specs:** application commands accepted ([9b7b528](https://github.com/lambdasistemi/singular/commit/9b7b528429b5ab0b6d30d654f4c376311b76a4c3))
* **specs:** bundle inspection accepted ([bc69c98](https://github.com/lambdasistemi/singular/commit/bc69c98619833f04e49507bd8c061cf60556276b))
* **specs:** issue 851 gate v2 — the separation steps of the component build job ([94d2a60](https://github.com/lambdasistemi/singular/commit/94d2a60d80039e35c81e70d3ee66938d47a58b8e))
* **specs:** issue 851 mandate — read several output references, live and missing ([ca59d61](https://github.com/lambdasistemi/singular/commit/ca59d618ff2606f5bbf1c9124adb6e827e9b3c1d))
* **specs:** issue 851 mandate v2 — Koios batches per producer and per address ([e15ad2c](https://github.com/lambdasistemi/singular/commit/e15ad2c444da7dce5750f489ef0641742487b3d4))
* **specs:** issue 851 mandate v3 — release refusal through the chained view ([646851d](https://github.com/lambdasistemi/singular/commit/646851df4317768db6ad2f3bd7e1b970a98de88a))
* **specs:** issue 851 tasks done ([2b09c62](https://github.com/lambdasistemi/singular/commit/2b09c62740bc7be1bd38a100694d34a9a2093985))
* **specs:** mandate for a submission whose outcome is not known ([9ff215e](https://github.com/lambdasistemi/singular/commit/9ff215ea09c0d1e9c242bc1d5f148dfd2ffb0d66))
* **specs:** mandate for application commands in the packaged front door ([ce1c687](https://github.com/lambdasistemi/singular/commit/ce1c687e71aed530906535f746636d420d391e14))
* **specs:** mandate for checking an unsigned bundle against the chain ([7c76b4f](https://github.com/lambdasistemi/singular/commit/7c76b4f81c714d3a2c93d89ae4f5e08c2eaa7209))
* **specs:** name the expired Actions job instead of linking it ([fc3da3c](https://github.com/lambdasistemi/singular/commit/fc3da3c75364c892b644d3e04cf5030360c0dbf9))
* **specs:** submission outcome accepted ([cffd8fc](https://github.com/lambdasistemi/singular/commit/cffd8fc3ea4f4e19be4fbc3591e205d4c0ca394b))
* **specs:** the generic state script and the application named in its datum ([d02899a](https://github.com/lambdasistemi/singular/commit/d02899a44a41d288fa90843094b06b1f734d8410))
* **specs:** the one-shot configuration token contract ([f8dc2ae](https://github.com/lambdasistemi/singular/commit/f8dc2ae3ca23e7732955362cf00f8e0a25f08104))
* **specs:** the smoke evidence without machine-local text, and the merged-head run at the repaired head ([2912f96](https://github.com/lambdasistemi/singular/commit/2912f96c4346c358ab03947877fdc51b4eaa58bd))
* **specs:** the smoke of the five read-only commands, before and after the merge with main ([d9b0682](https://github.com/lambdasistemi/singular/commit/d9b06822e64074f6129770f338ff375cf6dafa01))
* **specs:** the state datum names the application ([0189042](https://github.com/lambdasistemi/singular/commit/01890427cfaa847b672f349f974fffc9920f18fd))
* **specs:** the state token's name binds the application ([e09623e](https://github.com/lambdasistemi/singular/commit/e09623e446fb67625c83c920b92bf690f87c30d8))
* **specs:** the verifier reads the evidence field as the receipt holds it, and the evidence folders replay offline ([f95c0ca](https://github.com/lambdasistemi/singular/commit/f95c0cae509909ee4c408b186b1dfc08e3d3870c))
* **spec:** the baseline command applies the patch by an absolute path taken from the branch checkout ([883fc4d](https://github.com/lambdasistemi/singular/commit/883fc4d3a742f51a22d4fdd6e3d0c81cd7d5e838)), closes [#855](https://github.com/lambdasistemi/singular/issues/855)
* **spec:** the batch limits under the recorded preprod parameters, measured again with the configuration token scripts ([75bd1f3](https://github.com/lambdasistemi/singular/commit/75bd1f311324445e33716079ac6bf026446e80c6)), closes [#855](https://github.com/lambdasistemi/singular/issues/855)
* **spec:** the compiled hash of the state script moves, and its declaration ([e597416](https://github.com/lambdasistemi/singular/commit/e5974169926d42bcfd217644a4a44a4d2f3c315d))
* **spec:** the cost of a genesis and a fold, and the theorems with the tests that bind them ([71302d8](https://github.com/lambdasistemi/singular/commit/71302d8a9e5a84ac2c17da8e8b33f1cbad08ec74))
* **spec:** the measurements name the revision of this branch and of origin/main ([8397e91](https://github.com/lambdasistemi/singular/commit/8397e91f551ac59fed145d4f7808155aa429b1e2)), closes [#855](https://github.com/lambdasistemi/singular/issues/855)
* **spec:** the origin/main baseline of the measurements is reproducible: the patch, the commands and both raw outputs ([e7b1009](https://github.com/lambdasistemi/singular/commit/e7b10096f05ddf3a2045e7b3f7af8856eac64238)), closes [#855](https://github.com/lambdasistemi/singular/issues/855)
* **spec:** the state token's name commits the application; a locator records the opening ([88457cc](https://github.com/lambdasistemi/singular/commit/88457cc11c8a3037a261d39f70cb5e933dbddcde))
* the batch limit pages follow the batch measurement of the configuration token scripts ([f9563d2](https://github.com/lambdasistemi/singular/commit/f9563d2b67f7a87375c8d9f2ca519e772c6c2719)), closes [#855](https://github.com/lambdasistemi/singular/issues/855)
* the creation-cost page says its comparison is historical and names the versions measured ([1e41cd3](https://github.com/lambdasistemi/singular/commit/1e41cd3cd3c19cd928d4bed3adea55bd932ba018)), closes [#869](https://github.com/lambdasistemi/singular/issues/869)
* the exchange of a submission follows the disclosure rule of a read ([96c2294](https://github.com/lambdasistemi/singular/commit/96c22944b73a01760bca0315b1bec2d331b018c0))


### Automation

* host the Koios backend suite and the package checks ([e988461](https://github.com/lambdasistemi/singular/commit/e988461dc18d51ac8fd0ae379b44d306fa2d8375))
* **release:** the bundle scope follows the contract table and the package files ([5267b2d](https://github.com/lambdasistemi/singular/commit/5267b2d4b8d41c0aa1c404349d5078a85fb05bcf))

## [1.1.0](https://github.com/lambdasistemi/singular/compare/v1.0.0...v1.1.0) (2026-11-04)


### Features

* record release 1.0.0 in the packaged contract table ([3c19abb](https://github.com/lambdasistemi/singular/commit/3c19abbd96825b263f4848132f9d23021050b9f6))
* the packaged contract table records release 1.0.0 ([5853c3b](https://github.com/lambdasistemi/singular/commit/5853c3b0ed1bf57f1a6426c3def135421d3b78ea))


### Fixes

* an automatic fold that finds nothing says Koios may not list the request yet ([248af54](https://github.com/lambdasistemi/singular/commit/248af54b74ceab39fd413e286785c59bea0e1351))
* an automatic fold that finds nothing says Koios may not list the request yet ([edd989f](https://github.com/lambdasistemi/singular/commit/edd989f8664009cff87a468582e6790051730769)), closes [#815](https://github.com/lambdasistemi/singular/issues/815)


### Documentation

* stamp the last tasks of the 1.0 release ticket ([8e3bd9a](https://github.com/lambdasistemi/singular/commit/8e3bd9aa6a5d7540114e657db993b77fd377a633))

## [1.0.0](https://github.com/lambdasistemi/singular/compare/v0.19.0...v1.0.0) (2026-10-31)


### test

* record the public test network's protocol parameters and measure the batch limits under them ([7e97b03](https://github.com/lambdasistemi/singular/commit/7e97b03feb3897fc40cec765d4feb68b2b8dbf01))


### Features

* name the release that serves a registry the installed commands do not ([0dafcc3](https://github.com/lambdasistemi/singular/commit/0dafcc332cc05cf089b40c581ab8f69ee1d2ca4b))
* name the release that serves a registry the installed commands do not ([0823463](https://github.com/lambdasistemi/singular/commit/0823463a6b9ce2066cbbfb6162a9959f1ff0f592))
* record every published release in the packaged contract table ([2aa90ed](https://github.com/lambdasistemi/singular/commit/2aa90ed26430fbbc068744dd2fab0ec0f270f1d0))
* record release 0.19.0 in the packaged contract table ([bc1814d](https://github.com/lambdasistemi/singular/commit/bc1814d2036a7f4013726ced65d49c1dddcca2cc))


### Fixes

* a fold no longer reports the configuration output as skipped ([d169f8c](https://github.com/lambdasistemi/singular/commit/d169f8c6c0e8ee29d2c5a8c1ab9ee2bab8748a52))
* a fold no longer reports the configuration output as skipped ([dd457dc](https://github.com/lambdasistemi/singular/commit/dd457dc195522d6a33f277c36c13f27301142fda))
* booking a registration refuses a key the registry state rules out ([0f309d3](https://github.com/lambdasistemi/singular/commit/0f309d3845d14546e38dc2c4e6e054562234d242))
* booking a registration refuses a key the registry state rules out ([df53cce](https://github.com/lambdasistemi/singular/commit/df53cce0692c2580f33b8f33969fd68c409d673e))
* bundle smoke libc check no longer fails on a closed pipe ([0a651f0](https://github.com/lambdasistemi/singular/commit/0a651f0afc71d5b387b8ddf0dc84c675d98839fd))
* bundle smoke libc check no longer fails on a closed pipe ([e209d0e](https://github.com/lambdasistemi/singular/commit/e209d0ee9e168ee2cd6c1f65703dd303c7cbf2bc))
* every built transaction carries a validity upper bound ([b8f9dc0](https://github.com/lambdasistemi/singular/commit/b8f9dc0e3f697b69abdabcac0ca13c7066207d05))
* every built transaction carries a validity upper bound ([3d1e987](https://github.com/lambdasistemi/singular/commit/3d1e9871a1696198ae11d75a6457d2f295d0228b))
* keep the release verifier's builds alive until it finishes ([e79309d](https://github.com/lambdasistemi/singular/commit/e79309d848309d2e69700b4d175bf4e526f75645)), closes [#659](https://github.com/lambdasistemi/singular/issues/659)
* publish the configuration behavior as its own conformance row ([bc74d4f](https://github.com/lambdasistemi/singular/commit/bc74d4f625da4c8c761356f2233e6fba662d03ab))
* start the verified-release job from clean directories ([257126e](https://github.com/lambdasistemi/singular/commit/257126eda97427108e92da722e85bf5b1b76bd7d))
* start the verified-release job from clean directories ([cc1d798](https://github.com/lambdasistemi/singular/commit/cc1d798440ab60e4daa0a7907137c9689f43e35d))


### Documentation

* compute one decision table for the release and state what it assumes ([fd43f48](https://github.com/lambdasistemi/singular/commit/fd43f48909f036342d297d0fadfe738ff7ab9c88))
* compute one decision table from the creation and batch receipts ([ac2306f](https://github.com/lambdasistemi/singular/commit/ac2306f8980311941060bdfcbfe43e9ef06dad81))
* compute the compatibility record and point the release notes at it ([d293355](https://github.com/lambdasistemi/singular/commit/d29335534c705e18b355def4deceb313618e75a9))
* compute the compatibility record from the packaged release table ([0bb2011](https://github.com/lambdasistemi/singular/commit/0bb201167963936468d175f3707ac296a331ab93))
* describe the key file as a supported signer ([35f422c](https://github.com/lambdasistemi/singular/commit/35f422c37248586396ceb826be4d9b3fb29dc602))
* drop the removed outlay module from the API reference ([14300f4](https://github.com/lambdasistemi/singular/commit/14300f4bbced841629cefba3f2a4119ac18bb65d))
* plan how a fold treats the configuration output ([f872185](https://github.com/lambdasistemi/singular/commit/f8721852a141330c62a788d85086078c2dbe800e))
* plan retiring the legacy command layer ([4bffcd2](https://github.com/lambdasistemi/singular/commit/4bffcd2d27c8386ab2313d5e73a5231690fa7d37))
* plan the early refusal of a key the registry state rules out ([20fec24](https://github.com/lambdasistemi/singular/commit/20fec2498f2af2251b84026a22a0453acc9715e3))
* plan the hand-built transaction refusals on a development network ([#764](https://github.com/lambdasistemi/singular/issues/764)) ([7636fe2](https://github.com/lambdasistemi/singular/commit/7636fe249dab24b7b3cbbeecf80f759fede0f11e))
* plan the validity upper bound on every built transaction ([ca98048](https://github.com/lambdasistemi/singular/commit/ca980481c62ab3fb2c1bf2688f8a53272fb0be42))
* point the release notes at the compatibility record ([1ed369f](https://github.com/lambdasistemi/singular/commit/1ed369f0c33ebf763c7ae76e9b7a704a786294ad))
* published pages state the decision instead of citing a record ([2cb5ca9](https://github.com/lambdasistemi/singular/commit/2cb5ca94496cab3f47ddfbef465c085302598734))
* published pages state the decision instead of citing a record ([8d5c9e9](https://github.com/lambdasistemi/singular/commit/8d5c9e9105fa41f0526e88bd742e71fabd0f5d68))
* say booking refuses a key the registry state rules out ([c810446](https://github.com/lambdasistemi/singular/commit/c81044602797b4ea6c48a0af7a98d99a312d2096))
* say every transaction ends within the hour and a lapsed bundle frees its wallet ([52f09a2](https://github.com/lambdasistemi/singular/commit/52f09a2882bfb50feb66012ffe98321708175cd6))
* say the key file is a supported signer and the vault is recommended ([5c40292](https://github.com/lambdasistemi/singular/commit/5c40292d1217dca5418166b01663efbe86b2a2d9))
* say what a skip in a fold receipt means ([d9bb983](https://github.com/lambdasistemi/singular/commit/d9bb9830b7f9dcc85585c2d13474808bc7210353))
* **specs:** record the table freshness ruling, the accepted tasks and the exact journey claim ([93d8c15](https://github.com/lambdasistemi/singular/commit/93d8c1506d64a4c575fb328e22d218d7fde0a42e))
* **specs:** say which journey verdicts are read from the chain ([60cb255](https://github.com/lambdasistemi/singular/commit/60cb2558278c5d1ac3ee65fb26f81fa4c365b422))
* **specs:** settle table freshness and add the refill after the tag ([2ca1eef](https://github.com/lambdasistemi/singular/commit/2ca1eef6709f15549ffe87f5144f55f92b706a46))
* **specs:** stamp the accepted recognition tasks ([f368a66](https://github.com/lambdasistemi/singular/commit/f368a669a73bd55334474e7626800bedba7070d5))
* stamp the delivered tasks of the 1.0 release ticket ([64a3ab0](https://github.com/lambdasistemi/singular/commit/64a3ab03bffdb77fd126739fcb0541637d5a89cb))
* stamp the tasks of retiring the legacy command layer ([e88195a](https://github.com/lambdasistemi/singular/commit/e88195a3f6631895cac579f166f9f370520b2742))
* state the decision in the API reference instead of the record identifier ([9a7ddd0](https://github.com/lambdasistemi/singular/commit/9a7ddd0b08eadcb1f67aa2d0c1058759ad116a5f)), closes [#807](https://github.com/lambdasistemi/singular/issues/807)
* state what the release assumes and does not establish ([4a67556](https://github.com/lambdasistemi/singular/commit/4a6755661e40055fbbdae1540549b70cf6de406e))
* the key file is a supported signer, and the API reference states decisions ([6c4c9d9](https://github.com/lambdasistemi/singular/commit/6c4c9d9ec459f2ecf94d7626cbf23e5fc3984753))


### Automation

* hand-built transactions refused by the deployed validators on a development network ([7fd584e](https://github.com/lambdasistemi/singular/commit/7fd584e312894e9b115b884470150d379ae45711))
* refuse hand-built transactions beside accepted controls on a development network ([#764](https://github.com/lambdasistemi/singular/issues/764)) ([b1ddd79](https://github.com/lambdasistemi/singular/commit/b1ddd794054d7fe6fd4937ba392a315e1f33b544))
* run the macOS jobs on the macos-15 runner image ([bb2b0f8](https://github.com/lambdasistemi/singular/commit/bb2b0f87d28327fc6956c132c7a2794b130c6945))
* run the macOS jobs on the macos-15 runner image ([0e199a1](https://github.com/lambdasistemi/singular/commit/0e199a15fd826fce58832a956315d673435740ef)), closes [#802](https://github.com/lambdasistemi/singular/issues/802)

## [0.19.0](https://github.com/lambdasistemi/singular/compare/v0.18.0...v0.19.0) (2026-10-30)


### Features

* **cli:** discover and account for public fold batches ([298bcbd](https://github.com/lambdasistemi/singular/commit/298bcbdb85debffa59f31070b3ca84c52a98f404))
* fold the largest fitting public batch ([d9079b4](https://github.com/lambdasistemi/singular/commit/d9079b43056899814e4e0b6500af4cc27eeb430c))
* **fold:** discover pending requests and fold the largest fitting batch ([8b3f808](https://github.com/lambdasistemi/singular/commit/8b3f8081cea0eef1e81aebcb0c8618913376331d))
* **fold:** discover pending requests from public approvals ([a062754](https://github.com/lambdasistemi/singular/commit/a062754a9b4f57256f1ddbd5ffe4315ded60cefb))
* **fold:** skip individually unfoldable public requests ([c102db9](https://github.com/lambdasistemi/singular/commit/c102db9c66a908ca405fa8bd50c0d7f7a1f17eab))
* **measurement:** measure the largest registry batches under recorded preprod parameters ([8eab2cc](https://github.com/lambdasistemi/singular/commit/8eab2cc864092e69ceb2b9b52e97c22a1d94dbd1))
* publish batch requirements with computed conformance standings ([9213019](https://github.com/lambdasistemi/singular/commit/921301926aab2f062582334088143d02d086060a))
* **state:** explain verified reference reuse and independent creation ([3ff8449](https://github.com/lambdasistemi/singular/commit/3ff8449a5bb0386e476f311ee2c7a0e20045bee4))


### Fixes

* bind registration approvals to the full holding address ([02342fa](https://github.com/lambdasistemi/singular/commit/02342fa86940fdb39677d6f67d949b162d018b84))
* **ci:** preserve required workflow job names ([e67053b](https://github.com/lambdasistemi/singular/commit/e67053ba0db9852e99b3f1855c3f6b5d19800039))
* commit the full holding address in registration approvals ([bd354da](https://github.com/lambdasistemi/singular/commit/bd354da787908694f6695f6f6035878c72e22be0))
* **lint:** use fromMaybe in batch measurements ([c1f7a17](https://github.com/lambdasistemi/singular/commit/c1f7a175d32c28859473c2ac6edadb6b29292106))
* measure batch capacity with every required key witness ([ece2601](https://github.com/lambdasistemi/singular/commit/ece2601735eb647b40e5a2930fe160ebb76c37e8))
* price spent reference scripts through the ordinary builder ([bd4e291](https://github.com/lambdasistemi/singular/commit/bd4e291a2e6247af9820e19f1c89eae4bd25124a))


### Documentation

* **audio:** narrate unfoldable request skips ([fc3ea3f](https://github.com/lambdasistemi/singular/commit/fc3ea3f1a669d9ac18d41a346f1fa9fdc25b5abd))
* **audio:** refresh public fold command narration ([ef2c448](https://github.com/lambdasistemi/singular/commit/ef2c448074fb6b55c7173297bfc2a3003add7dd2))
* **audio:** refresh the batch API reference narration ([fb3258c](https://github.com/lambdasistemi/singular/commit/fb3258ccfa590c775c60296ac0d9adcbc1d591ff))
* bind conformance references to the full-address model ([69c8d46](https://github.com/lambdasistemi/singular/commit/69c8d462c2b8790b9030ed2f12679f3d1d332980))
* explain creation and registration on shared publications ([3ced869](https://github.com/lambdasistemi/singular/commit/3ced8691e06b9daf62bdaf6f31d1b3f2840d5afe))
* explain discovering and folding a registry batch ([3d10cad](https://github.com/lambdasistemi/singular/commit/3d10cadfc9dc7d121f8bd9db5cc5347d8a0d728b))
* **fold:** describe folding pending requests, its measured limits and its conformance rows ([7c48fa6](https://github.com/lambdasistemi/singular/commit/7c48fa6e3053cdc4102dd2b8ee899aac3bbf0d27))
* generate kept batch limits from the measurement receipt ([182dc58](https://github.com/lambdasistemi/singular/commit/182dc58b6038b893ca360f64979190a65f2b3f05))
* link batch APIs and keep fold diagrams legible ([69b7185](https://github.com/lambdasistemi/singular/commit/69b7185589fe91647e522b34c31b407366ad41aa))
* narrate the public batch folding guide ([7213c40](https://github.com/lambdasistemi/singular/commit/7213c40b2c4edfb60e9497d1e49d6f057b00d621))
* refresh the changed conformance narration ([26b1f1b](https://github.com/lambdasistemi/singular/commit/26b1f1bbfb13a5413761b64801473e6dcf38223c))
* **specs:** plan the 1.0 release from its installed artifacts ([b9091ed](https://github.com/lambdasistemi/singular/commit/b9091ed69dcd0bc61825f8e5c48b4a85e8f67305))
* **specs:** plan the 1.0 release from its installed artifacts ([e8c0e8a](https://github.com/lambdasistemi/singular/commit/e8c0e8ad721af0f1e77c41c692b40925d7ee8aa1))
* **specs:** record the accepted registration and reuse documentation slices of issue 745 ([484f0c4](https://github.com/lambdasistemi/singular/commit/484f0c4b77b41f4b5bbb451e9316a10d3f89d63c))
* **specs:** record the devnet slices and where each skip is shown ([7661882](https://github.com/lambdasistemi/singular/commit/76618825781e80fab6ffb8c0910913271981934c))
* **specs:** record the discovery and fit slices and name the unfoldable skips ([f3e1f0a](https://github.com/lambdasistemi/singular/commit/f3e1f0a382af2f67845b380af9bbfd29362fb26c))
* **specs:** record the documentation and conformance slice and the application lint row ([1e1dbb0](https://github.com/lambdasistemi/singular/commit/1e1dbb0d4fa627a2565bde96efb2de6bc021fd93))
* **specs:** record the documentation check rows run under the runner's bare path ([deb36b0](https://github.com/lambdasistemi/singular/commit/deb36b0ef1614c4c28a8f28d7e2844ea0f410695))
* **specs:** record the measurement slice and where its limit comes from ([3623262](https://github.com/lambdasistemi/singular/commit/362326226eb4b53cd7c295da451122f84ead9f63))


### Automation

* give the publication boundary controls 35 minutes ([0d573fd](https://github.com/lambdasistemi/singular/commit/0d573fd2f5154a097e42f1bf471bc444779e4587))

## [0.18.0](https://github.com/lambdasistemi/singular/compare/v0.17.0...v0.18.0) (2026-10-29)


### Features

* inspect connected registry states on a development network ([32a2c46](https://github.com/lambdasistemi/singular/commit/32a2c464352a9dca001e354c938bda4dc81c21fc))
* inspect open datum holdings and pending termination ([5a06938](https://github.com/lambdasistemi/singular/commit/5a069385780e84c1b79711a7f301b7e9680a6f5e))
* inspect registry keys from their address ([41440e0](https://github.com/lambdasistemi/singular/commit/41440e030f8e787f2996d5f17459cea311c3ef69))
* inspect registry keys without an application decoder ([72e47af](https://github.com/lambdasistemi/singular/commit/72e47af3156b683549ca4d1f85679932e6a085b1))
* measure creation carrying against the development node ([d9de64c](https://github.com/lambdasistemi/singular/commit/d9de64c0fa83eb2dcdc9c68230702fdc3273cdb0))
* measure creation transactions from chain bytes ([a676f46](https://github.com/lambdasistemi/singular/commit/a676f464e2d87fb8c8fe78a0ef85c2afa7535af1))
* **model:** prove missing evidence never establishes absence ([fe39771](https://github.com/lambdasistemi/singular/commit/fe39771ba25ea6be7eb5d86db0b7df51afb27e5c))
* **model:** prove neutral custody and application refinement ([5f8ad94](https://github.com/lambdasistemi/singular/commit/5f8ad94264775fdd5320e24570bb751d67229f77))
* **model:** prove reader answers imply leaf state and custody ([6169983](https://github.com/lambdasistemi/singular/commit/61699833fae83449466c6549c5e1803a10718cca))
* **model:** prove the reader branch answers ([782ade1](https://github.com/lambdasistemi/singular/commit/782ade17d6d6fe9a3e8d2f1f5852db5df04bcb56))
* **model:** separate neutral custody from application reading ([d1e9ed3](https://github.com/lambdasistemi/singular/commit/d1e9ed3a273893cb1d5e457c9d3a7729236bcc27))
* **model:** state the evidence required to read a registry key ([248d0da](https://github.com/lambdasistemi/singular/commit/248d0da28b48585c3fd558c4b4792d0400246fa5))
* **open-datum:** refine active custody with the current holding wire ([4b8ae55](https://github.com/lambdasistemi/singular/commit/4b8ae556b0962fc32104fc1dffe0b7abaef09af6))
* **provider:** measure calls rows and bytes from every answer ([bce37ff](https://github.com/lambdasistemi/singular/commit/bce37ff5db009b04676f60fd15f8ddda9608fba9))
* **provider:** query live holdings by policy ([3417b03](https://github.com/lambdasistemi/singular/commit/3417b03e820774cc19ed12bc3a384fc3383012a1))
* **provider:** query live holdings by policy ([c032353](https://github.com/lambdasistemi/singular/commit/c032353e0876a952ad5569f32494bd45ee50c1cf))
* **provider:** read the served network from genesis ([d40d724](https://github.com/lambdasistemi/singular/commit/d40d724e0664c6c0f0d3750da0808d123e3c7e15))
* publish measured creation costs for shared script publications ([7154a41](https://github.com/lambdasistemi/singular/commit/7154a41634c62d2fbbc1640c8875cd594cd3988e))
* publish uncovered registry reading requirements ([9a65cfc](https://github.com/lambdasistemi/singular/commit/9a65cfc8c4365b738f3843e74d9b9af638ee867e))
* **reader:** classify absence from the replayed state root ([2982e74](https://github.com/lambdasistemi/singular/commit/2982e74bf2ad9897b6da61b09211383fe37206c9))
* **reader:** classify application-neutral registry evidence ([0de8e1b](https://github.com/lambdasistemi/singular/commit/0de8e1bd0bd48792e8fcaf4271428e835351d839))
* **reader:** query the served network and active asset ([2bfcfc1](https://github.com/lambdasistemi/singular/commit/2bfcfc199d026c563a6e1785d7e279bb783ef05f))
* **registry:** embed the release table in the executable ([15c6285](https://github.com/lambdasistemi/singular/commit/15c62859f5416dd77e0f8b07175be8f347ee7794))
* **registry:** identify applications by their applied state policy ([1bb981e](https://github.com/lambdasistemi/singular/commit/1bb981e65b9fac1ed13b4695dde7757b3615a31d))
* **registry:** read the served network, measure query work and name applications by state policy ([a5bde20](https://github.com/lambdasistemi/singular/commit/a5bde203af6c999c061f8124832164fc3ff4f170))
* report inspect query work from the provider trace ([78f9966](https://github.com/lambdasistemi/singular/commit/78f9966924543c2d45eeb38140446dbea21434d3))


### Fixes

* check the complete creation run independently of receipts ([a422ecc](https://github.com/lambdasistemi/singular/commit/a422ecc896194163734e1ad3eed9b27e8053fe79))
* **conformance:** read the provider exchange result by name ([0cde4ef](https://github.com/lambdasistemi/singular/commit/0cde4ef58fb5647f2ff706faf05d5966469ac58f))
* include inspection in command lifecycle evidence ([3d44ebf](https://github.com/lambdasistemi/singular/commit/3d44ebfe3ccc92afaaf66ba515052de789f3c74c))
* present decoded live holdings as live ([4dbae41](https://github.com/lambdasistemi/singular/commit/4dbae41e6f6fd0d7f5973a2a739b8bb94f0c3849))
* **provider:** record policy asset listings ([bbc4744](https://github.com/lambdasistemi/singular/commit/bbc474478564e35a2c099e9c165445ab92547da4))
* **provider:** separate final answer size from retry work ([0871fb4](https://github.com/lambdasistemi/singular/commit/0871fb4465c9bc18ac5a4952fc0f1a5b0e52fc7a))
* read the provider network before builder startup ([8c5a7af](https://github.com/lambdasistemi/singular/commit/8c5a7afff5cf943f558fad0daed4421da04aaff0))


### Documentation

* describe registry inspection and its query work ([4ef9a4d](https://github.com/lambdasistemi/singular/commit/4ef9a4d3690db34fb402fa37831c2799a27a1d80))
* distinguish inspection answers from write receipts ([cd2964e](https://github.com/lambdasistemi/singular/commit/cd2964eafae362caa0415b10cde5871670a3c286))
* explain measured creation carrying limits ([d3e014a](https://github.com/lambdasistemi/singular/commit/d3e014abccfe22c55dc6851206de71c7fbf1c899))
* narrate measured creation carrying outcomes ([ae1f317](https://github.com/lambdasistemi/singular/commit/ae1f317e03aeccbc82b1441d6a69356a1c5f9113))
* publish measured registry creation costs ([f266b9c](https://github.com/lambdasistemi/singular/commit/f266b9c61d8796e4c60b4852f87f84e49e6d01df))
* **specs:** describe the reader in two layers ([08582df](https://github.com/lambdasistemi/singular/commit/08582dfe1f5d74e747df6d9e6ea6de99d03ead8f))
* **specs:** join the gate tables of issue 745 ([860e755](https://github.com/lambdasistemi/singular/commit/860e75568a1aa9224ffffd4e127aaea80710e307))
* **specs:** join the reader gate tables ([357861c](https://github.com/lambdasistemi/singular/commit/357861cb7103291edc5f4462b2f6f102ae46a9f0))
* **specs:** plan shared script publications of issue 745 ([0074782](https://github.com/lambdasistemi/singular/commit/00747821a4efdf8400f2a6100fdafcfce0164339))
* **specs:** plan the batch fold within measured limits ([cd61303](https://github.com/lambdasistemi/singular/commit/cd61303f47934433fc89c4c0a8b03dcdcd41b7e2))
* **specs:** plan the registry reader of issue 744 ([9630b14](https://github.com/lambdasistemi/singular/commit/9630b14d64305717b46411ac731a80b075e24e75))
* **specs:** record the accepted measurement slice of issue 745 ([0e261e2](https://github.com/lambdasistemi/singular/commit/0e261e2e9892feec18b5bb21d61b20ac127d5d1a))
* **specs:** record the carrying slice and the hosted-check census of issue 745 ([4be830e](https://github.com/lambdasistemi/singular/commit/4be830ef6d45d7f5165407a1233e76f4f3f71fc8))
* **specs:** record the provider query slice as done ([1d65097](https://github.com/lambdasistemi/singular/commit/1d650974474d4909587281899cf5bcd673e1f31d))
* **specs:** record the reader answers and accept the provider slices ([f0faf80](https://github.com/lambdasistemi/singular/commit/f0faf808ae8b5115d7e6317df87f47215655b4a1))
* **specs:** stamp the reader tasks ([5f06d15](https://github.com/lambdasistemi/singular/commit/5f06d1547b10d3609314466744d5f3055140ed35))


### Automation

* keep the creation measurement in its hosted app ([672fc0e](https://github.com/lambdasistemi/singular/commit/672fc0e98510d67055010ba5ad369c0488822b19))
* move setup-nix to the Node 24 cachix action ([e167244](https://github.com/lambdasistemi/singular/commit/e167244d9edeeaba5b5ae70c1f41b9b5bc63affd))

## [0.17.0](https://github.com/lambdasistemi/singular/compare/v0.16.0...v0.17.0) (2026-10-28)


### Features

* add the proved application-held Singular model ([5ebb19b](https://github.com/lambdasistemi/singular/commit/5ebb19be501c3def0b7ebfb78377559c0b9838ec))
* application-owned registry requests on the no-pin design ([a97b85a](https://github.com/lambdasistemi/singular/commit/a97b85a521ff4bf0a0abc73e4fbeecd29276f61b))
* **cli:** create a registry, book, fold, reclaim and clean up a registration on the proved design ([1393339](https://github.com/lambdasistemi/singular/commit/13933390439356cd56feea9c457a79604e5252b3))
* **cli:** establish registry commands and submit application bundles ([ec22001](https://github.com/lambdasistemi/singular/commit/ec22001bd78c229d07d2a97b8dc60f5759adbb95))
* **cli:** use the established registry and open-datum names ([f8ac71c](https://github.com/lambdasistemi/singular/commit/f8ac71cf2d8c4e7d655d6ad24e38824713503f10))
* **conformance:** the suite states the folded, reclaimed and cleaned-up registration journeys of the no-pin design against the previous design ([7a9e7de](https://github.com/lambdasistemi/singular/commit/7a9e7ded5714d6fa1c9324af7c9e78ecf61009c4))
* **investigation:** retain public fold construction and finite examples ([518d717](https://github.com/lambdasistemi/singular/commit/518d717e88302f970bfbe3394a41c68d2c0ab859))
* **investigation:** sketch application request and deposit rules ([8e9cc7a](https://github.com/lambdasistemi/singular/commit/8e9cc7a5c17d52e2a6c4c135f68109d17a54a1e6))
* **investigation:** sketch root-only application-owned request folds ([9fc721b](https://github.com/lambdasistemi/singular/commit/9fc721b776a86f8d81ccb66205274a47c31c3ae8))
* **lean:** prove hypothetical burn and terminal histories ([41834d6](https://github.com/lambdasistemi/singular/commit/41834d646dc8f696998711b3d41364155253409d))
* **model,onchain:** a registry has exactly one configuration record ([b4b7213](https://github.com/lambdasistemi/singular/commit/b4b72132ee643e58d80495676c4a93ee86458c00))
* **model:** add the proved refund-signer application lifecycle ([abf43dc](https://github.com/lambdasistemi/singular/commit/abf43dc0e09c3204ded537b80199ff453968cdf6))
* **model:** prove application-held history guarantees ([9db9cf2](https://github.com/lambdasistemi/singular/commit/9db9cf2ebb8317ca69767ce919480ce0f9f14315))
* **model:** prove the restated open-datum money comparisons ([e26c7a5](https://github.com/lambdasistemi/singular/commit/e26c7a5722ca048695befeb56dbda0715bce6255))
* **model:** restate open-datum money comparisons ([a551fa0](https://github.com/lambdasistemi/singular/commit/a551fa0ca00cb54d4b5128dc252230334f635c63))
* **model:** state application-held history guarantees ([fc71cdc](https://github.com/lambdasistemi/singular/commit/fc71cdceb0139cd664a4235a147810bea5ca36dc))
* **offchain:** the preimage codec serialises every role as the model, checked against shared vectors ([1e4e975](https://github.com/lambdasistemi/singular/commit/1e4e975e91a457bf41e1d01f1767e967e9077a82))
* **onchain,offchain:** the termination approval preimage is built by one function in each language ([f3e3eff](https://github.com/lambdasistemi/singular/commit/f3e3effda96b3c2fe620be281a4726c6c644290f))
* **onchain:** genesis and state recognition of the Singular state validator ([4b7b2b5](https://github.com/lambdasistemi/singular/commit/4b7b2b5f2c1ffd141d1349f43b5c8859acf07614))
* **onchain:** the fold applies the termination of a key ([32e1ecd](https://github.com/lambdasistemi/singular/commit/32e1ecd1e5a5fc5417cf75265c47a02c443fd21f))
* **onchain:** the open-datum request validator creates registries, books registrations and lets anyone burn approvals ([43acfef](https://github.com/lambdasistemi/singular/commit/43acfefed8dcd64323e1dc552413ce83f7c2d7fb))
* **onchain:** the open-datum request validator spends a pending registration in one of three phases ([63efca1](https://github.com/lambdasistemi/singular/commit/63efca1c4c54fcea1494378d3ef037b2a71c0af2))
* **onchain:** the Singular state validator folds registrations into a registry ([66ea975](https://github.com/lambdasistemi/singular/commit/66ea975bdf04398daeb081dd68c0e79ec65f6cae))
* **open-datum:** book controller approved terminations ([3168698](https://github.com/lambdasistemi/singular/commit/31686986452627d4e3628b613c06d2aece2005ce))
* **open-datum:** build controller-authorized holding updates ([b2e9bb2](https://github.com/lambdasistemi/singular/commit/b2e9bb265ea682cf6221ae6b142dce083f5e8408))
* **open-datum:** build termination bookings with treasury donations ([d4882ec](https://github.com/lambdasistemi/singular/commit/d4882ecebc59985a12391992b7160476cd8e040e))
* **open-datum:** expose holding commands with journalled recovery ([2fc0348](https://github.com/lambdasistemi/singular/commit/2fc0348a890c4ab881908706a37ada115343a415))
* **open-datum:** permit controller updates of live holdings ([c8a6cf1](https://github.com/lambdasistemi/singular/commit/c8a6cf1d035901666dd0054a6ae9c81da23d8b2c))
* **open-datum:** spend termination requests with both token burns ([ca72967](https://github.com/lambdasistemi/singular/commit/ca729677ec73ac91334bcc430d44a73356c2f69b))
* **open-datum:** the request builders book, reclaim and clean up a registration and add the configuration record to a creation ([30b4eeb](https://github.com/lambdasistemi/singular/commit/30b4eebbdd3209fba3b438d1b504114b18f76d7c))
* prove money journeys and refute overlapping registration payments ([d180668](https://github.com/lambdasistemi/singular/commit/d18066813a114a2059b87aa30d566032c34aee13))
* registry without pinned policies (epic 731) ([d69ab00](https://github.com/lambdasistemi/singular/commit/d69ab005c3b710aeebf033d3c5cd08c56feb5643))
* state application-owned request fold laws ([37d90cf](https://github.com/lambdasistemi/singular/commit/37d90cf0385fbc31fb996099fe117c2acc355ff9))
* state hypothetical complete registry identity obligations ([93937ea](https://github.com/lambdasistemi/singular/commit/93937ea226f82780659761ede8f6bcb27509bdd0))
* state open-datum request lifecycle obligations ([b72b2ce](https://github.com/lambdasistemi/singular/commit/b72b2ce9ed21fa1bebc52751d8e7ba4d5cb7b28b))
* **state:** a registry is created, its scripts published once and its pending registrations folded from the chain alone ([c1b19ac](https://github.com/lambdasistemi/singular/commit/c1b19accc9fc3291568a0b0df112b4de89df1300))
* **state:** fold termination requests from public chain data ([90c5107](https://github.com/lambdasistemi/singular/commit/90c51077d8b232dc6b09c23b3856335cc7f5513e))
* the script hash comparison takes declared changes as well as declared additions ([da4c656](https://github.com/lambdasistemi/singular/commit/da4c656451d926bc814dac85f701f8f26745bf14))


### Fixes

* bind application request folds to independent effects ([28d2bf5](https://github.com/lambdasistemi/singular/commit/28d2bf5eebb0bfcf29319867cbb4c007674aea7d))
* **ci:** isolate no-pin results by run and attempt ([5e8a6f2](https://github.com/lambdasistemi/singular/commit/5e8a6f2ec74a4ec9e7815a89db5fc2a382b53fdd))
* **ci:** isolate publication boundary scratch for each invocation ([8a5bc6c](https://github.com/lambdasistemi/singular/commit/8a5bc6c1bdd8baba901d9a5592942a84583552fa))
* **cli:** align retained flag controls and fold documentation ([32b67be](https://github.com/lambdasistemi/singular/commit/32b67beca9b8b9804274223dc11f0aea75c642cf))
* **cli:** drop retired command concurrency exemptions ([cdab0a1](https://github.com/lambdasistemi/singular/commit/cdab0a1be439c82f55f9cc5d7099df72ecbf8b08))
* **cli:** keep shared helper comments application neutral ([cce93c3](https://github.com/lambdasistemi/singular/commit/cce93c3c4b5fb668188cf78b42ec04ec8b9de134))
* **cli:** retain library checks during command retirement ([c4d076b](https://github.com/lambdasistemi/singular/commit/c4d076b26eb96812c68336a30f2ec81744a97512))
* **cli:** submit bundles from the application commands ([5882565](https://github.com/lambdasistemi/singular/commit/58825650bfd08d76f48c8bd86a114ca7e6a17e67))
* **conformance:** retained evidence receipts recorded under the nine-observation surface stay valid ([d24025e](https://github.com/lambdasistemi/singular/commit/d24025e74f0c1ef4750b49755c42abb0dd161228))
* **conformance:** the model declares eight observations; satisfy hlint hints ([b7c6739](https://github.com/lambdasistemi/singular/commit/b7c6739a69e3e6a8c59e5113c606913bb9f6737b))
* keep historical command records outside current flag checks ([516c018](https://github.com/lambdasistemi/singular/commit/516c018fbe455380138b8ea14d06619b674ce7d4))
* **model:** bind no-pin ledger pins to committed files ([4b1638f](https://github.com/lambdasistemi/singular/commit/4b1638f941a2c8b5f787b2cb9e2a18e271b50122))
* **model:** reject untracked aliases in ledger pins ([468fd7d](https://github.com/lambdasistemi/singular/commit/468fd7db6d100c4fd8a1f5c7461016059d13dea1))
* **model:** restrict history audit to statement definitions ([af995a1](https://github.com/lambdasistemi/singular/commit/af995a1df654f6f7b8a32bfa91959a50e7967750))
* **naming:** pin the retirement custody hash that follows the new registry state hash ([61194c2](https://github.com/lambdasistemi/singular/commit/61194c2a092f04adc57b8067ae7742ea52e0f7bc))
* **onchain:** the absence check accepts every honest proof around generated tries ([aeb9ebc](https://github.com/lambdasistemi/singular/commit/aeb9ebca5f015419293c13dffac49b5f2b30780c))
* **open-datum:** adapt registration refusal decoding to fold requests ([adfe6a9](https://github.com/lambdasistemi/singular/commit/adfe6a95eb88bb2b11daea990ab30f74f93452ce))
* **open-datum:** isolate the composed termination test assembly ([19676f5](https://github.com/lambdasistemi/singular/commit/19676f5637ed636498b742e99d267f02e66ecc5b))
* **open-datum:** publish registry scripts in separate transactions ([c1a1596](https://github.com/lambdasistemi/singular/commit/c1a15968c8003b47fc85ff1131d51bc328b5045e))
* **open-datum:** render holding builder refusals ([8274617](https://github.com/lambdasistemi/singular/commit/8274617f77ebba6c2131e10e330c07401b29c8cb))
* package collection of the retained recovery records ([c542d97](https://github.com/lambdasistemi/singular/commit/c542d97400bf177ce15b896bb939fb2006b8f8cf))
* preserve investigation expression layout in correspondence ([e506a8f](https://github.com/lambdasistemi/singular/commit/e506a8ff3b45af412dd1c0df475fe3ed390cb6b3))
* record the holding closure baseline from the canonical build ([21abf1f](https://github.com/lambdasistemi/singular/commit/21abf1f8877e62ca74bed66e298891aff58b5aeb))
* refresh dependent money evidence pins ([4126a95](https://github.com/lambdasistemi/singular/commit/4126a9513582c85ea32634456740b590836678ec))
* **release:** verify the application registration journey from the archive ([933cecd](https://github.com/lambdasistemi/singular/commit/933cecdfae7356b9118b5fc9c3e67424eafb9841))
* **state:** reserve the chosen seed during script publication ([261816c](https://github.com/lambdasistemi/singular/commit/261816cbcbde9ddc713c1569ebe9a6ec937e5944))
* **tools:** follow the six-field state datum, four published references and the cheaper create ([5c5fc0e](https://github.com/lambdasistemi/singular/commit/5c5fc0e2d23273071a0d78679fb6230d695c2833))
* **tools:** Frank's wallet is short with two outputs now that create publishes fewer scripts ([5828923](https://github.com/lambdasistemi/singular/commit/58289233ad8befe30a5dce55098a8513d86f8452))


### Documentation

* apply value bids and treasury deposit rulings ([d005068](https://github.com/lambdasistemi/singular/commit/d0050685b803a41755d1386a6490edfe137ef041))
* authenticate application parameters per registry ([0999f6f](https://github.com/lambdasistemi/singular/commit/0999f6fbaace8a9977513b11336ed9eff73098e7))
* bind [#741](https://github.com/lambdasistemi/singular/issues/741) inputs and baselines ([a1f14b5](https://github.com/lambdasistemi/singular/commit/a1f14b594511a90ad2663206f6528cdc3d83dfaa))
* **cli:** show bundle construction in the command ([f6268f9](https://github.com/lambdasistemi/singular/commit/f6268f9b43eac058ed152166beade294a109300b))
* **conformance:** describe reclaim and cleanup protection ([9b46c5e](https://github.com/lambdasistemi/singular/commit/9b46c5eb30dd9e867d08d4394a34c9c398f26ace))
* describe shared request identity and spend surfaces ([16e53b5](https://github.com/lambdasistemi/singular/commit/16e53b5225f9df6f095729ee0d0ce2409331faaf))
* describe the registry configuration with one witness policy ([75cfdae](https://github.com/lambdasistemi/singular/commit/75cfdae70cd6821fbb8743c3726356446ee2d31c))
* describe the registry state with one witness policy ([4f15b40](https://github.com/lambdasistemi/singular/commit/4f15b402db047066bab6cb1bacb11decc265c770))
* distinguish application policy from spending credential ([0f1137f](https://github.com/lambdasistemi/singular/commit/0f1137f8d3cc77e3792a22e09da5a34b72b61209))
* distinguish superseded request money interpretations ([3f1fe71](https://github.com/lambdasistemi/singular/commit/3f1fe718774c7e4069911fb28a0dab8a68714443))
* fit investigation diagrams to phone screens ([0a1f842](https://github.com/lambdasistemi/singular/commit/0a1f84208f51c1510ac0a96adeb3dddd5c0ba113))
* fit shared request diagrams to narrow screens ([cde0301](https://github.com/lambdasistemi/singular/commit/cde03016325eccc106ef4ddd167111f4c3104e5b))
* freeze application-owned request surfaces ([a032520](https://github.com/lambdasistemi/singular/commit/a032520948764886a8a88188e1bc051ae90a8daf))
* freeze hypothetical no-pin identity interfaces ([2542c6c](https://github.com/lambdasistemi/singular/commit/2542c6cd6abf1a44fad0a40ba23d2310394f50d6))
* keep investigation dependency diagram readable on phones ([4cab869](https://github.com/lambdasistemi/singular/commit/4cab869d01a175720994b2c7d783f565b491e439))
* link the investigated source revision explicitly ([c55b848](https://github.com/lambdasistemi/singular/commit/c55b84811fc29c73ec3257ecffff87887b736431))
* link the retained investigation to existing model directories ([070ca31](https://github.com/lambdasistemi/singular/commit/070ca31da43ddd2775d4c9cb3906a4c2502db96f))
* map no-pin investigation obligations and premises ([24a06d0](https://github.com/lambdasistemi/singular/commit/24a06d0e6c0fac797eb3986b300293c4b5170c5e))
* **onchain:** the api reference links the proof builder and the termination fixtures ([2e504b7](https://github.com/lambdasistemi/singular/commit/2e504b711da381539f5584e4616103fdceb27e27))
* place the [#741](https://github.com/lambdasistemi/singular/issues/741) candidate in an isolated Lake project ([7f7c951](https://github.com/lambdasistemi/singular/commit/7f7c951db2530155bda1f520996472ed8101030a))
* preserve historical source bindings in destination trace ([27e6d2d](https://github.com/lambdasistemi/singular/commit/27e6d2d7e1533e8b9e79e23cb5394f1e62cbb650))
* record [#741](https://github.com/lambdasistemi/singular/issues/741) identity and termination custody rulings ([5afc6d0](https://github.com/lambdasistemi/singular/commit/5afc6d0bdd52ebdde33d544a4788d437ab8a93a2))
* record [#741](https://github.com/lambdasistemi/singular/issues/741) journey equivalence audit and reclaim signer ([4727524](https://github.com/lambdasistemi/singular/commit/47275241c6b8aa2ca5f64cc42e52629dd3804dde))
* record [#741](https://github.com/lambdasistemi/singular/issues/741) open-datum lifecycle proof result ([5cc33b1](https://github.com/lambdasistemi/singular/commit/5cc33b11953f69be06b3ce26226c87ebf0978917))
* record [#741](https://github.com/lambdasistemi/singular/issues/741) open-datum lifecycle statement audit ([9968269](https://github.com/lambdasistemi/singular/commit/99682696057a4ab4829067c57623276fa5faf1fd))
* record [#741](https://github.com/lambdasistemi/singular/issues/741) Singular history statement audit ([d0db25c](https://github.com/lambdasistemi/singular/commit/d0db25c94e4ad9ca2e50fd1205ce6a350df84aa8))
* record [#741](https://github.com/lambdasistemi/singular/issues/741) Singular proof result ([56db38c](https://github.com/lambdasistemi/singular/commit/56db38c7e244b075f713b6028afb5ff9bcc50d32))
* record [#741](https://github.com/lambdasistemi/singular/issues/741) Singular statement audit and the 23 October rulings ([4f09454](https://github.com/lambdasistemi/singular/commit/4f09454f95266809f5c2f5a19246b7eac204ab99))
* record [#741](https://github.com/lambdasistemi/singular/issues/741) termination request shape and application request lifecycle ([bf50044](https://github.com/lambdasistemi/singular/commit/bf50044486d5f5efa24626856c388f633b1905ad))
* record merged command and journey work ([257e5c4](https://github.com/lambdasistemi/singular/commit/257e5c4d75613a59d8404cac8319ddb3c620a90e))
* record that money leaves Singular for [#741](https://github.com/lambdasistemi/singular/issues/741) ([d4593f1](https://github.com/lambdasistemi/singular/commit/d4593f146ea5442c0ccec47f89684bb7cca2c836))
* record the [#741](https://github.com/lambdasistemi/singular/issues/741) application-held termination ruling ([5b1497d](https://github.com/lambdasistemi/singular/commit/5b1497d4daeb4b8f5f54ff89512fb45b1c22151f))
* record the [#741](https://github.com/lambdasistemi/singular/issues/741) destination commitment proposal ([101eb25](https://github.com/lambdasistemi/singular/commit/101eb254388a46cada8f514a6bca719f97b1ddf5))
* record the [#741](https://github.com/lambdasistemi/singular/issues/741) request destination question ([9a9283d](https://github.com/lambdasistemi/singular/commit/9a9283da2a41015f6c30eafebfe07f103ef2fdbf))
* record the proved history guarantees ([64f1f05](https://github.com/lambdasistemi/singular/commit/64f1f057864981eb5d6249827daf552890635830))
* record the proved holding-separated registration payment claim ([2d84c4b](https://github.com/lambdasistemi/singular/commit/2d84c4b8f35d2b0fd5e6d8e1419e3b921570d150))
* refresh narration for removed naming runners ([23389a8](https://github.com/lambdasistemi/singular/commit/23389a85d3ae2b922fdfb8165986895618c871dc))
* remove links to retired runner sources ([a5b92e8](https://github.com/lambdasistemi/singular/commit/a5b92e8b4e1c8fcf8d162bdf8bcbdf12741754e3))
* replace early rejection with timed application exits ([f7867aa](https://github.com/lambdasistemi/singular/commit/f7867aa7f7ffb4d652ab5dddb8c0d678fd28d4c4))
* retain the no-pin investigation without hosted execution ([ee81fa9](https://github.com/lambdasistemi/singular/commit/ee81fa95526d90cff99b93cb964827a5dc785228))
* specify no-pin model investigation for [#741](https://github.com/lambdasistemi/singular/issues/741) ([9a8b2af](https://github.com/lambdasistemi/singular/commit/9a8b2afacbc9cd11a1e5967317a4697c01d21b64))
* **specs:** make holding builder inputs explicit ([0d56206](https://github.com/lambdasistemi/singular/commit/0d56206c64a1c9d743e678b4dfe951a03887f4ab))
* **specs:** plan creating a registry and registering a key on the proved design ([47dfea0](https://github.com/lambdasistemi/singular/commit/47dfea0ef4d52ec0d0809a98ee223585ae47ca7a))
* **specs:** plan the holding update and the permanent termination on the proved design ([5ea9573](https://github.com/lambdasistemi/singular/commit/5ea957381067b976d9691c07ab09e8a1326c0d8f))
* **specs:** record the synthesis of the two gate tables for the validators ([5564596](https://github.com/lambdasistemi/singular/commit/5564596bd9ec1243906d559541173ed9df818cc9))
* **specs:** stamp the open-datum validator tasks ([fac3a24](https://github.com/lambdasistemi/singular/commit/fac3a24d7708036a322e9a17c1b903ab3296bdc3))
* **specs:** stamp the supply and history tasks ([d3721e0](https://github.com/lambdasistemi/singular/commit/d3721e039dbb372efc400a59b1939feb0b940903))
* **specs:** stamp the termination fold tasks and open the validators as two pull requests ([357e598](https://github.com/lambdasistemi/singular/commit/357e598eb1f426cef403883e17c6194e41596407))
* **specs:** stamp the termination preimage tasks and record that naming and the KERI stub leave with the current line ([5e68a8d](https://github.com/lambdasistemi/singular/commit/5e68a8d669566bac10ae8cb50bada98c65d41c5a))
* stamp [#741](https://github.com/lambdasistemi/singular/issues/741) application-held termination tasks and record rulings ([b16c8a8](https://github.com/lambdasistemi/singular/commit/b16c8a881aae7f16b42d50dc269c08dd2fae43ee))
* stamp [#741](https://github.com/lambdasistemi/singular/issues/741) bind-and-investigate tasks ([f69bb29](https://github.com/lambdasistemi/singular/commit/f69bb29629781579cb81f25ddd52557e6f0c51a3))
* stamp [#741](https://github.com/lambdasistemi/singular/issues/741) identity statement tasks ([15e7f23](https://github.com/lambdasistemi/singular/commit/15e7f238f403dc5b0753a8714c2b0c5f4f9c0972))
* state mainnet readiness and registry proof assumptions ([a1987f6](https://github.com/lambdasistemi/singular/commit/a1987f68aabc6c43771aee47c9466dd516f7993a))
* state that Singular is not ready for mainnet ([e433152](https://github.com/lambdasistemi/singular/commit/e433152b2d3ff2e0bd39581160dd2cc78756f6e7))
* state that Singular is not ready for mainnet ([4e519f0](https://github.com/lambdasistemi/singular/commit/4e519f0f1442a7d6b1e8094fd42a66e2663630d5))
* trace authentication of termination request destinations ([09ca858](https://github.com/lambdasistemi/singular/commit/09ca8580ac510159889e36a652124abedd35aeaa))
* wrap state identity labels at natural size ([8597981](https://github.com/lambdasistemi/singular/commit/85979814e77ac09953484e6d52e9db8cc3ee9c8e))


### Automation

* run the pull request checks for pull requests into epic branches ([68219e0](https://github.com/lambdasistemi/singular/commit/68219e013cf8785dc78a6f88c766146a3b53f993))
* run the pull request checks for pull requests into epic branches ([fbc1ec9](https://github.com/lambdasistemi/singular/commit/fbc1ec9d0144503b8cba18f0fc11ccc0a5ef98bc))

## [0.16.0](https://github.com/lambdasistemi/singular/compare/v0.15.0...v0.16.0) (2026-10-22)


### Features

* a registry has an address, and a foreign one is refused naming its release ([1fa1c5d](https://github.com/lambdasistemi/singular/commit/1fa1c5da9570c90968cccc1d9dca3c2378e0f4c0))
* gate every registry command on the pinned policies ([3d35e2f](https://github.com/lambdasistemi/singular/commit/3d35e2fcbf8693a8cab20e8685eddc476bed3d30))
* gate every registry command on the pinned policies ([#730](https://github.com/lambdasistemi/singular/issues/730)) ([46da4b4](https://github.com/lambdasistemi/singular/commit/46da4b4b7df00b517277c94274c6f26cec51e5e5))
* inspect reaches a key by its witness token ([fddc3a7](https://github.com/lambdasistemi/singular/commit/fddc3a7b4f5d725dc48d0acc78cb99a9d216850b))
* inspect reaches a key by its witness token ([e52de25](https://github.com/lambdasistemi/singular/commit/e52de258b1f4e178282c68343f2cdb81cd0ef66d))
* name a registry by its address, and say which release made a foreign one ([3762a0d](https://github.com/lambdasistemi/singular/commit/3762a0dff1c2775c9852485bade49d822ec196a7))


### Fixes

* a failed witness read ends in the refusal that carries the pin's standing ([3a611f1](https://github.com/lambdasistemi/singular/commit/3a611f18a06b454632cb78eaf6120a42196f3bcb))
* keep the registry tree free of application names, test helpers out of the command-line namespace, and the address legs off the first registry ([1a74f47](https://github.com/lambdasistemi/singular/commit/1a74f4729453186d393f7d56a0f6f358cf5d1c72))


### Documentation

* a provider of another network is left to issue 729 ([ed20bfa](https://github.com/lambdasistemi/singular/commit/ed20bfa6fdc49c445871e3006da6707271341b70))
* check the tasks of the pin gate ([#730](https://github.com/lambdasistemi/singular/issues/730)) ([df201b9](https://github.com/lambdasistemi/singular/commit/df201b99621598253543221fe15dd99ed085bb10))
* name the forged-pins journey as the evidence for the trust model ([#730](https://github.com/lambdasistemi/singular/issues/730)) ([1dfddc2](https://github.com/lambdasistemi/singular/commit/1dfddc28c9bd3465136816ed7c312dc40b1ee9cb))
* plan the forged-pins row ([#730](https://github.com/lambdasistemi/singular/issues/730)) ([00b65c2](https://github.com/lambdasistemi/singular/commit/00b65c2dffbbb4a97515d1212facf82d9e7e7151))
* plan the pin gate on every operation ([#730](https://github.com/lambdasistemi/singular/issues/730)) ([731780e](https://github.com/lambdasistemi/singular/commit/731780e11f0436e6e59a18bd3c3482addae3f086))
* specification of the registry's address ([4636d53](https://github.com/lambdasistemi/singular/commit/4636d53b3bb1e440f11532b78fe2ec70c0cece0c))
* state the trust model and the pin gate on every command ([#730](https://github.com/lambdasistemi/singular/issues/730)) ([fb32b68](https://github.com/lambdasistemi/singular/commit/fb32b687d826757d2a8564cc03cd9f9e6f1568d8))
* the key reached by its witness token ([03dfa5a](https://github.com/lambdasistemi/singular/commit/03dfa5ad751576b6e0c012e54963a1b175e12b07))
* the registry's address, the table of releases and the settings ([7fdda61](https://github.com/lambdasistemi/singular/commit/7fdda61463eea858947c8c15ed3d6c547e443b3a))

## [0.15.0](https://github.com/lambdasistemi/singular/compare/v0.14.0...v0.15.0) (2026-10-21)


### Features

* create keeps the registry's name in the settings file on request ([3f4e7bd](https://github.com/lambdasistemi/singular/commit/3f4e7bd16a875b927d74c1d5b7cd01c39bd32cd4))
* create keeps the registry's name in the settings file on request ([620cfb6](https://github.com/lambdasistemi/singular/commit/620cfb6dc2dea4a0c34d9670732f9bed2b172a6a))
* map a payload written as plain JSON to Plutus data ([#719](https://github.com/lambdasistemi/singular/issues/719)) ([ccce6dc](https://github.com/lambdasistemi/singular/commit/ccce6dc6a0789eb684e1d096107ce44113500a33))
* print the payload as plain JSON with the name of its schema ([#719](https://github.com/lambdasistemi/singular/issues/719)) ([713399f](https://github.com/lambdasistemi/singular/commit/713399fd44541979789a5ece3e6b340ca05407cc))
* read a payload file in the schema the command is given ([#719](https://github.com/lambdasistemi/singular/issues/719)) ([abc8315](https://github.com/lambdasistemi/singular/commit/abc8315eccd0368818bd203f373e140acf5e4ee2))
* store a payload written as plain JSON ([#719](https://github.com/lambdasistemi/singular/issues/719)) ([17a8393](https://github.com/lambdasistemi/singular/commit/17a83936e53b4303bf300193caca2ea17ae948c8))


### Documentation

* Demo 1 links to the Killercoda scenario and the recorded run ([09ebc96](https://github.com/lambdasistemi/singular/commit/09ebc96edfb7a5c2dfc24855765728e2bfea69dd))
* specification of the Demo 1 steps with no jq ([317d6b7](https://github.com/lambdasistemi/singular/commit/317d6b7f528bfd3d652b3f2af965e2df40ddaff7))
* specify a payload written as plain JSON ([#719](https://github.com/lambdasistemi/singular/issues/719)) ([20f4a87](https://github.com/lambdasistemi/singular/commit/20f4a8771abc705bc0ff7cde3e40cfb73abb3052))
* store ordinary JSON as a key's payload ([#719](https://github.com/lambdasistemi/singular/issues/719)) ([d6e814d](https://github.com/lambdasistemi/singular/commit/d6e814d73bb737cae217532d31c9fbea76e458fe))
* the first part done in the tasks, keri-stub among the consumers ([be7d3a4](https://github.com/lambdasistemi/singular/commit/be7d3a4bf5264a75e6f9ae777517e134e67a4eea))
* the README and the Demo 1 page link the Killercoda scenario and the recorded run ([758bc12](https://github.com/lambdasistemi/singular/commit/758bc12ceda9812734ba27fc918db4e21db72342))
* the specification as delivered, tasks done ([#719](https://github.com/lambdasistemi/singular/issues/719)) ([4d263be](https://github.com/lambdasistemi/singular/commit/4d263be23d2fafc322c74eab48eb13489b40344b))
* the summary commands named by program ([61f3b8b](https://github.com/lambdasistemi/singular/commit/61f3b8ba79a85c34d94166edf1309c7273de070f))
* the switch that keeps the registry's name in the settings file ([9855c00](https://github.com/lambdasistemi/singular/commit/9855c00a094d1a26c9878da8f45ce466b454d66b))

## [0.14.0](https://github.com/lambdasistemi/singular/compare/v0.13.1...v0.14.0) (2026-10-20)


### Features

* every way to install carries the deployment blueprint ([df44758](https://github.com/lambdasistemi/singular/commit/df44758edcc356b457165bcd1d5cea96d24a7714))
* Linux packages and a Homebrew formula at the distribution standard ([6748dc0](https://github.com/lambdasistemi/singular/commit/6748dc02c0950c16cbad76bc1199b76899de7457))
* registry describe prints the page as indented JSON by default ([9180a17](https://github.com/lambdasistemi/singular/commit/9180a17d60d6ba71c9bdc6cf7b6c5c07ce0c4ec7))
* registry describe prints the page as indented JSON by default ([8a111df](https://github.com/lambdasistemi/singular/commit/8a111df3bba8394b862a5faa5e335b3793c7154b))
* the release bundles carry the development node ([4852746](https://github.com/lambdasistemi/singular/commit/48527460dbc92fff53d0774e8e55d392d848352d))
* the release carries the development node, Linux packages and a Homebrew formula ([8331331](https://github.com/lambdasistemi/singular/commit/8331331a7309c879d0873c7155538f89715a5bab))
* the token file, the tracing and the vault from the environment and singular.json ([3dc000c](https://github.com/lambdasistemi/singular/commit/3dc000cfbf69337633b7fcb0c846f8b1b11e24e1))
* the token file, the tracing and the vault from the environment and singular.json ([4943209](https://github.com/lambdasistemi/singular/commit/4943209b03a1b9803a41e84620d3f207f24480ba))
* the vault passphrase from SINGULAR_PASSPHRASE on a development network ([672edae](https://github.com/lambdasistemi/singular/commit/672edaee7a9919ff33917bfc0b52722271e52138))
* the vault passphrase from SINGULAR_PASSPHRASE on a development network ([7078dad](https://github.com/lambdasistemi/singular/commit/7078dad3fb6abbdc7529b7d1a622014244023a9e))
* update funds from the wallet or prepares the output it needs ([d9beac6](https://github.com/lambdasistemi/singular/commit/d9beac6bd52c6e4f208d15c484d4d36402d2e2dd))


### Fixes

* messages for the signer, the vault and failures nobody reported ([a24baeb](https://github.com/lambdasistemi/singular/commit/a24baeb5301781a98033b9cbf064f795b18fc74c))
* messages for the signer, the vault and failures nobody reported ([d2125f5](https://github.com/lambdasistemi/singular/commit/d2125f526e6a035878d045b9670d473bde13910d))
* the preparation planner adds the quantities of outputs that share a policy ([3c82340](https://github.com/lambdasistemi/singular/commit/3c823402d407293db37a03588130984ee0fe2762))
* the release workflow grants the bundles call what its dev-channels job asks ([0157696](https://github.com/lambdasistemi/singular/commit/0157696be62ff51fd61124807f4e9b572eba6419))
* the release workflow grants the bundles call what its dev-channels job asks ([d4ceff1](https://github.com/lambdasistemi/singular/commit/d4ceff1ea09d0859b9db637135077ef42660683e))


### Documentation

* Demo 1 has one definition, in singular-demo ([ef48fb9](https://github.com/lambdasistemi/singular/commit/ef48fb9b816985477f7949304f1d0382373a736c))
* Demo 1 has one definition, in singular-demo, and the release archive carries no copy ([341a8d5](https://github.com/lambdasistemi/singular/commit/341a8d507128a4b0018ecf988dc4540177fc1e14))
* Demo 1 on the site is one page that links singular-demo ([e6708aa](https://github.com/lambdasistemi/singular/commit/e6708aafd1f5ee4ea671fe23369c57e244fe4094))
* install without Nix from the Homebrew formula, the Linux packages or the tarballs ([f1e0982](https://github.com/lambdasistemi/singular/commit/f1e0982bae5c455dd4572c246c42ff30712573fa))
* let the link check pass a link to the singular-demo site ([88ae187](https://github.com/lambdasistemi/singular/commit/88ae1876fe7e906343c7e5b0cf0ea6664be5ddce))
* replace the Demo 1 tutorial pages with one page that links singular-demo ([291cca3](https://github.com/lambdasistemi/singular/commit/291cca3d14ea032cb34e6e1af426f95f04326ad4))
* the narration of the node page ([1c253a2](https://github.com/lambdasistemi/singular/commit/1c253a249986c72aa0cd711a3c20e22b003f1dff))
* the node page says insert, terminate and update prepare the funding output they need ([99362ea](https://github.com/lambdasistemi/singular/commit/99362ea7db03e9f6cc3652b38d8c6703a214bf72))
* the passphrase from the environment on a development network ([4de1c5c](https://github.com/lambdasistemi/singular/commit/4de1c5c74064725251fdf61b9f52a7f379fc8aa6))
* the registry page prints as indented JSON ([828a24e](https://github.com/lambdasistemi/singular/commit/828a24e5c3fccd6015da03525c998dd12ee44f6e))
* the signer forms, the vault refusals and one-line failures ([c536a84](https://github.com/lambdasistemi/singular/commit/c536a840cf968f1e9e3a8b7fd9b6873bf131196f))
* the token file, the tracing and the vault from the environment and singular.json ([73fbb87](https://github.com/lambdasistemi/singular/commit/73fbb872397bd750a662dd082a46f042b5144c88))

## [0.13.1](https://github.com/lambdasistemi/singular/compare/v0.13.0...v0.13.1) (2026-10-20)


### Fixes

* release notes lead with the executables, list each change once, title the release by version ([21e620e](https://github.com/lambdasistemi/singular/commit/21e620e18a57422f9dc3dd8085ef9b4c916e6e0b))
* release notes lead with the executables, list each change once, title the release by version ([dc8a791](https://github.com/lambdasistemi/singular/commit/dc8a791a006193288482cd682085dbd1a48a7f46))

## [0.13.0](https://github.com/lambdasistemi/singular/compare/v0.12.0...v0.13.0) (2026-10-19)


### Features

* describe each command once; help, usage, refusals, completion and --version follow ([e882a35](https://github.com/lambdasistemi/singular/commit/e882a3531ea49ac5b576ca26c0ddedb25a69c83a))
* help a Cardano user can read for singular and open-datum ([bd5f9c8](https://github.com/lambdasistemi/singular/commit/bd5f9c80a7406d44b87ae1004a08fcb156eb1515))
* Linux and macOS executables in every release ([a051f2d](https://github.com/lambdasistemi/singular/commit/a051f2d208c9819cace8c8ea1c16786d00c05aec))
* release bundles for Linux and macOS ([55ea42e](https://github.com/lambdasistemi/singular/commit/55ea42e38b6d8bcbdb281df715be601170c8988a))
* singular and open-datum print their release and commit ([82bb781](https://github.com/lambdasistemi/singular/commit/82bb7818266517194a8acc076b1bc2dc3746d3f4))
* the chain, contract and registry settings come from the environment and a JSON file ([51204d3](https://github.com/lambdasistemi/singular/commit/51204d34ffa5d695b1f640de2c0bca113bd70d20))
* the chain, contract and registry settings come from the environment and a JSON file ([581ceec](https://github.com/lambdasistemi/singular/commit/581ceeca007e63008a0eecaf8bff53a641bb6f34))


### Fixes

* a staged release is verified without bundles, said explicitly ([1fe1569](https://github.com/lambdasistemi/singular/commit/1fe1569ef8cc7047fc9f1cffa98f85d4042bcda2))
* a staged release is verified without bundles, said explicitly ([1bc7fac](https://github.com/lambdasistemi/singular/commit/1bc7fac680bff83578a46b40b78e51e4e4f2b1dd))
* an empty wallet is asked for one funded output, not a self-payment, by update too ([0894ff0](https://github.com/lambdasistemi/singular/commit/0894ff080dfe56bb3bd965f2c25a4289c6219070))
* the Cabal version controls do not name a release ([8c1fd1f](https://github.com/lambdasistemi/singular/commit/8c1fd1f772302336e157b7a2b778f7d6c08eb79a))
* the describe command a create prints keeps the Koios token file ([1a28d5e](https://github.com/lambdasistemi/singular/commit/1a28d5e43bb4c8884be00d868dd6906092757933))
* the registry rename gate reads text files only ([5d8fb38](https://github.com/lambdasistemi/singular/commit/5d8fb38de19e5fa38d58a819b2bcd53fec570171))


### Documentation

* Demo 1 a Cardano user can follow literally on preprod ([85572a7](https://github.com/lambdasistemi/singular/commit/85572a7840f4331b32e6f42995afd2b6e7ebbb66))
* install the commands without Nix ([39523c2](https://github.com/lambdasistemi/singular/commit/39523c28c513e3219c232b2fb27946874b9bb50e))
* link the Demo 1 shell repository as the first way to get the programs ([8dc71f8](https://github.com/lambdasistemi/singular/commit/8dc71f859821d0b510f5ed4c585d4d0d6b964f71))
* link the Demo 1 shell repository as the first way to get the programs ([368e4ff](https://github.com/lambdasistemi/singular/commit/368e4ffa54ddce6ea2ecf138eb97cb9f60ed0226))
* narration clips for the install page ([735f1c6](https://github.com/lambdasistemi/singular/commit/735f1c60d025ec86772c1588ea1744aac5a65fb4))
* narration for the changed pages ([ef8ba11](https://github.com/lambdasistemi/singular/commit/ef8ba1134151cbbd5b594cf36421e978faa3485b))
* one funded output, Koios only, vault first, current tags and paths ([7dff65c](https://github.com/lambdasistemi/singular/commit/7dff65c17567079e5bb8a7dfcd0762f484ea4526))
* one title for the entry page, narrow flowcharts, a glossary pointer on the command reference ([05e992d](https://github.com/lambdasistemi/singular/commit/05e992dfa2f50439ce6b995b8862b44527546c45))
* preprod runbook, run page published on the site, nav and home page ([680342f](https://github.com/lambdasistemi/singular/commit/680342fde2bfd99f5a76ceb0109ca8ee490c0a47))
* say that a binary install without Nix is coming ([b55fee9](https://github.com/lambdasistemi/singular/commit/b55fee9146f4d35eadb4fca4b2a68833b381f8db))
* say what a write's outlay allowance is for and what the booking measured on preprod ([2fa9da3](https://github.com/lambdasistemi/singular/commit/2fa9da31ae2c5538c6d9ab06c84a2cf344571d17))
* the archive run page builds, runs and waits as written, and the guide starts with Demo 1 ([1f8d7a2](https://github.com/lambdasistemi/singular/commit/1f8d7a2dfa14dafafdc03e6ee26db81949397ae6))
* the command reference quotes the programs' help, held to what they print ([00e007d](https://github.com/lambdasistemi/singular/commit/00e007d22eb15c0da3de53c1eeaff55d26f359b4))
* the six settings and the config file in the command reference ([813c3f8](https://github.com/lambdasistemi/singular/commit/813c3f888539a124f4a3280327bf07f8d6b606b2))

## [0.12.0](https://github.com/lambdasistemi/singular/compare/v0.11.0...v0.12.0) (2026-10-18)


### Features

* **491:** the booking preview shows the planned preparation ([44f6f63](https://github.com/lambdasistemi/singular/commit/44f6f6371972d2b581c36d16ba34131ee6d8e731))
* **494:** accept in-window mismatch rejection and record the foldable one unmet ([8ced375](https://github.com/lambdasistemi/singular/commit/8ced375967b7e9a2744484dea94f57fb7d4c8924))
* **494:** read the retraction window from the booked time ([6d3f00e](https://github.com/lambdasistemi/singular/commit/6d3f00ef39e87b1c2856831bb6368a655a70b68e))
* **494:** refuse rejection without bound evidence for mismatch or expiry ([976d37c](https://github.com/lambdasistemi/singular/commit/976d37c51bcdbb60e8e523601a2a080133fa879a))
* admit economic folds with exact value routing ([156818c](https://github.com/lambdasistemi/singular/commit/156818c337b6e361cabcfed262c8deec3effdc24))
* admit rejection by reading the state ([aece31e](https://github.com/lambdasistemi/singular/commit/aece31ee0bfdab4019dc108caef273bd8a1a9d2b))
* answer chain reads as if the staged transactions had landed ([8fb0a96](https://github.com/lambdasistemi/singular/commit/8fb0a96defa1f317f0dd7dc5d0918e8653a9cb85))
* bind trie-ready tags to their booked requests ([9367ace](https://github.com/lambdasistemi/singular/commit/9367ace3641940b5c64327f18623e6979412328f))
* judge a staged run's bundle by its members' identities and the tip ([48a0333](https://github.com/lambdasistemi/singular/commit/48a033365149fdca79562ec9ef68b117987af662))
* judge economic refunds and retractions ([926779b](https://github.com/lambdasistemi/singular/commit/926779bee2b1dc4505a741b787474ac113cd43d0))
* keep one minimum tip under the existing state key ([fe039a2](https://github.com/lambdasistemi/singular/commit/fe039a247f1fd1793eef5cc15f6c8924e8032ba1))
* model and prove registration booking ([05eb1ba](https://github.com/lambdasistemi/singular/commit/05eb1baf152e7f9253888ee2c267bf15e02fc586))
* **model:** book terminations with custody-backed singular tags ([10e487c](https://github.com/lambdasistemi/singular/commit/10e487c7d6b60b5e52a993001be9f2b24d1b243b))
* **model:** fund retraction fees from ordinary inputs ([06c5115](https://github.com/lambdasistemi/singular/commit/06c51154a47255f7384db44bba8cb33a1752403a))
* **model:** prove funded retraction payments and availability ([4254a30](https://github.com/lambdasistemi/singular/commit/4254a3073fe0457946eba0a68d974c999c930ebf))
* open-datum create stages its whole chain and a pending bundle stops the next write ([909e669](https://github.com/lambdasistemi/singular/commit/909e6694d21119075e035bebe8a7ee39d9a4e546))
* open-datum writes name the external signer on the command line ([0845cf8](https://github.com/lambdasistemi/singular/commit/0845cf826ddb9a5e351afe063d3403c71cc24700))
* open-datum writes sign from the vault and send through the submit core ([c2cad8f](https://github.com/lambdasistemi/singular/commit/c2cad8fac27a4db7fb9dddbe9753b8381f2de98f))
* open-datum writes under an external signer stage one bundle ([a8bf573](https://github.com/lambdasistemi/singular/commit/a8bf573a242638adac00996ddb4add4843ec8490))
* preserve economic parameters and model transaction values ([5e2665f](https://github.com/lambdasistemi/singular/commit/5e2665fe1aa8f1f20128103ec3a59af00d8a95d6))
* prove economic fold accounting and availability ([c5480e8](https://github.com/lambdasistemi/singular/commit/c5480e8c90cfc286675f2b43c60c713220658291))
* prove refund floors for economic exits ([130c1c1](https://github.com/lambdasistemi/singular/commit/130c1c1cdaffdc24fa9576527b56a2ac2ac92460))
* prove rejection preserves the registry ([128b49c](https://github.com/lambdasistemi/singular/commit/128b49c8393c3411136d24ccddfa4ea9250defcf))
* read the external signer in the shared flag group ([5b18cae](https://github.com/lambdasistemi/singular/commit/5b18caead51d7e253e618f30b70c23c5c25c596e))
* sign a write's bundle from the vault and send it through the submit core ([ae869a1](https://github.com/lambdasistemi/singular/commit/ae869a141d0ddc47e7b3a41287d396036fe361c1))
* stage create's whole chain as one bundle for an external signer ([2344d90](https://github.com/lambdasistemi/singular/commit/2344d90cb232b8807cb63cce15b2a6523ef260d9))
* stage fold, reject and reclaim as one bundle for an external signer ([ac8ec24](https://github.com/lambdasistemi/singular/commit/ac8ec24f00b160aee5cf4a1beab7c9987f09974b))
* **submit:** match witnesses, derive needed keys and plan the sends ([88d9fcd](https://github.com/lambdasistemi/singular/commit/88d9fcd47a758cc1aa4d6f471c7fb7135ebbd1d7))
* **submit:** read where a transaction sits, assemble it from witnesses ([49b4159](https://github.com/lambdasistemi/singular/commit/49b415953cfccf5e021251b70013a4fb99f66d11))
* **submit:** the submit verb, its receipt, docs and devnet rows ([b967426](https://github.com/lambdasistemi/singular/commit/b967426bdcefcf752c8888f6bddba4114d396ca1))
* the devnet funds a given address ([2169172](https://github.com/lambdasistemi/singular/commit/21691727e623a415663922e45429365fe78bf996))


### Fixes

* **494:** restore the loud different-reason failure for lawful rows ([f41c571](https://github.com/lambdasistemi/singular/commit/f41c57109757cb1f83dddffa837e8b50aeb03353))
* complete the combined live step in the unsupported booking branch ([3ea756f](https://github.com/lambdasistemi/singular/commit/3ea756f8ed2ce929efb4443ddc4d3f709bce22e1))
* compose fold witnesses with protected rejection fixtures ([02a1547](https://github.com/lambdasistemi/singular/commit/02a154797259a56fee16a7170c33dd1ef390f512))
* count public statements across module boundaries ([06c03ac](https://github.com/lambdasistemi/singular/commit/06c03ac160d79844b16b67128e2b70c64653c4e0))
* keep one booked time field in simulator requests ([ded82d8](https://github.com/lambdasistemi/singular/commit/ded82d84c34cee834740fbe25aac2331bdebc7c5))
* publish legacy rejection comparisons as unmet ([6206cad](https://github.com/lambdasistemi/singular/commit/6206cadf332815bdd72eda66bf193cff87ad2903))
* **rebase:** bind the model harness sites on rebased main ([e1bc93b](https://github.com/lambdasistemi/singular/commit/e1bc93b2bc9b1b7f95f9db8f28afa056a5d844fb))
* remove trailing blank line from refund proofs ([87c6cf4](https://github.com/lambdasistemi/singular/commit/87c6cf40e04b2f591b92f3e996878a989fa62d4e))
* retain the booked clock in combined driver questions ([f11145a](https://github.com/lambdasistemi/singular/commit/f11145aca7647b39ab1679e0189a56a2531a67c4))
* take the staged run's submission from composition and build the conformance runner ([6a259ad](https://github.com/lambdasistemi/singular/commit/6a259ad9c30c57034f6d7b7cb76bae4c6cf239da))
* write the state token identity only when it differs from the registry default ([e0934a2](https://github.com/lambdasistemi/singular/commit/e0934a220cf087e45bb8309f129db4578bcf4ecd))


### Documentation

* **494:** add the economics paper page, pdf build and site checks ([47d8a9d](https://github.com/lambdasistemi/singular/commit/47d8a9d5b20d51e0c6ef935fa07855d971e02c79))
* **494:** add the gate rows of the economic slices ([284448a](https://github.com/lambdasistemi/singular/commit/284448abb218aa4a7b13fbbf812daa049dc38fe1))
* **494:** add the model rows and brief of slice five and run the economic slices before slice four ([33f00ce](https://github.com/lambdasistemi/singular/commit/33f00ce4c78112f59e62404e914e2553a623ef75))
* **494:** add the wrong-reason control to the gate of the later slices ([096a344](https://github.com/lambdasistemi/singular/commit/096a344a285546bf18630a0068c1a030748579e4))
* **494:** close slice five and record what its run settled ([a9a43e4](https://github.com/lambdasistemi/singular/commit/a9a43e44583a3fca6968c193ed8a6029a0f9d8ba))
* **494:** correct the edges, the time unit and the cross references of the paper draft ([f454fa6](https://github.com/lambdasistemi/singular/commit/f454fa69b0145f2dc293991a050e6ec148c508eb))
* **494:** draft the economics paper source and bibliography ([43ef537](https://github.com/lambdasistemi/singular/commit/43ef537a362ca9a8984f9a0021f364df9ecec066))
* **494:** fold the plan review into the economics plan ([8fa5c16](https://github.com/lambdasistemi/singular/commit/8fa5c16a6f557801d4f30ce5aa87f4d435c4f095))
* **494:** keep the fold model out of the Lean review slice until another lane's change lands ([cc9a3d7](https://github.com/lambdasistemi/singular/commit/cc9a3d7ff633399ec1f6d686137a219b4dc97c75))
* **494:** keep the paper pdf under the site prefix ([16b3275](https://github.com/lambdasistemi/singular/commit/16b3275a9b1433dd95cd63d86c3c6262f64453af))
* **494:** link the paper pdf with the site absolute form ([6e1a193](https://github.com/lambdasistemi/singular/commit/6e1a19393012070c81591748242d8d8c4a831483))
* **494:** name the amendment 1.18.0 in the spec pages ([5fbe90e](https://github.com/lambdasistemi/singular/commit/5fbe90ea7cf14dbc18d8c57b3a6b2a087c090074))
* **494:** number the amendment 1.17.0 on the plan pages ([b11d145](https://github.com/lambdasistemi/singular/commit/b11d1453634ad71e6d91e21a6f2650ba74481c67))
* **494:** plan a review and improvement slice of the Lean base before slice six ([6761648](https://github.com/lambdasistemi/singular/commit/67616484f92f48e4f45f64fca18631bda1f132d0))
* **494:** plan protected rejection on the two-edge model ([4d3caef](https://github.com/lambdasistemi/singular/commit/4d3caef88e6f99e23de032c32b33119e829e65f3))
* **494:** plan slice eleven, a retraction that pays its ledger fee ([1c92672](https://github.com/lambdasistemi/singular/commit/1c92672b5215ad0868d09bfbeccc2b577561a625))
* **494:** plan the economic model again on the decided design ([90f19d9](https://github.com/lambdasistemi/singular/commit/90f19d98871d144841ed800b863412e285f68a99))
* **494:** plan the economic model, its theorems and the paper ([e7d50df](https://github.com/lambdasistemi/singular/commit/e7d50dfe90c7ef3af6a87800125d550d6086f485))
* **494:** quote the rulings in the mandate and each slice brief ([4be1335](https://github.com/lambdasistemi/singular/commit/4be13351f483b3246f63ae2bca2ee1e951d78c96))
* **494:** rebase the plan onto e7b55ac9 ([93e573e](https://github.com/lambdasistemi/singular/commit/93e573edf5a92da2c263381eeea10bc053941be5))
* **494:** record slice eight and write the brief of slice eight-c ([b4ca8a6](https://github.com/lambdasistemi/singular/commit/b4ca8a6895c929a296ba9c78216097b98fe56dfc))
* **494:** record slice eight-a and where the fold model lives ([32634a3](https://github.com/lambdasistemi/singular/commit/32634a3f8a03198d04322c83f4200a31c9125ddc))
* **494:** record slice eight-c ([614895d](https://github.com/lambdasistemi/singular/commit/614895d666f0314ea72700a80ebb6cfdd56b4af9))
* **494:** record slice eleven, the retraction that pays its ledger fee ([0352c89](https://github.com/lambdasistemi/singular/commit/0352c8989da5ef11f54a9d46d9825a5e36525bc0))
* **494:** record slice five-b and the new homes of declarations ([74ec91b](https://github.com/lambdasistemi/singular/commit/74ec91b7ace766e016792ad4a925f91a39b32661))
* **494:** record slice nine and write the brief of slice ten ([8a93bbc](https://github.com/lambdasistemi/singular/commit/8a93bbcf533dab285f68722393654ec8d0c3cbea))
* **494:** record slice seven and what the termination fold must follow ([65d4537](https://github.com/lambdasistemi/singular/commit/65d45376a869648cd7d6e58fa23056f47d8f73b1))
* **494:** record slice seven-b and write the brief of slice seven-c ([363dd1d](https://github.com/lambdasistemi/singular/commit/363dd1de6071ef93c537b5195aafb5b74dd4cb04))
* **494:** record slice seven-c and write the brief of slice eight ([a255b75](https://github.com/lambdasistemi/singular/commit/a255b7557506d25c97d0a72ba027a78d1cdfc4d4))
* **494:** record slice six and the open source of the carrier amount ([ae9df7c](https://github.com/lambdasistemi/singular/commit/ae9df7c79c4c420dc6522840e68c46650a2527bb))
* **494:** record slice ten and correct the application tag supply wording ([192c335](https://github.com/lambdasistemi/singular/commit/192c335214d30e776a05a7525b603b8cb931a047))
* **494:** record the repair of the written form of a built transaction ([0fd8e02](https://github.com/lambdasistemi/singular/commit/0fd8e02b965928e1eb0354db34d3d2edae0d5ec8))
* **494:** record the reviewed terms of the economic plan ([3b9dff8](https://github.com/lambdasistemi/singular/commit/3b9dff8c2c5c83d8b5cd36b7f52a3dfd54995781))
* **494:** release the economic contract and the model revision ([b44ef16](https://github.com/lambdasistemi/singular/commit/b44ef16c289cc3ad394be773237a86bb7e8eb9dd))
* **494:** say which pages describe the first stage of the ticket ([dd4f7aa](https://github.com/lambdasistemi/singular/commit/dd4f7aa00308dcf62426a24067b27c4509150649))
* **494:** sign the rows and write the brief of slice five ([df39a43](https://github.com/lambdasistemi/singular/commit/df39a4378fc44b542ca9e6464e9848912f3ecec3))
* **494:** take the rulings on the trie-ready tag, the tip and the carrier into the plan ([ffe4cac](https://github.com/lambdasistemi/singular/commit/ffe4cac7478f1d31cb0814fb6f66dbcb0f8ca584))
* **494:** use the agreed names of the three tags ([bf1c0e6](https://github.com/lambdasistemi/singular/commit/bf1c0e6af8797ad374be6547fe63facd91424f80))
* **494:** write the brief of slice nine, refunds ([8558647](https://github.com/lambdasistemi/singular/commit/8558647d75f26ef7ed2093e05e54fa8d58434ae8))
* **494:** write the brief of slice seven-b, the trie-ready tag ([ca383a1](https://github.com/lambdasistemi/singular/commit/ca383a185b38833fd3fc822d11f280423ad186bc))
* **494:** write the brief of slice seven, terminations ([2705389](https://github.com/lambdasistemi/singular/commit/270538941ac5fcdacb499e79dcffb9ceafb46ac6))
* **494:** write the brief of slice six, registrations ([bdb7f87](https://github.com/lambdasistemi/singular/commit/bdb7f8795a60046dbc835b361e98bc4f8d8b128d))
* a pending bundle stops only the next write of the same registry and wallet ([859cf36](https://github.com/lambdasistemi/singular/commit/859cf36ef582a56f75b3943dd017db6f7da0ccbe))
* bind economic claims to checked model declarations ([2ade904](https://github.com/lambdasistemi/singular/commit/2ade904e5d053737724450177ca5fd9d420cc451))
* document the staged signers and the bundle phase ([fe726f5](https://github.com/lambdasistemi/singular/commit/fe726f56847db0a886450baa66654c4758d55dbb))
* link paper evidence to shipped model sources ([620cf6e](https://github.com/lambdasistemi/singular/commit/620cf6ed2becf9109ac5450f3742a34495cead86))
* **model:** state funded retraction in the constitution ([d1794fb](https://github.com/lambdasistemi/singular/commit/d1794fb5ad2ab727f0cdbc6d1e64f2c6e2bc75ab))
* number the protected rejection amendment after the fold amendment ([c534a02](https://github.com/lambdasistemi/singular/commit/c534a0253f3a37e6a5d6bc3d672fc043de8d0058))
* **paper:** bind funded retraction to the checked model ([75a5ccb](https://github.com/lambdasistemi/singular/commit/75a5ccb78c8d9aa9ea96f56ac4df634d99e63766))
* **paper:** explain the five properties through their stories ([d728187](https://github.com/lambdasistemi/singular/commit/d728187ff6126b9284513a34ee8b1bc886fca56a))
* **paper:** move the model pin to the rebased revision ([4a0ace9](https://github.com/lambdasistemi/singular/commit/4a0ace9c39c6f2f584211cdadf6a1b15083d7491))
* **paper:** read a lookup as active, terminal or unknown ([e907855](https://github.com/lambdasistemi/singular/commit/e907855faf56fcdb882cb07f507a610ec3c5eebb))
* publish registry paper page and narrated evidence ([35bcc20](https://github.com/lambdasistemi/singular/commit/35bcc20a64deb119a65815cda1f36127d72792fa))
* renumber the protected rejection amendment to 1.18.0 ([9e57c02](https://github.com/lambdasistemi/singular/commit/9e57c02d3b5a5957b96724b299df35dea0050aec))
* retain canonical published paper download route ([d1bde3a](https://github.com/lambdasistemi/singular/commit/d1bde3a2219ad966b437a281f542bb9a5c50581f))
* rewrite registry paper context and economic boundaries ([962e5f2](https://github.com/lambdasistemi/singular/commit/962e5f2aed3f5307a9e39cd19a1fc2f42f0d0d95))
* **specs:** move the pending-bundle row after the journal phase ([#642](https://github.com/lambdasistemi/singular/issues/642)) ([76a3e83](https://github.com/lambdasistemi/singular/commit/76a3e83dcf2f823b91f39e49f05285a87f643930))
* **specs:** name the command-failure module below the write session ([#641](https://github.com/lambdasistemi/singular/issues/641)) ([27aad40](https://github.com/lambdasistemi/singular/commit/27aad40d1bd29a7b8c9522083983c37896ea8d9e))
* **specs:** plan open-datum writes that end in a bundle or sign from the vault ([#642](https://github.com/lambdasistemi/singular/issues/642)) ([a988b42](https://github.com/lambdasistemi/singular/commit/a988b42fd45549d84aff7e28bb001f6587769e55))
* **specs:** plan registry writes that end in a bundle or sign from the vault ([#641](https://github.com/lambdasistemi/singular/issues/641)) ([93998c2](https://github.com/lambdasistemi/singular/commit/93998c2be22a3c2a372c46ade7b1cedf4e0c475d))
* **specs:** plan submitting a signed bundle without sending anything twice ([#640](https://github.com/lambdasistemi/singular/issues/640)) ([16ecdd5](https://github.com/lambdasistemi/singular/commit/16ecdd56cf3db8559b9a850ed5747ec96faf2a8c))
* **specs:** rebind the plan to the merged submit interface ([#641](https://github.com/lambdasistemi/singular/issues/641)) ([98ee30e](https://github.com/lambdasistemi/singular/commit/98ee30e6507a386b9483a73e67d60bd34d289b2d))
* **specs:** record the chained view's history range and staged inputs ([#641](https://github.com/lambdasistemi/singular/issues/641)) ([9b809ea](https://github.com/lambdasistemi/singular/commit/9b809eaaec097158673076ce614a0e8cb80fc1b7))
* **specs:** stamp issue 642's tasks; the key-file retirement moved to issue 672 ([b47bef2](https://github.com/lambdasistemi/singular/commit/b47bef2dc944517f455e81ca75733fce3cf1668c))
* **specs:** state the bundle deadlines and the create limit as the code has them ([#641](https://github.com/lambdasistemi/singular/issues/641)) ([68b97de](https://github.com/lambdasistemi/singular/commit/68b97de2a08a7273e6c5ea9288d87b3b93a49628))
* state the ruled economic translation ([29709b8](https://github.com/lambdasistemi/singular/commit/29709b86c14e523a91b9455332aafaaf9481d1dd))
* the guides sign open-datum commands from a vault or externally, and say which harnesses keep key files ([7062744](https://github.com/lambdasistemi/singular/commit/70627440e0302b0a573c2e38d82bcf8e5695d2a2))
* the integrator guide teaches the vault and the external signer only ([e5d0bf7](https://github.com/lambdasistemi/singular/commit/e5d0bf72ae8e85ec0c6dafd34ccf438a6fb43569))
* the limit of a pending bundle is stated per kind of bundle, and wallet create asks twice ([d83aff8](https://github.com/lambdasistemi/singular/commit/d83aff8cfe1785c6672e4741c2c3883707cbcafd))
* the preprod walk-through shows signing without a key file ([18606bf](https://github.com/lambdasistemi/singular/commit/18606bfa61e466b920088450e65726b328d093d8))


### Automation

* give the other session fixtures the inclusion read ([f05eea3](https://github.com/lambdasistemi/singular/commit/f05eea36c66a33a1dd3ea563daf1dcf2e655835a))

## [0.11.0](https://github.com/lambdasistemi/singular/compare/v0.10.1...v0.11.0) (2026-10-16)


### Features

* **491:** fold, reject and reclaim prepare a funding output when none suits ([8090b5c](https://github.com/lambdasistemi/singular/commit/8090b5c1e6a96df63f23fb6a07e4c94cd057d623))
* **491:** insert and terminate prepare a funding output when none suits ([d3c330b](https://github.com/lambdasistemi/singular/commit/d3c330b8d9dc95f6bee357f7f6d09d4f1fcfb575))
* **491:** plan one preparation transaction that funds the wallet ([758eaf2](https://github.com/lambdasistemi/singular/commit/758eaf26c814d15a36c257fb8aa22acff2a7a751))
* **491:** plan the funding preparation for a preview without submitting it ([ad93787](https://github.com/lambdasistemi/singular/commit/ad9378789fbb5c86fd4249e6661e8ef5f57a8dcc))
* **518:** reconciliation reads every transition of a fold ([c54f040](https://github.com/lambdasistemi/singular/commit/c54f040d85060c65e7bce16f04c0358a82361d4b))
* **518:** the capacity bound of a fold is nine ([aca4ee4](https://github.com/lambdasistemi/singular/commit/aca4ee43b48e40ec93932521de97e3a7892b2d6b))
* **518:** the Demo 1 journey settles two actors in one fold ([52d64bb](https://github.com/lambdasistemi/singular/commit/52d64bb625c445c51b54d49f07ffd859bd3c4158))
* **518:** the fold settles every selected request in one transaction ([0058081](https://github.com/lambdasistemi/singular/commit/0058081183b21853284e05cd5f864d332c91558d))
* **518:** the fold's journal line lists its transitions ([bd46de2](https://github.com/lambdasistemi/singular/commit/bd46de216cb011000145c876af7e2eb52b5eae9a))
* **518:** the fold's result lists its settled requests ([9bc8f72](https://github.com/lambdasistemi/singular/commit/9bc8f72a720df2e233c16c830357eec675c9e7b0))
* **528:** keri-stub convict books a termination and folds it terminal, with the journey to Terminal and its hosted job ([52d3b41](https://github.com/lambdasistemi/singular/commit/52d3b4172d0dfadf62ff1752d83a6fc92a759ea1))
* **528:** keri-stub register books an insertion and folds it, with its journey and the script serving mint and spend ([18d07de](https://github.com/lambdasistemi/singular/commit/18d07de1d7c90863b2099593bdeb385d7c66a2ba))
* **528:** the keri stub, a second application against the registry library ([6d2de3a](https://github.com/lambdasistemi/singular/commit/6d2de3a542b7cc622fcdfc0dc25feb7bac1383b5))
* **528:** the keri-stub package: value, script pin, and a parser on the shared flag group ([93aa8d5](https://github.com/lambdasistemi/singular/commit/93aa8d58c8df448d0dfe6a68375fa6f876fae0bd))
* **528:** the separation check covers the keri stub and naming-onchain ([ff4dae3](https://github.com/lambdasistemi/singular/commit/ff4dae32a523cea82e3368199714b63e8da87c02))
* add the wallet verbs that keep a signing key in an encrypted vault ([72f8fd1](https://github.com/lambdasistemi/singular/commit/72f8fd15503c09d081eec2b5b24e0530b35080c7))
* decode, check and witness a bundle of unsigned transactions ([db2c2ab](https://github.com/lambdasistemi/singular/commit/db2c2ab4675b7274a2a30992c4a38c40be3b353b))
* **model:** admit a fold only inside every request's processing window ([#519](https://github.com/lambdasistemi/singular/issues/519)) ([55a64aa](https://github.com/lambdasistemi/singular/commit/55a64aa953ad0ab7f19904a9a8d8c84a42f49ba8))
* **model:** admit a fold only inside every request's processing window ([#519](https://github.com/lambdasistemi/singular/issues/519)) ([83f9574](https://github.com/lambdasistemi/singular/commit/83f957433aab4c64a1b88323d0ab863ce519a713))
* **model:** refuse a batch that terminates a key it just registered ([#519](https://github.com/lambdasistemi/singular/issues/519)) ([d4f8d94](https://github.com/lambdasistemi/singular/commit/d4f8d94a7350479f381370ec193d04652678b222))
* **model:** refuse a batch that terminates a key it just registered ([#519](https://github.com/lambdasistemi/singular/issues/519)) ([7cd2b53](https://github.com/lambdasistemi/singular/commit/7cd2b53e28212c95a82eacdefa22f008ff4949ee))
* **negative-host:** a mutant of the registry's occupied-key defence ([8c2d555](https://github.com/lambdasistemi/singular/commit/8c2d555c96be57d57d4aea477e44b470c8d6e170))
* **negative-host:** a mutant of the registry's occupied-key rule ([#559](https://github.com/lambdasistemi/singular/issues/559)) ([3bff7e6](https://github.com/lambdasistemi/singular/commit/3bff7e6c3519c2b49f0262ec23f589fd34aa2759))
* **negative-host:** add the closed-update-accepted mutant and its self-check ([#661](https://github.com/lambdasistemi/singular/issues/661)) ([8924a0b](https://github.com/lambdasistemi/singular/commit/8924a0b9622a424fbe61ff720cb5394802381bab))
* **negative-host:** follow a registry's mode and add the closed-update part ([#661](https://github.com/lambdasistemi/singular/issues/661)) ([e312a64](https://github.com/lambdasistemi/singular/commit/e312a64f765ef8a42588f460929af4d9ce177214))
* **negative-host:** the owner reclaims the booking a refused insertion strands ([84396b3](https://github.com/lambdasistemi/singular/commit/84396b39878f90cf140d2d49f67efa43ace7053b))
* **onchain:** add the closed-datum entry point to the open-datum application ([#651](https://github.com/lambdasistemi/singular/issues/651)) ([edfe6ef](https://github.com/lambdasistemi/singular/commit/edfe6efa23424478bb047f822c4b5dcf8ed46223))
* **open-datum:** create a closed-datum registry and follow its mode ([#654](https://github.com/lambdasistemi/singular/issues/654)) ([4e750d3](https://github.com/lambdasistemi/singular/commit/4e750d394fcfcbb988c23fe3bf373eec4216fe74))
* **registry:** refuse a fold outside its window and name it not-phase1 ([#519](https://github.com/lambdasistemi/singular/issues/519)) ([0a9d7c3](https://github.com/lambdasistemi/singular/commit/0a9d7c38446d186b6303addc8edea0e455600d56))
* **registry:** refuse a fold outside its window and name it not-phase1 ([#519](https://github.com/lambdasistemi/singular/issues/519)) ([c720537](https://github.com/lambdasistemi/singular/commit/c7205370f4ced7d588cb3c625b1ce2efde0d901a))
* seal and open the encrypted wallet vault, from the wallet loader's own parts ([8de599b](https://github.com/lambdasistemi/singular/commit/8de599bcf5e487c9f87caf5c4f07d4cee1f5e922))
* sign a bundle of unsigned transactions from the wallet vault ([9a8014e](https://github.com/lambdasistemi/singular/commit/9a8014e2e7054806e196101c4dfbbf091c45d027))
* the owner's reclaim after a refused insertion and the page that shows what the chain refuses ([#358](https://github.com/lambdasistemi/singular/issues/358), part B2) ([1d9f8b0](https://github.com/lambdasistemi/singular/commit/1d9f8b0da3aee5a4743b718b22abea99ef1501ff))


### Fixes

* **518:** the capacity bound of one gives recovery as its reason ([1879f9f](https://github.com/lambdasistemi/singular/commit/1879f9fac845f11c9d352d9999d5f907b8668de2))
* **518:** the deployment identity check waits for its devnet before removing the directory ([30b76f5](https://github.com/lambdasistemi/singular/commit/30b76f5ba28c2ac2fc39069adfe1361ea19b9cef))
* **518:** the readers of the settled list hold at bound nine ([3d303c8](https://github.com/lambdasistemi/singular/commit/3d303c839be05ecf55e8c824cd2f3ab85a3a11e7))
* **518:** the two-actor journey reads the settled list of the fold receipt ([2235491](https://github.com/lambdasistemi/singular/commit/2235491cc525ecb6bf9681a7f0dcca36ed9fbcf0))
* **526:** judge the wallet on the operation's measured cost, not a fixed floor ([533d554](https://github.com/lambdasistemi/singular/commit/533d5541d08e8c35263aa508287afa54a5aa3600))
* **526:** refuse an empty wallet with the faucet step and judge it the same on the devnet ([303123c](https://github.com/lambdasistemi/singular/commit/303123c81109988edcec21b026e4d33dbc5927c4))
* **528:** the keri stub reads the settled list of the fold receipt ([e4f47da](https://github.com/lambdasistemi/singular/commit/e4f47dab0b55e81059919df42ed530ad0d69fe75))
* **528:** the keri stub's flake declares only what a hosted job runs ([59ab5f4](https://github.com/lambdasistemi/singular/commit/59ab5f4f726d3a9a78ebbd6492d342beebb23f62))
* **conformance:** keep validity intervals open until the row submits ([bad168e](https://github.com/lambdasistemi/singular/commit/bad168e0330eb818fa413267d469019c0490ded7))
* **conformance:** keep validity intervals open until the row submits ([914ccf9](https://github.com/lambdasistemi/singular/commit/914ccf92eef264ba802fd008aa1b9dab50bd2531))
* **rebase:** adapt ownership data to [#526](https://github.com/lambdasistemi/singular/issues/526) wallet-floor on rebased main ([5895bd5](https://github.com/lambdasistemi/singular/commit/5895bd5feb91abd795f83e4e3aee4c0f76dd4fad))
* **rebase:** bind the two [#518](https://github.com/lambdasistemi/singular/issues/518) fold-harness sites on rebased main ([da62196](https://github.com/lambdasistemi/singular/commit/da62196c76a1517181fac2a427e3b141d6f4a5ca))
* **rebase:** census counts for [#503](https://github.com/lambdasistemi/singular/issues/503) page modules on final main ([15cb3a9](https://github.com/lambdasistemi/singular/commit/15cb3a9b3dfc8467b455756715528224a798032f))
* **recovery:** pair each forged block with its own adoption in the rollback controls ([12cb5b2](https://github.com/lambdasistemi/singular/commit/12cb5b21b06b01734340c32644f1f34982a40cab))
* **recovery:** pair each forged block with its own adoption in the rollback controls ([34449db](https://github.com/lambdasistemi/singular/commit/34449db7b5d7f793ae9b9b86e33828bf0faebd81))
* **registry:** keep the snapshot refusal for an undecodable edge before the edge guard ([#519](https://github.com/lambdasistemi/singular/issues/519)) ([9bdc4eb](https://github.com/lambdasistemi/singular/commit/9bdc4ebb88f5acd047c8545806419194a62a43f5))


### Documentation

* **491:** narrate the funding paragraph and the module extent ([913c5eb](https://github.com/lambdasistemi/singular/commit/913c5eb2edc278405b4f043e360af56d59a0de73))
* **491:** say how fold, reject and reclaim fund when no output suits ([2b6b8ad](https://github.com/lambdasistemi/singular/commit/2b6b8ad0bd5968e22321e88c6cb8168819c01b5d))
* **518:** check the tasks of pull request 3a ([bb633f9](https://github.com/lambdasistemi/singular/commit/bb633f9cfc43a99919dfa6948a3e791c4e63694d))
* **518:** check the tasks of pull request 3b ([7bf3e84](https://github.com/lambdasistemi/singular/commit/7bf3e8491d4a2cb60c4053c53da505bde525024a))
* **518:** check the tasks of pull request 3c ([c9fbb2d](https://github.com/lambdasistemi/singular/commit/c9fbb2d513eb24871c85339013442f63f5b47990))
* **518:** cut pull request 3 in three ([07b34e4](https://github.com/lambdasistemi/singular/commit/07b34e40e7d09039995622ef04d0873d7fb5feec))
* **518:** plan pull request 3 as 3a and 3b against main e7b55ac9 ([28b304c](https://github.com/lambdasistemi/singular/commit/28b304c923597023690e38382486f29a4d228e2a))
* **518:** plan the receipt readers and the removal of the earlier receipt fields ([5ba1ebb](https://github.com/lambdasistemi/singular/commit/5ba1ebb0a1cc3167c2bc87897204a66ec4c0b013))
* **518:** regenerate the narration of the node guide ([2341397](https://github.com/lambdasistemi/singular/commit/2341397226eafd5404c1c9e0a2976309c14b16c2))
* **518:** regenerate the narration of the node guide ([12c76dd](https://github.com/lambdasistemi/singular/commit/12c76ddc1771753ce560b08c12bcc78ef9f218ed))
* **518:** regenerate the narration of the node guide ([6b017de](https://github.com/lambdasistemi/singular/commit/6b017de424939dcb8e221585146dc2cd863f6942))
* **518:** regenerate the narration of the pages ([94f8b10](https://github.com/lambdasistemi/singular/commit/94f8b100d26c47f5bea882596a302aa67924cd6d))
* **518:** regenerate the narration of the three pages ([c2bb61d](https://github.com/lambdasistemi/singular/commit/c2bb61d908ca42f1149a6bfd2056418e411382ed))
* **518:** the module comments say the fold settles every request that passes ([52dd19c](https://github.com/lambdasistemi/singular/commit/52dd19cb6e259b3e6928da671b564ef4a6856c36))
* **518:** the node guide gives recovery as the reason for the bound of one ([9517319](https://github.com/lambdasistemi/singular/commit/9517319e36dfaf0878bcaa7bf094a08685001a70))
* **518:** the node guide says the earlier receipt fields are gone ([3f00fad](https://github.com/lambdasistemi/singular/commit/3f00fad6f1a0dfb6c83fea0063a3370c0fe0d251))
* **518:** the node guide states the bound of nine and the whole behaviour ([510fc49](https://github.com/lambdasistemi/singular/commit/510fc495ae7a5dd5f1cc6bd8a2cede4183f8b524))
* **518:** the other pages state the list receipt; the deployment identity check waits for its devnet ([e0bc763](https://github.com/lambdasistemi/singular/commit/e0bc76370f991191a4f66afca9a63d410978ac86))
* **518:** the pages state the bound of nine and the recovery of a fold of several requests ([06617e2](https://github.com/lambdasistemi/singular/commit/06617e26f89d664b8bef64bb4d31c13751a70014))
* **518:** the preprod page, the fold responsibilities page and the rehearsal document state the list receipt ([da0c963](https://github.com/lambdasistemi/singular/commit/da0c9634abd88086302b4a46bba0211f38d524ed))
* **518:** the touch list, plan and tasks name the two-actor journey and the sweep by consumer ([49e3eb5](https://github.com/lambdasistemi/singular/commit/49e3eb570e0b3576d6f30021db179728c301cdfc))
* **526:** mandate for judging the wallet on the operation's measured cost ([b7dacb2](https://github.com/lambdasistemi/singular/commit/b7dacb2b65e379a4f41cde45146f9b62ea09e701))
* **526:** the fold reserve comes from the parameters and the reference scripts the fold reads ([45d9fd0](https://github.com/lambdasistemi/singular/commit/45d9fd0d832ec1728f52177feb0e4010ea9a467c))
* **526:** the mandate follows the rulings: faucet step, end-to-end row, final touch list ([4cfdfb8](https://github.com/lambdasistemi/singular/commit/4cfdfb8a77803dda9a43612ca430cacea27d7878))
* **526:** the narration of the node guide follows the wallet paragraph ([9d3a177](https://github.com/lambdasistemi/singular/commit/9d3a177ac5295d1e14a21d4668f4abf7af955afd))
* **528:** stamp the keri-stub tasks ([8c544b0](https://github.com/lambdasistemi/singular/commit/8c544b005c93765bd01614fed7e6fd9e72998d50))
* describe the closed switch in the help, the settings table and the run page ([#654](https://github.com/lambdasistemi/singular/issues/654)) ([e5be49b](https://github.com/lambdasistemi/singular/commit/e5be49b93401a74fffdefcd3a969e671a33d32eb))
* name the closed-update part and mutant in the negative host page ([#661](https://github.com/lambdasistemi/singular/issues/661)) ([1f0cb86](https://github.com/lambdasistemi/singular/commit/1f0cb869f5b19abf70b2c7b0dff33c3844a29dcb))
* narrate the wallet vault section of the node page ([b6d2f9e](https://github.com/lambdasistemi/singular/commit/b6d2f9e0c8573357f223cf5cad6d6cc25ae95a82))
* **negative-host:** say that every pair has a mutant ([c9e5bad](https://github.com/lambdasistemi/singular/commit/c9e5badc4b982e6301b5ff63c5ffa48fcb2351de))
* **negative-host:** the page that shows what the chain refuses ([d555aea](https://github.com/lambdasistemi/singular/commit/d555aeae735255fbfc3ee7f3f8122ad29710b281))
* **spec:** check off the tasks of the closed mode ([#654](https://github.com/lambdasistemi/singular/issues/654)) ([0fbb0ae](https://github.com/lambdasistemi/singular/commit/0fbb0aeff4c24496faf970d217fe81848d7ae596))
* **spec:** mandate for the negative host refusing a closed-datum update ([#661](https://github.com/lambdasistemi/singular/issues/661)) ([816f0aa](https://github.com/lambdasistemi/singular/commit/816f0aa3589e847bcd7acf1ea0b2d330de8055ac))
* **spec:** name the effect-site records and the refusal conditions of the closed mode ([#654](https://github.com/lambdasistemi/singular/issues/654)) ([0301e46](https://github.com/lambdasistemi/singular/commit/0301e460bd07a2663b34befa8768ea56c12311da))
* **spec:** specify the closed mode of the open-datum executable ([#654](https://github.com/lambdasistemi/singular/issues/654)) ([d643908](https://github.com/lambdasistemi/singular/commit/d643908028a6b03852f0d2e79a79070323c22ad2))
* **spec:** specify the closed-datum entry point ([#651](https://github.com/lambdasistemi/singular/issues/651)) ([31a0ece](https://github.com/lambdasistemi/singular/commit/31a0ecef80f3b3bbd288999eb0250c5ab3bf230c))
* **spec:** specify the closed-datum journey from the release archive ([#660](https://github.com/lambdasistemi/singular/issues/660)) ([8d11ce1](https://github.com/lambdasistemi/singular/commit/8d11ce1b116be8a49e125b44cec106a03c92fb97))
* **specs:** plan signing a bundle of unsigned transactions from the vault ([#639](https://github.com/lambdasistemi/singular/issues/639)) ([95ce4e0](https://github.com/lambdasistemi/singular/commit/95ce4e087c6ac7a58e09213ea4f74bd0ff805387))
* **specs:** plan the fold's window admission and the within-batch rule ([#519](https://github.com/lambdasistemi/singular/issues/519)) ([bc69f3b](https://github.com/lambdasistemi/singular/commit/bc69f3bed960a6c4e5679fd46ad723e0b0bb5530))
* **specs:** plan wallet creation into an encrypted vault ([#638](https://github.com/lambdasistemi/singular/issues/638)) ([b97ddd0](https://github.com/lambdasistemi/singular/commit/b97ddd07f048dc667972f9c0355cf2f757035386))


### Automation

* **518:** an interrupted two-request fold reconciles both keys ([c85852d](https://github.com/lambdasistemi/singular/commit/c85852d53e1d7d73c31991fb8c07b0eff18ad579))
* allow the reviewed detachedWitness export in the signing control ([ce90a80](https://github.com/lambdasistemi/singular/commit/ce90a807376ed448e317e8c9647c5ce23b324388))
* assert on the planted wallet vault defects and quote the command name ([b10d557](https://github.com/lambdasistemi/singular/commit/b10d557ac85c17bea0ff8d0b3e43ea93453b2539))
* cancel superseded runs on main too ([2a8ec38](https://github.com/lambdasistemi/singular/commit/2a8ec380431b85f7aaec1e7a1c72465454ca130e))
* cancel superseded runs on main too ([9b42b81](https://github.com/lambdasistemi/singular/commit/9b42b813e5ffeb7c03d32378b0d5f96ba20e8f38))
* **conformance:** compare the register-active-key requests without their booking time ([7a2053f](https://github.com/lambdasistemi/singular/commit/7a2053fb5a749352d4f16062afac6fe81da62147))
* **demo1:** run the closed-datum journey from the release archive ([#660](https://github.com/lambdasistemi/singular/issues/660)) ([f6166f2](https://github.com/lambdasistemi/singular/commit/f6166f2a245eb817657acdd754a28f78332276ca))

## [0.10.1](https://github.com/lambdasistemi/singular/compare/v0.10.0...v0.10.1) (2026-10-11)


### Fixes

* journal rollback through an owned inspect and count every adoption ([ce1dd84](https://github.com/lambdasistemi/singular/commit/ce1dd846431b19b895fd6ff740f209b0f018c157))

## [0.10.0](https://github.com/lambdasistemi/singular/compare/v0.9.0...v0.10.0) (2026-10-11)


### Features

* **381:** control a faulted replay to RootDoesNotChain through the actor command ([7702511](https://github.com/lambdasistemi/singular/commit/7702511f78253e3304b8cf981c8ae94a03fa26b8))
* **381:** fold each insertion by the other actor ([f610234](https://github.com/lambdasistemi/singular/commit/f610234750edc3f1555a00ed9c0e7aeb410373f2))
* **381:** fold each termination by the other actor ([2c6cbed](https://github.com/lambdasistemi/singular/commit/2c6cbed6f870e2d53d27b7881c8e56431c0c2f92))
* **381:** fold the altered edge in the journey for the exit-zero aggregate ([d737c71](https://github.com/lambdasistemi/singular/commit/d737c717d6cbd9e34cb1a5807cdd81207f6d5fdf))
* **381:** hold the computed report to receipt removal and the size cap ([f26ede8](https://github.com/lambdasistemi/singular/commit/f26ede8e0f5fef0be3f90d7f0da5094f36bb3293))
* **381:** inspect the fold root by both actors after every fold ([440568f](https://github.com/lambdasistemi/singular/commit/440568f6f7ffbb89f569ed1d8df103f8bb1b3204))
* **381:** list harness evidence as a marked appendix after the rows ([215c539](https://github.com/lambdasistemi/singular/commit/215c5397a802813250cc559f8ee79229d56c6d93))
* **381:** reclaim the request inside its window by its owner ([58ed2de](https://github.com/lambdasistemi/singular/commit/58ed2def903f9e8c721bd426c7ec8ea70f229c93))
* **381:** refuse a withheld fold history through the actor command ([53c3f0e](https://github.com/lambdasistemi/singular/commit/53c3f0e3602bec18ecd48c446423465451d137f8))
* **381:** refuse foreign update and terminate by controller ([3f0f3c7](https://github.com/lambdasistemi/singular/commit/3f0f3c7932105faa0f5f9a082ba6a5a8e6c94f44))
* **381:** refuse the wrong owner's reclaim by name ([d138e8c](https://github.com/lambdasistemi/singular/commit/d138e8c04bc5a917979152d1c29e32023620a2cc))
* **381:** reject the expired request by the other actor ([54dddb7](https://github.com/lambdasistemi/singular/commit/54dddb7b9ff8f2e1e5313659272760785c97ca89))
* **381:** run token-only actors that insert and fold from the state token ([4d2fd54](https://github.com/lambdasistemi/singular/commit/4d2fd54f859539c95253123e1e89baa7c87aa020))
* **381:** wrap the foreign-open control with its stand-in proof ([4ed2c47](https://github.com/lambdasistemi/singular/commit/4ed2c472fb61b4baf7946e5a5590b27b98004025))
* **518:** build the fold over a chosen pending request ([c0582ea](https://github.com/lambdasistemi/singular/commit/c0582ea12696f386156de1e0064bd2c4ba7111c6))
* **518:** command-line rules for a fold that takes a selection ([a2ea682](https://github.com/lambdasistemi/singular/commit/a2ea6822f0670125df694e7f0daaa1fa489260de))
* **518:** pure fold selection judges every pending request alone ([62e843f](https://github.com/lambdasistemi/singular/commit/62e843f459cc5330be9745a3dc95b6b5f193b79f))
* **518:** read the selection's inputs from pending outputs ([67ed812](https://github.com/lambdasistemi/singular/commit/67ed8123f6f5cbddd6b244017f52fb81b0c3cf5f))
* **518:** the fold judges each pending request alone and settles the first that passes ([9d5f4c7](https://github.com/lambdasistemi/singular/commit/9d5f4c7a15fe82e1611264f22d54e914a55d1882))
* **518:** the fold takes the selection and prints the receipt lists ([11c4d60](https://github.com/lambdasistemi/singular/commit/11c4d60af912afedce3fe567b4e1dcbb244dd2f2))
* **528:** refuse bookings the key's current entry rules out, before signing ([70baaa2](https://github.com/lambdasistemi/singular/commit/70baaa268006f16b1d34117b98f9c134e4486123))
* **528:** the open datum is an executable of its own, built from its own tree ([6a4e0cb](https://github.com/lambdasistemi/singular/commit/6a4e0cb8804d0f2d77d9f050e5f377ddedccb7d9))
* **528:** the open datum's validators move to their own Aiken project ([60acd6f](https://github.com/lambdasistemi/singular/commit/60acd6f070952299a46f23d90b29ef3bf699a835))
* **528:** the Singular command line is the registry; the open datum is an executable of its own ([c674895](https://github.com/lambdasistemi/singular/commit/c67489502d3cdd8b5230d5fc8aaecbc954198bdc))
* add fixed two-edge permanent registry contract ([#505](https://github.com/lambdasistemi/singular/issues/505)) ([7accc40](https://github.com/lambdasistemi/singular/commit/7accc4080db7a5f691bd9eb53da2199db5efd2c5))
* add the registry pairs and the connected short fold to the singular-negative host ([d8bc7db](https://github.com/lambdasistemi/singular/commit/d8bc7dbceb9e34a8ee7900e36a9142f03eb155d6))
* add the singular-negative host and its first forbidden and accepting pair ([f733a04](https://github.com/lambdasistemi/singular/commit/f733a0482747d001856515214fd69886dee66456))
* add the tamper, termination and release pairs to the singular-negative host ([7d76efb](https://github.com/lambdasistemi/singular/commit/7d76efb047e29fade4543a622fdac97e04d234c9))
* carry the datum in the request and fold from the chain alone ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([9eaf50e](https://github.com/lambdasistemi/singular/commit/9eaf50eb0a80026fb68b36b12a11136b3d8cce70))
* carry the request's datum in the model and build folds from public inputs ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([31ab236](https://github.com/lambdasistemi/singular/commit/31ab236d6cf4b11238053d1910b649fe13c7ad77))
* **cli:** manage registry state for independent participants ([75f0708](https://github.com/lambdasistemi/singular/commit/75f0708f6e5e7713aeba80efdf1c3c434032dbff))
* **cli:** registry create takes the processing and retract windows ([2c4fa13](https://github.com/lambdasistemi/singular/commit/2c4fa13e7ba310fa4911dcb1ba522c917dbabcd7))
* **cli:** registry create takes the processing and retract windows ([33a01c1](https://github.com/lambdasistemi/singular/commit/33a01c1c01e7149817a58ed04f23f47a508a5054))
* **cli:** resolve managed state per network, token and wallet ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([32f7c9f](https://github.com/lambdasistemi/singular/commit/32f7c9f1d29324872b86f5d232fcfe40e1415217))
* **cli:** run every registry command on the state token ([bdbf42b](https://github.com/lambdasistemi/singular/commit/bdbf42becece6153fd6719fe6ccf9621d5147780))
* **conformance:** bind raced seed spend to winning boot ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([9a14be1](https://github.com/lambdasistemi/singular/commit/9a14be1a19201e4ac8b5cf1f5b5ec3ff3d054f58))
* **conformance:** retire the saved application selector promise ([e611e9f](https://github.com/lambdasistemi/singular/commit/e611e9f75c1c8e2e6c61fac035dec7322a88430d))
* **conformance:** run the CLI controls on the state token ([da5bbea](https://github.com/lambdasistemi/singular/commit/da5bbea5a79b48988a60946859136df7916abe88))
* **demo:** every actor names the registry by its state token ([a28e079](https://github.com/lambdasistemi/singular/commit/a28e0796dd48260415cd33efadc3048b2d24133d))
* every trie refusal names its registry, its transaction and its cause ([f2784e2](https://github.com/lambdasistemi/singular/commit/f2784e2f4e703c020e8aaedf932c00fa4bf294df))
* join a registry from its state token alone ([32b05d3](https://github.com/lambdasistemi/singular/commit/32b05d3f91afcb75165445c372353e4cf684377b))
* local ledger evaluation and validated network time (Part of [#383](https://github.com/lambdasistemi/singular/issues/383)) ([5e6cf20](https://github.com/lambdasistemi/singular/commit/5e6cf200c1461c7061b8a9cf6e01f806c8b5ca21))
* make registration and termination the single active registry law ([e3c9ab0](https://github.com/lambdasistemi/singular/commit/e3c9ab01aafa54c88539639206c6075167cededc))
* mutant validators and stable check names for the singular-negative pairs ([#358](https://github.com/lambdasistemi/singular/issues/358), part B1) ([403b480](https://github.com/lambdasistemi/singular/commit/403b480027a6c283c41dcb8e1e4bc71f72da367c))
* narrate on standard error or a file, as text or JSON lines ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([336f317](https://github.com/lambdasistemi/singular/commit/336f3171acd5159589ee9f107a441d3e1cef6ac6))
* narrate registry, request, edge and transaction events from every command ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([913b147](https://github.com/lambdasistemi/singular/commit/913b147f208f1c4f67fcbea9a622e60f28c81466))
* **negative-host:** a mutant validator runs the pair against the archive's own build ([fd2c279](https://github.com/lambdasistemi/singular/commit/fd2c2795ebfaae6193d96c0edc3a5a72128ed089))
* **negative-host:** add host apps, pair arrangement, workflow and proof ([6608fa9](https://github.com/lambdasistemi/singular/commit/6608fa952d9bc5122ee16c9a71cba8dee9642a79))
* **negative-host:** add singular-negative package on shared sources ([32f1c39](https://github.com/lambdasistemi/singular/commit/32f1c3932e41e27ac952d4e480a0e02e47a58f6c))
* **negative-host:** book an insertion for any signer and fold it ([fc4153b](https://github.com/lambdasistemi/singular/commit/fc4153bdb774280c773a282e13ea9535680d4d09))
* **negative-host:** book termination for any signer; tamper names another controller ([a2b1af6](https://github.com/lambdasistemi/singular/commit/a2b1af60626994b73ef2d902209e81393f5ed674))
* **negative-host:** fold pending requests without local evaluation ([4d39b4c](https://github.com/lambdasistemi/singular/commit/4d39b4ca169e34bc3a4f567b516f8896fbf9c3a8))
* **negative-host:** map the host sources in the file inventory ([7f31dd4](https://github.com/lambdasistemi/singular/commit/7f31dd4edd48a66399cd40708842593f77487d09))
* **negative-host:** mutants for the termination booking and the additive release rules ([7abde46](https://github.com/lambdasistemi/singular/commit/7abde462d22309e080bcc71b263074c70699dd8e))
* **negative-host:** mutants for the update signature and the escape rules ([3918c49](https://github.com/lambdasistemi/singular/commit/3918c49a55d7979e800f6477f9af7329c33f58ce))
* **negative-host:** read pending requests and deposit, label refusals at a fold ([65b7fc6](https://github.com/lambdasistemi/singular/commit/65b7fc6f60e7d99699f75c124c61f58c3a293462))
* **negative-host:** the joint mutant that lets a token continuation leave the holding ([d54f650](https://github.com/lambdasistemi/singular/commit/d54f6502c3f64d14f86e35f444ccd202ebb945f1))
* **negative-host:** the mutant for the recorded-control rule ([4882bb7](https://github.com/lambdasistemi/singular/commit/4882bb7881bdc39ed5a22865a059cb5912f29294))
* **negative-host:** the owner's taken key and the two revivals, refused at the fold ([a24a5f4](https://github.com/lambdasistemi/singular/commit/a24a5f499c0208bf9ab95021873da021bc04253a))
* **negative-host:** the short fold of a booked termination, refused, then the honest fold ([bf769e5](https://github.com/lambdasistemi/singular/commit/bf769e552a3c56e6e81d33f3da7478779ea93468))
* **negative-host:** the stranger's insertion of a taken key, refused at the fold ([70fe696](https://github.com/lambdasistemi/singular/commit/70fe696476effc02baed1738bac82583c8c9eb9b))
* **provider:** add generic local services and bounded confirmation ([890c7e1](https://github.com/lambdasistemi/singular/commit/890c7e1b5c363f8fdb684b57f462bb0515fe9f52))
* **provider:** find outputs by reference-script hash and read mint records ([8effa8f](https://github.com/lambdasistemi/singular/commit/8effa8ff4c5a84f7ffc5f58d460c6b9ad483d4d3))
* rebuild a registry's trie from its state token's history ([3700d45](https://github.com/lambdasistemi/singular/commit/3700d45012f8c54d984bd8f32496cb7c9aaa46b6))
* rebuild registry tries from public lineage, leave failed transactions out, name every refusal ([#381](https://github.com/lambdasistemi/singular/issues/381)) ([93dbe08](https://github.com/lambdasistemi/singular/commit/93dbe08740aba1e7288c3b8bce67904f4e9e3169))
* record scoped Koios facts and reject obsolete CLI settings ([fe2223e](https://github.com/lambdasistemi/singular/commit/fe2223e57a63fa3ca216c878ae5652f1e1202faf))
* registry commands read the trie from its public history ([#381](https://github.com/lambdasistemi/singular/issues/381)) ([9011ca1](https://github.com/lambdasistemi/singular/commit/9011ca179dd59a7c3970aa75b96ca5e55d195b6c))
* **registry:** find references from the provider, then the wallet ([51dbc5f](https://github.com/lambdasistemi/singular/commit/51dbc5f29035489b1ef236665ce47e336e5aa5bf))
* **registry:** prepare separate terminals before token joining ([1fae328](https://github.com/lambdasistemi/singular/commit/1fae328e20b5a8355d5166a7f5a8626774bcd409))
* replace the saved-proof clause with withheld public history ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([1a17520](https://github.com/lambdasistemi/singular/commit/1a175203b9167e02ecf3ffe64a47dea3b19635b0)), closes [#441](https://github.com/lambdasistemi/singular/issues/441)
* replay registry command tries from public history ([096b518](https://github.com/lambdasistemi/singular/commit/096b51848fb9c9b58224f333ff28e2674e5f1f0b))
* route registry commands through the Koios ledger provider ([2cafe6b](https://github.com/lambdasistemi/singular/commit/2cafe6b250b7097ea3582555c1a3e6a52756ce25))
* split cross-wallet recovery into per-case hosted matrix with portable collection ([00896d3](https://github.com/lambdasistemi/singular/commit/00896d3d315b29cf3b1df9a18850f0a80761445f))
* withhold inspect's public history through a test forwarder ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([ab24b06](https://github.com/lambdasistemi/singular/commit/ab24b064ba9800077a3b383647a71bf979a57a9e))


### Fixes

* **381:** align actor fixture with public carried datums ([04e1814](https://github.com/lambdasistemi/singular/commit/04e1814c78b1f511f15ed29c9db3dcbabc7153e6))
* **381:** answer the withheld asset page with its exact total ([9b60f5e](https://github.com/lambdasistemi/singular/commit/9b60f5e7d719b292b7793a0cdd911e74d1857460))
* **381:** bind history refusals to the refused registry and fold ([2af6f98](https://github.com/lambdasistemi/singular/commit/2af6f98bf89dcb6caf3dc4fda614ee6774d23813))
* **381:** bind refunds, records, refusals and windows to receipts ([f863d21](https://github.com/lambdasistemi/singular/commit/f863d21fa5c507a4ca1bef195b82346f5e8c0d3c))
* **381:** build the journey apps from the rebased trees ([cffaf5e](https://github.com/lambdasistemi/singular/commit/cffaf5ebbc2cbd27859abf133d79720127543fd3))
* **381:** close the teardown inventory; cleanup valid at every acquisition point ([2a222a7](https://github.com/lambdasistemi/singular/commit/2a222a77d9dd7d25993b77a23bbe2c80f29904bf))
* **381:** create the journey registry with open-datum create ([138fafe](https://github.com/lambdasistemi/singular/commit/138fafea2e72c0dae61943f5a851d4eb0ae0f0dc))
* **381:** decode indefinite-length datum bytes the chain serves ([352c1f0](https://github.com/lambdasistemi/singular/commit/352c1f077370a8bb8dbe5764e4a69fadd07d667d))
* **381:** derive the refused fold set from the journey record; map runtime failures to setup ([7364b45](https://github.com/lambdasistemi/singular/commit/7364b4548d759eac51c032b165e78de346afa653))
* **381:** drop the reject return request field that the chain never prints ([32a3283](https://github.com/lambdasistemi/singular/commit/32a3283c61e27cb61ecd583cb7d1b087e32d5051))
* **381:** identify each second release call by its command and pattern ([bbc8b21](https://github.com/lambdasistemi/singular/commit/bbc8b21a78617ff3d3a26c8f94a016eeea9b2713))
* **381:** keep every field the agreements read, proved by shards ([549f19e](https://github.com/lambdasistemi/singular/commit/549f19effcf7ce3f89fc25870681c0e11bad22a4))
* **381:** map every setup condition to status 3 and tear down on all paths ([01ee8ca](https://github.com/lambdasistemi/singular/commit/01ee8ca5448a0d01b2c49e0308592642a62c258e))
* **381:** name the datum shape when the fee row does not match ([167c51c](https://github.com/lambdasistemi/singular/commit/167c51c380207de3a237eb5cd47b22e1e4223635))
* **381:** observe the fee bound and wallet addresses neutrally ([ec812f7](https://github.com/lambdasistemi/singular/commit/ec812f7d0e74adbc673a403330940a447c327574))
* **381:** print survivor query exits; supply procps to the journey app ([ffc1633](https://github.com/lambdasistemi/singular/commit/ffc1633a0af1216b758fed9beeeed3026a89732a))
* **381:** read the fee datum in every shape the provider serves ([8a32796](https://github.com/lambdasistemi/singular/commit/8a32796433e0086ebba003bfcd14622e87655888))
* **381:** rebuild the control binary at package level over patched source ([f1abb0c](https://github.com/lambdasistemi/singular/commit/f1abb0cad5885fafbff7c3651a153714cc6621e8))
* **381:** register release steps per pattern; resolve inventory calls by import and containment ([b716772](https://github.com/lambdasistemi/singular/commit/b71677276663487bc552dacaa113555659f6a06a))
* **381:** relay Koios paging headers through the withholding forwarder ([b860d4e](https://github.com/lambdasistemi/singular/commit/b860d4ebd4e5a3ba65f960ce01a2aa139f873436))
* **381:** restore main's registry test registrations ([87d00a8](https://github.com/lambdasistemi/singular/commit/87d00a846c646f9e410c8e506fa136f5fe8b6cd7))
* **381:** run every release step and name every release failure setup ([a6a5667](https://github.com/lambdasistemi/singular/commit/a6a566782a95e95c89c0874d8877485758dfcfde))
* **381:** run insert, update, terminate and the termination fold on open-datum ([bd793ad](https://github.com/lambdasistemi/singular/commit/bd793ade77bb5e6db32670a03afc99d850f904a8))
* **381:** run release as named registries under one runner ([83dcc38](https://github.com/lambdasistemi/singular/commit/83dcc38823a3390a18e00a8cc1d1ceb01103ee4f))
* **381:** start the hosted journey at any root length with a named setup cause ([880b4cf](https://github.com/lambdasistemi/singular/commit/880b4cf989bbdd157950f2167249c90ed1f2cdc8))
* **381:** take the control executable from the rebuilt project itself ([24ff369](https://github.com/lambdasistemi/singular/commit/24ff369733c63ead0d4b83c1d9282ce8d45fa0c4))
* **381:** unwrap the cage envelope around the on-chain state datum ([da8bf77](https://github.com/lambdasistemi/singular/commit/da8bf77dcf70234d6e0295f43c4262ec11c57bea))
* **505:** align current consumer stories and artifact pins with permanent law ([f97cfbf](https://github.com/lambdasistemi/singular/commit/f97cfbf773ee0788ae2256bbc17b6d6c1b8af1e4))
* **505:** bind application lifecycle to permanent registry state ([99fa22f](https://github.com/lambdasistemi/singular/commit/99fa22f3f8fc402ff30df7ea458ddbc9bc8ab872))
* **505:** bind CLI refusal runner and document fixed validator owners ([12fb828](https://github.com/lambdasistemi/singular/commit/12fb828898cc4c03217536d30bb4dfef01dae941))
* **505:** prove application laws against the two admitted edges ([0d6e573](https://github.com/lambdasistemi/singular/commit/0d6e5736fa1351ad652c356506114508ca476442))
* **505:** retain historical evidence and reach the empty-fold control ([4616c3a](https://github.com/lambdasistemi/singular/commit/4616c3aab55769c9d9829c46c4f6f3c5eab72669))
* **528:** age the chain before the attach takes ([0269b71](https://github.com/lambdasistemi/singular/commit/0269b713c8f5d65ceac4b260117d2b00268840b6))
* **528:** hlint hints in the conformance command-line controls ([439101f](https://github.com/lambdasistemi/singular/commit/439101f8e5a9ce06c7f5fba62fdfe75adce80454))
* **528:** over-allowance expects the craft stopped over the bound ([1435fe4](https://github.com/lambdasistemi/singular/commit/1435fe49595db0766c3de2bf815b6b65b0a3006e))
* **528:** take one expects the duplicate insert refused at booking ([fe77a74](https://github.com/lambdasistemi/singular/commit/fe77a743dbf47cd8fba864d97186d518b04151f2))
* **528:** take-one artifact controls run on its crafted refusals ([4b11093](https://github.com/lambdasistemi/singular/commit/4b11093d0d75d1d3f58db74d7720c479c0bba9b4))
* **528:** the attach takes run open verbs through open-datum ([868441a](https://github.com/lambdasistemi/singular/commit/868441ac16bd0773161902343d3e5907dc285b5f))
* **528:** the format controls follow the split into applications/ ([4246a14](https://github.com/lambdasistemi/singular/commit/4246a147b17a812525a4b4f01088d01345345534))
* **528:** the over-allowance control claims nothing submitted ([04746bf](https://github.com/lambdasistemi/singular/commit/04746bfb9c0bec9a10b9ef86bfc3e121aa6ee709))
* **528:** the recovery and attach checks give the devnet its genesis directory ([68861f8](https://github.com/lambdasistemi/singular/commit/68861f81e23c86e5f6f954c8c42f86f51abf279d))
* **528:** the recovery controls expect the booking refusal text ([347ffe7](https://github.com/lambdasistemi/singular/commit/347ffe734f38fe754d67489f69fb6989149e419e))
* **539:** give conformance TMPDIR an explicit lifetime owner ([1a694c7](https://github.com/lambdasistemi/singular/commit/1a694c77310e553eebef541dd9549995d5cee141))
* **539:** keep conformance temporary ownership local ([b55053a](https://github.com/lambdasistemi/singular/commit/b55053a2aec490186e552cf6f5c339e2b503189d))
* **539:** retain cleanup failures and the original action error ([43f44fc](https://github.com/lambdasistemi/singular/commit/43f44fc291dd33f161508d2875159dd79cfe45e7))
* a journal root that is not hex is still refused as a root that does not chain ([1c28ad2](https://github.com/lambdasistemi/singular/commit/1c28ad26b37ab90f60a68b5de51850840ee549aa))
* accept only a trustworthy inspect as the missed-withholding control ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([628b7ec](https://github.com/lambdasistemi/singular/commit/628b7ec1977aa8e5ffba5081f01cd15c8dce0986))
* admit the owner-qualified upstream citation in the rename gate ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([c25233d](https://github.com/lambdasistemi/singular/commit/c25233de86e4c54f8b1292aad0dcf3375b058f49))
* agree a preview booking object with its narration ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([4eeadd7](https://github.com/lambdasistemi/singular/commit/4eeadd79745400c8a39112802231a1d2a3db3242))
* agree refusal-path requests and edges the receipt omits ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([4dde4eb](https://github.com/lambdasistemi/singular/commit/4dde4eb5ee856a3104c728b47bf3e938f7b54ef5))
* allow a refused fold or reclaim under its decided edge ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([9c096bf](https://github.com/lambdasistemi/singular/commit/9c096bfa53ed446eb7af91d58754f36844022f04))
* attribute a local evaluation refusal from the build's own session ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([0c889ed](https://github.com/lambdasistemi/singular/commit/0c889ed67b7290dcc1aa8da323e2e79dbc3e1a51))
* bound the retained evidence and quantify the part's prerequisites ([2fd2508](https://github.com/lambdasistemi/singular/commit/2fd25087c6dc0479a8d4d23a2e9f855d5590f44b))
* carry no datum as Nothing in the controls booking ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([0cef193](https://github.com/lambdasistemi/singular/commit/0cef193d15335865107b5ea005a8b3c7c51208d9))
* check retained records where the harness writes them ([297d353](https://github.com/lambdasistemi/singular/commit/297d35383c508fc7fec3524311808e909e04817a))
* check signed transaction controls at generic signing boundary ([effde4c](https://github.com/lambdasistemi/singular/commit/effde4cafa71b19c96f772938d6e2d5e4eca66d1))
* **ci:** allow recovery fixtures time to reach their hold points ([014a7c3](https://github.com/lambdasistemi/singular/commit/014a7c3d2c29d06f9192eed906454d6eae735441))
* **ci:** allow traced journey folds room inside processing windows ([f383f54](https://github.com/lambdasistemi/singular/commit/f383f54fc1f3d363c9c9bb3942794fb95b5e2d24))
* **ci:** build the boundary controls without a host awk and the negative host against the split ([e91de2f](https://github.com/lambdasistemi/singular/commit/e91de2f1712944136b40cfb8ab47a122d6d83165))
* **ci:** follow the split in the conformance package and lint the boundary scripts ([4e0034b](https://github.com/lambdasistemi/singular/commit/4e0034b55d82373d40fa5e284bf9fe25ca116bca))
* classify generic signing export allowlist in inventory ([72725a5](https://github.com/lambdasistemi/singular/commit/72725a5a6ff991251973201e928f838ab2a93dd5))
* **cli:** check create's funding across the boot it makes ([b9dcfc5](https://github.com/lambdasistemi/singular/commit/b9dcfc500275bf18f9249cdf02c81e1ce3b33e28))
* **cli:** keep the refusal of a create over an existing registry ([94ce518](https://github.com/lambdasistemi/singular/commit/94ce518969672b5868ef8b932ca6269f9564f19a))
* **cli:** keep window flags scoped to create in help ([18e2852](https://github.com/lambdasistemi/singular/commit/18e28523e9d79f75cc9033bd200de986fe93349d))
* **cli:** list only the transactions a create submitted ([89eead6](https://github.com/lambdasistemi/singular/commit/89eead6aa533095ef22d98c4c8e0b969a5955a5a))
* **cli:** match create-race and conformance controls to renamed state refusal ([cd51926](https://github.com/lambdasistemi/singular/commit/cd51926e3ea09a86ed0b1ac68718b0d8eb619df2))
* **cli:** project cross-wallet evidence with its reconciled journal ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([46fc951](https://github.com/lambdasistemi/singular/commit/46fc95155dd98b3c516e247375b47e78cffa77b0))
* **cli:** refuse existing state before seed validation; tolerate unestablished registries ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([d42d821](https://github.com/lambdasistemi/singular/commit/d42d8215b3327ace3f26814a6a94147a3cc4b58b))
* **cli:** report an unusable provider as node-unavailable from create selection ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([c3e0b92](https://github.com/lambdasistemi/singular/commit/c3e0b925ae911fba48779f559b98a3c50908f3cc))
* **cli:** satisfy lint and bind short-window control evidence ([9b5f97a](https://github.com/lambdasistemi/singular/commit/9b5f97ac6d1eb5480cbbea1b70a7fbf774e57654))
* **cli:** scope the explicit-seed early refusal to real creates, naming its order ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([5b49a38](https://github.com/lambdasistemi/singular/commit/5b49a383840487e90cefd4a90d1694faee875550))
* close a build read that fails before it decides ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([048911d](https://github.com/lambdasistemi/singular/commit/048911dd8e2a85c9a7023e9cf4990914643e68f9))
* confirm on caller thread and preserve interruption identity ([919beb0](https://github.com/lambdasistemi/singular/commit/919beb0b034990c3707d0da35a78cfc9e6a53818))
* **conformance:** bind empty-fold guard to Active control ([e076dd9](https://github.com/lambdasistemi/singular/commit/e076dd9c518a0cbca35eca2a634707300c5fad38))
* **conformance:** give the test sessions the mint record read ([30d5e87](https://github.com/lambdasistemi/singular/commit/30d5e87a374640fa962bf99b7906d3d303a15c70))
* **conformance:** judge a retired promise apart from the live ones ([692887f](https://github.com/lambdasistemi/singular/commit/692887fa2d182505d53d8c890b9f27061e791363))
* **conformance:** reconcile actor partition on harness inspects ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([faa5118](https://github.com/lambdasistemi/singular/commit/faa5118b4b8d8047160b716e45d12bf9eb62a25c))
* **conformance:** widen the refusal controls' registry window to 120 s ([5fb1d75](https://github.com/lambdasistemi/singular/commit/5fb1d75448fd18b461715eb63bc1c9df988effc7))
* **conformance:** widen the refusal controls' registry window to 120 s ([#534](https://github.com/lambdasistemi/singular/issues/534)) ([a3552be](https://github.com/lambdasistemi/singular/commit/a3552beca00e5a1c57f55a1d803c1aa8e2a1bfc3))
* **demo1:** prepare reclaim before its deadline wait ([36c4e49](https://github.com/lambdasistemi/singular/commit/36c4e498f723f42b3eec511d04f715689095fd65))
* **demo1:** regenerate narration clips and restore 30s reclaim window ([6db3e22](https://github.com/lambdasistemi/singular/commit/6db3e22ecff4f4c3cc5d191af8ebced584833430))
* fold controls rebuild their trie from public history ([f5a6b5a](https://github.com/lambdasistemi/singular/commit/f5a6b5a0a61d09a55b2983cee2178b6938fbf75c)), closes [#438](https://github.com/lambdasistemi/singular/issues/438)
* keep every tracing setup inside the command containment ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([6026ea9](https://github.com/lambdasistemi/singular/commit/6026ea9195faf41fcdcb035428345d122c114244))
* keep tracing setup from changing a command, closed stderr included ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([31f2251](https://github.com/lambdasistemi/singular/commit/31f22511a2327c02834ebb93d180f6d5507f1009))
* keep tracing total for every command ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([bc6d361](https://github.com/lambdasistemi/singular/commit/bc6d3610214acb15ba1a8a09b2a6894408fae825))
* **koios:** require signed transactions for submission ([e9e9119](https://github.com/lambdasistemi/singular/commit/e9e91191ae93df5d2719d147c18d4a61c2c89a28))
* leave a transaction that failed its scripts out of the replay's lineage ([818b6b7](https://github.com/lambdasistemi/singular/commit/818b6b7e8278388a7c0cfda0f4d8eadbf3787cf5))
* make cross-wallet recovery independently runnable ([47a0930](https://github.com/lambdasistemi/singular/commit/47a093081d4e139917224b7c997dae56103a0179))
* name the submission event's transaction id so the node confinement check does not read it as the raw submitter ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([69abb31](https://github.com/lambdasistemi/singular/commit/69abb311b87ed74e981edce34acc38bdeef9246d))
* name the transaction behind invalid journal records ([56dfcf0](https://github.com/lambdasistemi/singular/commit/56dfcf0cf129cbb88f82ba75751b7d3d23e199dc))
* narrate each read-back inside the transaction it observes ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([8781bc3](https://github.com/lambdasistemi/singular/commit/8781bc34597eef89b597c2d41627e3f778898ba8))
* narrate each transaction inside the edge its build decides ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([ac9db56](https://github.com/lambdasistemi/singular/commit/ac9db567d86462282de009bbda3c2ab6ad065111))
* **negative-host:** the mutants follow the application validators to their own project ([f5fcba7](https://github.com/lambdasistemi/singular/commit/f5fcba79bf836e0e5ae444cc334773e2e14c2225))
* pin the restated open-datum statements in the CLI controls ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([68ab434](https://github.com/lambdasistemi/singular/commit/68ab434a9c8cd1c0a7982348fb1869d4479a2234))
* prepare Demo 1 reclaim before waiting ([3361e80](https://github.com/lambdasistemi/singular/commit/3361e80ed9ea934f596b33ac65a4f37902961773))
* preserve session evidence for local-key create previews ([3f3770b](https://github.com/lambdasistemi/singular/commit/3f3770b9e2d80e56acd953fefd891e345685c0c1))
* preserve the fold builder's refusal names ([d3f274d](https://github.com/lambdasistemi/singular/commit/d3f274db57498dd1bf5766346a390dfa2c94c42e))
* refuse a delivery no carrier reaches whatever the deposit ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([bb9c21f](https://github.com/lambdasistemi/singular/commit/bb9c21fa9f09eafb0cf8b69ee2ab3cd010762713))
* **registry:** refuse retractions ahead of the acquired view ([c2b4413](https://github.com/lambdasistemi/singular/commit/c2b441338c6fa9ab31ae27f92c0a57c6c39f1883))
* **registry:** reject lower bound from the view tip ([9a95502](https://github.com/lambdasistemi/singular/commit/9a95502d81319035dc4bb5b87ba97e699e979c0d))
* **registry:** reject lower bound from the view tip ([877a04f](https://github.com/lambdasistemi/singular/commit/877a04f30a9eb86829dad9bd695e90a63aff641b))
* **registry:** take as state only an output that holds the token ([f120a30](https://github.com/lambdasistemi/singular/commit/f120a302911b8c1d9b78e22c6705732fedfebf12))
* remove demo scratch and cap recovery receipts ([464ed86](https://github.com/lambdasistemi/singular/commit/464ed8674de626470396cc871f3af85a1d489477))
* remove demo scratch and cap recovery receipts ([2c6d32b](https://github.com/lambdasistemi/singular/commit/2c6d32b0f55e6a1f7e85256990ea82f801ecdb4d))
* report every refusal once and narrate each command's read steps ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([744bc4c](https://github.com/lambdasistemi/singular/commit/744bc4c2c2ee1d5ee73cc0ededd0ed702d78bb41))
* report Koios session evidence in public create previews ([23964e6](https://github.com/lambdasistemi/singular/commit/23964e667fa278b2027d0c05169c0f5e0e9233cb))
* restore the baseline build and attribute refused read-backs ([#437](https://github.com/lambdasistemi/singular/issues/437)) ([d04b01a](https://github.com/lambdasistemi/singular/commit/d04b01a3df39b24c147002351b18b257dab74b35))
* restore the terminate receipt the rebase cut off ([746d8db](https://github.com/lambdasistemi/singular/commit/746d8db024fb5ea3ddb0edf78f23a3ca2397ba95))
* retain Koios evidence in public create previews ([#389](https://github.com/lambdasistemi/singular/issues/389)) ([99a3183](https://github.com/lambdasistemi/singular/commit/99a318398297051fdbe6f5ed9fc095276b54d3e1))
* run independent cross-wallet recovery cases with portable hosted evidence ([6efe1f1](https://github.com/lambdasistemi/singular/commit/6efe1f119a2332484e690b4c128c4bc5fd4d689b))
* **tools:** adoption-coverage clause no longer races the forge loop ([46311f4](https://github.com/lambdasistemi/singular/commit/46311f469f28815cffe86f8b03d49fbd46fc2e9c))
* **tools:** read the node log once for the adoption-coverage clause ([445fcb5](https://github.com/lambdasistemi/singular/commit/445fcb569af6697ec1971a8e947fe9207313c6c5)), closes [#404](https://github.com/lambdasistemi/singular/issues/404)
* **tools:** simplify single-member loops in signed-tx control ([2622c74](https://github.com/lambdasistemi/singular/commit/2622c749541b8d57137d6406f2ff5c43045ee635))


### Documentation

* **381:** close the pins and the onboarding join statement on main ([86f739d](https://github.com/lambdasistemi/singular/commit/86f739d06e9d2989bdfcc9b128228b4f32757e1c))
* **381:** close the touch list, the final-candidate record and the task ticks ([28eb5db](https://github.com/lambdasistemi/singular/commit/28eb5db7af6b0a93d207fcd0e7b0c74dcb82403a))
* **381:** list every file the journey touches and the surfaces it shares ([2c36b72](https://github.com/lambdasistemi/singular/commit/2c36b72b43c553a5c8b324d5a01190fbd2308cc0))
* **381:** name the second gate version and the finished docs baseline ([cec47f8](https://github.com/lambdasistemi/singular/commit/cec47f8a3e68752d66e4a0fd33a7c54b99c6d035))
* **381:** order the remaining journey work under a frozen gate ([c7f56f3](https://github.com/lambdasistemi/singular/commit/c7f56f36b363b0b024e1063fbedc8d07781e41be))
* **381:** pin the booking-refusal disposition of the refusal legs ([acce191](https://github.com/lambdasistemi/singular/commit/acce191314046cfdafbbbfab62bed3a3fc8ace34))
* **381:** point the work order at the completed commits and name the finished tasks ([a38096a](https://github.com/lambdasistemi/singular/commit/a38096aca5dc91722f1b86205cf7257021dc2b66))
* **381:** re-pin the specs on main b55053a2 ([9b4a4ed](https://github.com/lambdasistemi/singular/commit/9b4a4eda5878081e0a4bd5af8ffe11017c783ab9))
* **381:** rebind the final-candidate record on f9652eb7 ([15e0218](https://github.com/lambdasistemi/singular/commit/15e021830df14aa5e18fd5e5d6403709511a18e1))
* **381:** reconcile public fold inputs and retired indexer ([26505f0](https://github.com/lambdasistemi/singular/commit/26505f0eb00c50817d4e375182ae4646e24ac2ed))
* **381:** refresh narration for the managed-state pages ([eaf8715](https://github.com/lambdasistemi/singular/commit/eaf87153328e1bdac02a72dc523b263c6a1e475d))
* **381:** restore the October 7 Lean binding in verification history ([16be926](https://github.com/lambdasistemi/singular/commit/16be926558625571b607cb389b211882cff9d643))
* **381:** set serial completion tasks against current main ([f8899df](https://github.com/lambdasistemi/singular/commit/f8899df95b1bd5744e7828721aa74a9d48e2da25))
* **383:** record executed task progress with portable evidence ([6c41d0e](https://github.com/lambdasistemi/singular/commit/6c41d0ee962a1eb2e7113c979f9bc37fcd9aafbe))
* **383:** record the completed node-boot repair verification ([3cc798b](https://github.com/lambdasistemi/singular/commit/3cc798be4d21fce44f7fa17e7ad10b05e810ecde))
* **383:** record verified journey, tools, docs and CI task evidence ([c7c9ffe](https://github.com/lambdasistemi/singular/commit/c7c9ffe36439cf00ecb6813057df08c206d66f49))
* **437:** align four vertical delivery slices ([637da15](https://github.com/lambdasistemi/singular/commit/637da155d7ccac5424f8bcdf787ee4fc18ce10dd))
* **485:** define managed state completion and executable tasks ([bd40716](https://github.com/lambdasistemi/singular/commit/bd40716cfa90675de5d47c494c4e05ead7dcadcc))
* **505:** bind completed packaged lifecycle and disclose hosted holds ([37cc952](https://github.com/lambdasistemi/singular/commit/37cc95259af8e3aead11f0d9d6267d941239349c))
* **505:** publish the current inventory denominator in the API reference ([33b6d30](https://github.com/lambdasistemi/singular/commit/33b6d30be173180e1199e310aa496d8b497d3a7e))
* **518:** regenerate the narration of the node guide and the API reference clips ([43fcef2](https://github.com/lambdasistemi/singular/commit/43fcef269d52ae03e2f82c75236a759404708733))
* **518:** the node guide states what registry fold ships ([b31fafe](https://github.com/lambdasistemi/singular/commit/b31fafeefd3e3f66fb158280b8df1255107c771b))
* **528:** separate the applications from the registry trees ([aea6c43](https://github.com/lambdasistemi/singular/commit/aea6c4337fe86ee58f6022fe737a04f5ec88ef06))
* **528:** split the registry command line from the open datum ([8bdf6c2](https://github.com/lambdasistemi/singular/commit/8bdf6c244f4258ad966ffe172862ee0e2b5c85b7))
* **528:** stamp the open-datum executable, application on-chain tree and booking-refusal tasks ([ab0e394](https://github.com/lambdasistemi/singular/commit/ab0e394b163bd2326ad9cb9cc711d0bcae2b0749))
* **539:** bind conformance temporary ownership and checks ([bf2d5af](https://github.com/lambdasistemi/singular/commit/bf2d5af8490041293529bd9cd8ff435188836b0f))
* **539:** retain bounded planning in the ticket runtime ([3721067](https://github.com/lambdasistemi/singular/commit/3721067300fa57706293a5bbd596b550406d5adc))
* align provider closure documentation and maintenance checks ([8e47cd8](https://github.com/lambdasistemi/singular/commit/8e47cd88c6b8e6827581ebb5cd6ca973350e2a48))
* **audio:** narrate API and ownership updates ([2f4fdbc](https://github.com/lambdasistemi/singular/commit/2f4fdbc958daca9a32e1b07dc88d2b93554fa45f))
* **audio:** narrate merged service ownership ([2bca7e4](https://github.com/lambdasistemi/singular/commit/2bca7e41026ec2660a74f72d2c4c8d972ea86a18))
* **audio:** narrate the off-chain API reference ([7cb46b8](https://github.com/lambdasistemi/singular/commit/7cb46b8c9de6cd6167f26d0faebb676b9f006aa5))
* **audio:** narrate the off-chain API reference ([b6a06a2](https://github.com/lambdasistemi/singular/commit/b6a06a22730aedc06468461b94b12d8b6c7379f4))
* **audio:** narrate the pages that now describe public replay ([7197600](https://github.com/lambdasistemi/singular/commit/719760019fc2834685832ac8552318de6bea865e))
* **audio:** refresh public fold narration ([d5c7b45](https://github.com/lambdasistemi/singular/commit/d5c7b45d70be5f702e6f997e22b5be2135851f42))
* bind permanent contract pages to extracted speech ([#505](https://github.com/lambdasistemi/singular/issues/505)) ([448bf37](https://github.com/lambdasistemi/singular/commit/448bf37c61d9ec5bcc64d2c07d09df20c87ea17a))
* bind preservation recovery and evidence speech companions ([#504](https://github.com/lambdasistemi/singular/issues/504)) ([e885995](https://github.com/lambdasistemi/singular/commit/e88599545b81902e01041b7995930d23e5898da7))
* bind the independent recovery case recut ([b1d640c](https://github.com/lambdasistemi/singular/commit/b1d640cfa645d66804236e5137d24ed6a4e44745))
* **cli:** correct create ordering note and drop duplicate helper ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([c5dc52c](https://github.com/lambdasistemi/singular/commit/c5dc52c5efd7c7c6700752c202f872ba6cf51e14))
* **cli:** explain registry windows and short CI timings ([03c1316](https://github.com/lambdasistemi/singular/commit/03c131637302e7fca29041be7333718806aace7d))
* **cli:** rebind singular-node speech to managed flag table ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([9642769](https://github.com/lambdasistemi/singular/commit/96427695880be054f9e05d562ea006f234a8a4be))
* **conformance:** narrate the same-wallet double boot and archive the replaced race clause ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([8a590de](https://github.com/lambdasistemi/singular/commit/8a590de16a63c5708af4533b687f41f808d800c7))
* **conformance:** reword R299-05 race to same-wallet double boot ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([8bb3398](https://github.com/lambdasistemi/singular/commit/8bb339831739378eddc9c5deeb9612ad9b8aefde))
* constitutionalize explicit effect ownership ([#540](https://github.com/lambdasistemi/singular/issues/540)) ([273e5bb](https://github.com/lambdasistemi/singular/commit/273e5bb381030336d2231feac15a8b2bc0b61b20))
* cut the third slice and state mutants by refusing rule ([56fcce2](https://github.com/lambdasistemi/singular/commit/56fcce2dd0415afa51dd5bbb75100feffabc3f33))
* describe the settlement statements as they now read ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([b98f79d](https://github.com/lambdasistemi/singular/commit/b98f79d9a21253089a35583f7241218501121f3b))
* distinguish recorded recovery from synthetic history coverage ([54cfbe4](https://github.com/lambdasistemi/singular/commit/54cfbe43a84793a7f92ab16929e3b7d53aefc7ac))
* document the narration flags and the event stream ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([8acd4d3](https://github.com/lambdasistemi/singular/commit/8acd4d3e95cb57d69497e45151a98e0cd3146069))
* exclude every release fault-injection hook ([#540](https://github.com/lambdasistemi/singular/issues/540)) ([6fc5135](https://github.com/lambdasistemi/singular/commit/6fc51356b76587fb0104d49d8895561261b38138))
* explain filtered gates with measured test selections ([2c52be5](https://github.com/lambdasistemi/singular/commit/2c52be5dbd3b962c717dc47b2b7bf411610a5382))
* keep Koios plan lead as prose ([9666a76](https://github.com/lambdasistemi/singular/commit/9666a76b4c6518b3f2bc48015e54d6a0a300f9ed))
* list Singular.Registry.Replay in the off-chain API reference ([b94823a](https://github.com/lambdasistemi/singular/commit/b94823ac2eaf4ceba51c89f14f70aebee622f6bb))
* make preservation receipts pass inventory and site checks ([#504](https://github.com/lambdasistemi/singular/issues/504)) ([a5ab1e2](https://github.com/lambdasistemi/singular/commit/a5ab1e2a8c9af6a18fbe00addd6d1e8dcfc4e3a7))
* normalize empty preservation census fields ([#504](https://github.com/lambdasistemi/singular/issues/504)) ([6b03916](https://github.com/lambdasistemi/singular/commit/6b03916f171b194be6a2aeb5456add4362feffe1))
* **performance:** record main-based confirmation measurements ([824f045](https://github.com/lambdasistemi/singular/commit/824f045c4bb90ace7e0a57b2e80ab3dee4b79c18))
* plan public fold inputs ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([2319572](https://github.com/lambdasistemi/singular/commit/23195725ea79bb8e778cc852b2a8555e2a66a02d))
* preserve broader registry sources and candidate lineages ([#504](https://github.com/lambdasistemi/singular/issues/504)) ([4301c45](https://github.com/lambdasistemi/singular/commit/4301c45d201430fea46080999f5eb8a332a9c8a3))
* preserve broader registry sources and candidates ([#504](https://github.com/lambdasistemi/singular/issues/504)) ([7aef00b](https://github.com/lambdasistemi/singular/commit/7aef00bbb255a6aeb7161c8cc21df77527ef9c2a))
* record preservation CI diagnosis and static repair checks ([#504](https://github.com/lambdasistemi/singular/issues/504)) ([9f8f4fd](https://github.com/lambdasistemi/singular/commit/9f8f4fd100846f238021274101a07b67955ded59))
* record the two-edge and controller rulings in the [#381](https://github.com/lambdasistemi/singular/issues/381) plan ([4996508](https://github.com/lambdasistemi/singular/commit/499650899e4135035026cc144991fda9af44b3e7))
* refresh recovery plan for public-fold base ([d8aa939](https://github.com/lambdasistemi/singular/commit/d8aa939a5a7a3596d13336c974f0d625e33418fd))
* **registry:** replace saved-mirror onboarding with public replay ([be3c74e](https://github.com/lambdasistemi/singular/commit/be3c74ebf207cd660665893535f87fbbbd1ceed4))
* require retained hosted recovery evidence ([86435bc](https://github.com/lambdasistemi/singular/commit/86435bcba02ccf9c3f526a66bf2688d762b4df21))
* reset provider ticket plan to main with executable tasks ([7af361d](https://github.com/lambdasistemi/singular/commit/7af361df3d51738b3a9f18e15aff70845fe07cd6))
* retain fresh recovery verification receipts ([#504](https://github.com/lambdasistemi/singular/issues/504)) ([5d7ddb0](https://github.com/lambdasistemi/singular/commit/5d7ddb07d0c92d5389c96948555a5add3abaccb2))
* retain passing preservation documentation check receipts ([#504](https://github.com/lambdasistemi/singular/issues/504)) ([f7920a3](https://github.com/lambdasistemi/singular/commit/f7920a3b3c118905ae3457b41ecd2ac1947f048f))
* retain smoke evidence in supported plain formats ([aefd222](https://github.com/lambdasistemi/singular/commit/aefd2228df623bbd573f434be4c7f88c73f5d926))
* separate the recorded core from the synthetic supplement in the recovery suite header ([f9836f3](https://github.com/lambdasistemi/singular/commit/f9836f3347f9fee39a40235eafb22fc1638f1d4c))
* specify independent cross-wallet recovery ([693f4a5](https://github.com/lambdasistemi/singular/commit/693f4a5182f4dd7e377886de849da7274c83e8b2))
* specify offline recovery coverage and bounded CI delivery ([32fa286](https://github.com/lambdasistemi/singular/commit/32fa286f7a2ff3bd7ad1d440b285ae839a7a61b5))
* specify registry trie replay from public lineage for [#381](https://github.com/lambdasistemi/singular/issues/381) ([2fbe2cf](https://github.com/lambdasistemi/singular/commit/2fbe2cf3875dac3f8ace5c5ffecd16b01ccdf337))
* specify the singular-negative host and its pairs ([99af3f2](https://github.com/lambdasistemi/singular/commit/99af3f25e2f1a745f97a1161e18b1b7d401f2b29))
* **specs:** bind PR1 to the integrated main revision ([4561dbe](https://github.com/lambdasistemi/singular/commit/4561dbee5be125e0e1e42ffedbcee21103bff4cb))
* **specs:** bind the token-only PR1 cut to public fold inputs ([2603385](https://github.com/lambdasistemi/singular/commit/2603385390c9d7759a169a62dbc9b033b235db48))
* **specs:** builder validity audit for [#395](https://github.com/lambdasistemi/singular/issues/395) ([9fcd044](https://github.com/lambdasistemi/singular/commit/9fcd0441342779cadddb9a0a59a9562f51ff7059))
* **specs:** link [#395](https://github.com/lambdasistemi/singular/issues/395) audit findings to filed issues ([f96cf4c](https://github.com/lambdasistemi/singular/commit/f96cf4cdc3b425c502195579ddec55f6320a5f5b))
* **spec:** specify the refusal controls registry window ([#534](https://github.com/lambdasistemi/singular/issues/534)) ([1fba44e](https://github.com/lambdasistemi/singular/commit/1fba44e4c8ac2981fe151aa5ea8aefdfe8d38b90))
* **specs:** pin [#395](https://github.com/lambdasistemi/singular/issues/395) audit source links to repository revisions ([254bca7](https://github.com/lambdasistemi/singular/commit/254bca7fd07f78ba7633505d0b61331f365761db))
* **specs:** plan [#395](https://github.com/lambdasistemi/singular/issues/395) reject lower bound from the view tip ([5dbc53c](https://github.com/lambdasistemi/singular/commit/5dbc53cfee2b7cd05e0595633dc1c60f0870ae90))
* **specs:** plan [#401](https://github.com/lambdasistemi/singular/issues/401) registry windows at create ([735c300](https://github.com/lambdasistemi/singular/commit/735c3008661f225195e2206f21388b28fe484c12))
* **specs:** plan folding every settleable pending request ([#518](https://github.com/lambdasistemi/singular/issues/518)) ([67039a9](https://github.com/lambdasistemi/singular/commit/67039a9c6a0aaa7841f349c3af7970e9480fbfc7))
* **specs:** plan joining a registry from its state token ([eea993d](https://github.com/lambdasistemi/singular/commit/eea993dc37196a0e122dc8753da99cdb67fe2760))
* **specs:** plan protocol narration from typed trace events ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([165340a](https://github.com/lambdasistemi/singular/commit/165340a3523b383e59f1b4e04519c17154d08c44))
* **specs:** plan the commands slice against the published history stream ([fed1aeb](https://github.com/lambdasistemi/singular/commit/fed1aeb386c75bf58582bf04bc4bc258844cc833))
* **specs:** plan the separate-actors slice with the insertion fold pending ([c3be7be](https://github.com/lambdasistemi/singular/commit/c3be7be1c2904c5e848868fb6e770c406dcae8d3))
* **specs:** record recovery over public history and the open preimage limit ([1ccced7](https://github.com/lambdasistemi/singular/commit/1ccced7398cc7ccecbfe03a01e82593e6f029163))
* **specs:** record why failed transactions and named refusals land first ([91b97aa](https://github.com/lambdasistemi/singular/commit/91b97aaf159ff102131bdcfc0ee6d580edf2e53b))
* **specs:** resume full token-join delivery under E371 ([66afe84](https://github.com/lambdasistemi/singular/commit/66afe84fa3f72b3bebc97001314e7929bb551ddf))
* **specs:** state that json trace output is JSON Lines ([#416](https://github.com/lambdasistemi/singular/issues/416)) ([f91ccf4](https://github.com/lambdasistemi/singular/commit/f91ccf4aeccfc37a4e65398da8244ca1932cea0b))
* **spec:** stamp [#485](https://github.com/lambdasistemi/singular/issues/485) tasks T004-T010 with evidence ([#485](https://github.com/lambdasistemi/singular/issues/485)) ([90f62f0](https://github.com/lambdasistemi/singular/commit/90f62f01ef5fbb2a875c8542062f5951f7997397))
* **specs:** use source locations in [#395](https://github.com/lambdasistemi/singular/issues/395) builder audit ([fef60b4](https://github.com/lambdasistemi/singular/commit/fef60b45b8beed7af8363143a8057313295a01da))
* stamp accepted offline recovery coverage ([3779e0e](https://github.com/lambdasistemi/singular/commit/3779e0ec356eaf9c4c10fc02ce7d840ccca103ff))
* state that each pair differs from its control in one thing ([019bb30](https://github.com/lambdasistemi/singular/commit/019bb30afed0fae402dd8a72c6c58602914e0ffa))
* the mutant runner regenerates the application's own manifest, and the finished mutant tasks are stamped ([4906ce5](https://github.com/lambdasistemi/singular/commit/4906ce599ee325a0113fba3967ee4e821d1b0730))


### Automation

* **381:** run the harness status test first in the two-actor control app ([05b1996](https://github.com/lambdasistemi/singular/commit/05b1996acbed4dd7343f3c644cccbfe1e0badf79))
* **381:** run the two-actor journey and its foreign-open control hosted ([17ecd4d](https://github.com/lambdasistemi/singular/commit/17ecd4d6e386a3815bc3c42a1afa4d3336bf867b))
* **528:** run the application Aiken suite once in the registry workflow ([dae1409](https://github.com/lambdasistemi/singular/commit/dae1409b032cfef5362013190493fd936ed9c77d))
* a dry run without an example count fails the E2E lanes proof ([b533b16](https://github.com/lambdasistemi/singular/commit/b533b16c22479acde3e16f47ffb4a1afff286aac))
* compress refusal evidence across files before upload ([1140235](https://github.com/lambdasistemi/singular/commit/11402352c22ba0c9bd9bfa90bdeef67f95b52e4b))
* discover retained evidence paths once per mutation campaign ([7ae2afb](https://github.com/lambdasistemi/singular/commit/7ae2afbe9d6c8bff9557ae54ec16b2ea2ae26c77))
* dry runs in the E2E lanes proof print without colour ([4bd23ed](https://github.com/lambdasistemi/singular/commit/4bd23ed8cf0b4e766e70195cce951bd3a47ec1e9))
* group the merged-receipts env writes (shellcheck SC2129) ([560ab1c](https://github.com/lambdasistemi/singular/commit/560ab1c21a4025a5b50b5672622b152eaf0bc504))
* group the merged-receipts env writes (shellcheck SC2129) ([86c2ce1](https://github.com/lambdasistemi/singular/commit/86c2ce1f943d9f36c1a50c0f3a47818814c727d8))
* merge the conformance parts' replay indexes instead of overwriting them ([1e2e982](https://github.com/lambdasistemi/singular/commit/1e2e982137321a5d18a9d3d8c9e36c73e79b3fda))
* merge the conformance parts' replay indexes instead of overwriting them ([efa33b0](https://github.com/lambdasistemi/singular/commit/efa33b0a2c0a3cd74880f176b64721dcceb4aeaa))
* move the remaining Node 20 actions to their Node 24 majors ([563ad79](https://github.com/lambdasistemi/singular/commit/563ad795e6f4b573483bd401bb0ebc6d7cb9de56))
* move the remaining Node 20 actions to their Node 24 majors ([e7ab687](https://github.com/lambdasistemi/singular/commit/e7ab6879576e914ad091ca43608c2bb645805deb))
* **negative-host:** a job per mutant and one stable check name for the pairs and for the mutants ([1d78bfd](https://github.com/lambdasistemi/singular/commit/1d78bfdac3c85a07517d0374bc8b9cecf6bd678f))
* prove each Demo 1 attach part ran before trusting its pass ([73d4203](https://github.com/lambdasistemi/singular/commit/73d4203780c54745f1ee7203521e0ac04b6017f1))
* prove each Demo 1 attach part ran before trusting its pass ([5007449](https://github.com/lambdasistemi/singular/commit/50074497a1ba82aad55093172ab9ddb52488517e))
* prove each recovery part ran before trusting its verdict ([be68d02](https://github.com/lambdasistemi/singular/commit/be68d02c6672ec343ca4cac9d6fedd9bbcaa8c12))
* prove each recovery part ran before trusting its verdict ([527064f](https://github.com/lambdasistemi/singular/commit/527064f9023764a1f4e8b94f7b08bd62d113e63f))
* prove the E2E parts select the whole suite before running them ([967f3f5](https://github.com/lambdasistemi/singular/commit/967f3f5c214693e460d9a30f038eb87cf9de5287))
* re-add the Demo 1 archive journey and public-indexer readback ([baa5e34](https://github.com/lambdasistemi/singular/commit/baa5e34676ad29795c8f11bdce6cbd3775a8cfec))
* re-add the Demo 1 archive journey and public-indexer readback ([3c595e4](https://github.com/lambdasistemi/singular/commit/3c595e4b5734f756d102663544032ab67c9807a4))
* re-add the Demo 1 existing-registry refusals as parallel parts ([613efc1](https://github.com/lambdasistemi/singular/commit/613efc18183ccd39c380f72c49ce3974e65cbc4c))
* re-add the Demo 1 existing-registry refusals as parallel parts ([6906b49](https://github.com/lambdasistemi/singular/commit/6906b492ae5362ba4f88e331b50feb8176f77d3b))
* **registry:** move the sparse-block reject run to [#403](https://github.com/lambdasistemi/singular/issues/403) ([346807e](https://github.com/lambdasistemi/singular/commit/346807eb8e607c0d36003c028ba74779a04492be))
* **registry:** run reject on a sparse-block devnet ([6ce9a7c](https://github.com/lambdasistemi/singular/commit/6ce9a7c066b035863773bbde64c82648312eb82f))
* remove the Demo 1 jobs ([fdece44](https://github.com/lambdasistemi/singular/commit/fdece4488ed41ffff000ee3d485882b626269012))
* remove the Demo 1 jobs ([6f2f180](https://github.com/lambdasistemi/singular/commit/6f2f18052f986baaec9ec4a22cb1035c7dd80073))
* remove the ordinary CLI recovery controls job ([fc0bf2c](https://github.com/lambdasistemi/singular/commit/fc0bf2c854cdad322f83c8adcc92e7aace591225))
* remove the ordinary CLI recovery controls job ([13f6d99](https://github.com/lambdasistemi/singular/commit/13f6d9951da6f4ed8747ca0ca30f6bf49d2db3d9))
* restore the Demo 1 ordinary CLI refusal controls job ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([b41877e](https://github.com/lambdasistemi/singular/commit/b41877eeef3e44772c711dab22c3aa0f57bbd4fe))
* run only the dev-shell-unique checks in the development shell job ([235c216](https://github.com/lambdasistemi/singular/commit/235c21664f4e7932541b88212395232b99f0ac4a))
* run only the dev-shell-unique checks in the development shell job ([a871897](https://github.com/lambdasistemi/singular/commit/a87189768a03bcf617c1c251dcae88125b3ac0e4))
* run the dev-shell checks in their own hosted job ([75cc352](https://github.com/lambdasistemi/singular/commit/75cc352042d9ad234c7f568beb0abc6b8038c55b))
* run the dev-shell checks in their own hosted job ([23be0da](https://github.com/lambdasistemi/singular/commit/23be0daae5bfea822fc0367e8c3583d45db8529f))
* run the devnet E2E modules as parallel parts ([c785182](https://github.com/lambdasistemi/singular/commit/c7851829ab22066eaed8611b02bd293b4b0a41d0))
* run the E2E lanes proof as a Nix app ([d0633d5](https://github.com/lambdasistemi/singular/commit/d0633d5c30e080f8a9e02c2f3eca7759b525a042))
* run the remaining nix develop steps as nix run apps ([05454b4](https://github.com/lambdasistemi/singular/commit/05454b4c59b778a4c850da45e6ca4e807d1c2796))
* run the remaining nix develop steps as nix run apps ([a969dbd](https://github.com/lambdasistemi/singular/commit/a969dbd5eb992d1ca4a09e73d47a3377b1fd3599))
* run the two-actor journey with Bob opening Alice's file as its own job ([#419](https://github.com/lambdasistemi/singular/issues/419)) ([88b87c8](https://github.com/lambdasistemi/singular/commit/88b87c8f17fa05ee6f7b6d4d4e034376e8bad937))
* run whole-repository just lint in the Development shell build job ([62d8b99](https://github.com/lambdasistemi/singular/commit/62d8b996165570d46ff44df9cd9ad97ec887ae9b))
* shrink refusal-control evidence uploads ([1c192e9](https://github.com/lambdasistemi/singular/commit/1c192e91fb56a3c6f1fca470a81273c05109a70d))
* speed up evidence copies and stabilize recovery fixtures ([33ed4c2](https://github.com/lambdasistemi/singular/commit/33ed4c2202f1abff53a5f19665f92ac098381176))
* split Demo 1 checks into parallel jobs ([fd31b10](https://github.com/lambdasistemi/singular/commit/fd31b10b2fa196a511f36f4da4b5db0442b28cf5)), closes [#409](https://github.com/lambdasistemi/singular/issues/409)
* split the Demo 1 job into parallel jobs ([58e2821](https://github.com/lambdasistemi/singular/commit/58e2821b61ddad3524b468bb25cb0b23f88e107b))
* split the recovery controls and the conformance devnet job into parallel jobs ([544eba6](https://github.com/lambdasistemi/singular/commit/544eba6b4ccc4c0b35ef373ebb6a23269d41d00d))
* split the recovery controls and the conformance devnet job into parallel jobs ([4890021](https://github.com/lambdasistemi/singular/commit/4890021034a6b035251bf88b689fda25ae56a487))
* stop merged pull requests from cancelling main's runs ([f329155](https://github.com/lambdasistemi/singular/commit/f329155fe2b6d806d8af415aae9a47b0ac9274db))
* stop merged pull requests from cancelling main's runs ([0a28818](https://github.com/lambdasistemi/singular/commit/0a28818786fdd4fc9472669dec2a451eb2a6a529))
* tag the devnet E2E modules by lane and run the lanes as proven parallel parts ([25c79a0](https://github.com/lambdasistemi/singular/commit/25c79a018c5526f0f08cce8074cc5d86013811d8))
* the development shell job only builds the shell ([e609573](https://github.com/lambdasistemi/singular/commit/e609573a614ad4e6f7dff8c086d177ef55121e7c))
* the development shell job only builds the shell ([eb15086](https://github.com/lambdasistemi/singular/commit/eb150863a1a8ca8c7b9844d970ca9f55137ae940))
* the E2E lanes proof fails loudly when a dry run itself fails ([30bab77](https://github.com/lambdasistemi/singular/commit/30bab77161f3fb575ec753bf8e4b0e0a7b088574))
* the no-devnet conformance job runs only the unit tests ([d7cf00a](https://github.com/lambdasistemi/singular/commit/d7cf00a343ea855c554e6da7da98afaf28cb446c))
* the no-devnet conformance job runs only the unit tests ([ee46414](https://github.com/lambdasistemi/singular/commit/ee46414ac3a4b082a919be268c07d4e1c0c6d91d))

## [0.9.0](https://github.com/lambdasistemi/singular/compare/v0.8.0...v0.9.0) (2026-10-02)


### Features

* deliver the preprod demonstration of one registry and one key ([#300](https://github.com/lambdasistemi/singular/issues/300)) ([a08062d](https://github.com/lambdasistemi/singular/commit/a08062d0c02114064511aeeaa11fcecb7422c2c6))


### Fixes

* print and document [#300](https://github.com/lambdasistemi/singular/issues/300)'s spending and preview flags where [#326](https://github.com/lambdasistemi/singular/issues/326)'s flags check reads them ([20fede1](https://github.com/lambdasistemi/singular/commit/20fede19e8450a51882a0374cf0706e1952c755b))

## [0.8.0](https://github.com/lambdasistemi/singular/compare/v0.7.0...v0.8.0) (2026-10-02)


### Features

* add the protected open-datum validator and envelope codec ([382aece](https://github.com/lambdasistemi/singular/commit/382aece6ef0788e70d0361daf336f90747404a8d))
* add the protected open-datum validator and envelope codec ([#316](https://github.com/lambdasistemi/singular/issues/316)) ([17df0cf](https://github.com/lambdasistemi/singular/commit/17df0cf3e4750a65b3f52418dbc26975967836d1))
* admit a retraction in the model driver before it is paid ([03fd9e0](https://github.com/lambdasistemi/singular/commit/03fd9e0ec4777a39f40362a8025c48066b0cb597))
* build open-datum bookings, payload updates and protected releases ([adac455](https://github.com/lambdasistemi/singular/commit/adac4551b2bb8698854f21050d1b937a86998d93))
* build open-datum bookings, updates and protected releases ([#317](https://github.com/lambdasistemi/singular/issues/317)) ([24ecba3](https://github.com/lambdasistemi/singular/commit/24ecba3f02840424c65b68bf391fccb61b43ea2f))
* carry every exit's payments in the model's observations ([24de43a](https://github.com/lambdasistemi/singular/commit/24de43a0cee336ddba0c195fb6a05cdda7f6aad7))
* **conformance:** build the conformance story language as operational programs ([aa8ff93](https://github.com/lambdasistemi/singular/commit/aa8ff9391728a136d56528bd57279bef30c427b2))
* **conformance:** read the conformance suite as Lean theorem, clause and example ([08f779c](https://github.com/lambdasistemi/singular/commit/08f779c74fd4f5c39ac637612f05111aea9ab04c))
* cover the foreign-asset update and the shared-controller and mixed settlement refusals live ([2da604e](https://github.com/lambdasistemi/singular/commit/2da604e8e5b294be1b126a6a5e1773a85821c0f4))
* indexer views at one chain point ([#324](https://github.com/lambdasistemi/singular/issues/324)) ([5f6550a](https://github.com/lambdasistemi/singular/commit/5f6550a0eda509f56ea5260bebd024e7c6f3afd0))
* indexer-backed coherent reads through the acquired interface ([a3730d0](https://github.com/lambdasistemi/singular/commit/a3730d0d4d845e02fd893ddc61ae105da7a3037b))
* judge the application's booking boundary and the terminating fold's settlement from receipts ([bddf2d2](https://github.com/lambdasistemi/singular/commit/bddf2d2e4ba4bdbd66cae62739a0dff0bf349469))
* judge the CLI's lifecycle and the application's update and release boundary from receipts ([8f48baa](https://github.com/lambdasistemi/singular/commit/8f48baa2b35819c406ebe8919b877f5c62f1a784))
* judge the registry's refusal of duplicate and resurrected insertions from receipts ([2d8af1e](https://github.com/lambdasistemi/singular/commit/2d8af1eba673c6eb49ffb1d2dd680e2cb0866f9a))
* keep a chosen boot seed unspent while reference scripts are published ([#315](https://github.com/lambdasistemi/singular/issues/315)) ([c153238](https://github.com/lambdasistemi/singular/commit/c15323856b58d8723b3dd6e0ef9d1bd167464637))
* **lean:** bind the insert-absent custody transaction ([d92f35b](https://github.com/lambdasistemi/singular/commit/d92f35bf722120369c386ce09e6c7a40d321182f))
* **lean:** prove and execute the insert-absent custody transaction ([3f247d1](https://github.com/lambdasistemi/singular/commit/3f247d138bbf4ed86d191902964d006946ccced8))
* make the fold's required signers an observation with an obligation ([edba595](https://github.com/lambdasistemi/singular/commit/edba5957122f9da52775dd0c178c49124b5b651d))
* make the model driver's operations the exits ([6e4577d](https://github.com/lambdasistemi/singular/commit/6e4577d34c571507a47ca3bc7f95e99f6b71c39d))
* model the protected open-datum application [#310](https://github.com/lambdasistemi/singular/issues/310) ([#312](https://github.com/lambdasistemi/singular/issues/312)) ([de34300](https://github.com/lambdasistemi/singular/commit/de34300540223ccedf1ca85216b131fd09a148b4))
* place every reject in a window and publish early rejection as reject-inside-processing-and-retraction-windows ([fb63107](https://github.com/lambdasistemi/singular/commit/fb6310780b4fe20bd03db4a34e8a395ded152d43))
* port the singular registry command support onto current main ([40e75ab](https://github.com/lambdasistemi/singular/commit/40e75ab2e9653e77df1e6fc765d8204f9f4f8836))
* prove that no fold requires a signer ([c75c52c](https://github.com/lambdasistemi/singular/commit/c75c52ce5a1693cc4813a60d2da1f19a2939d907))
* prove where every exit's deposit goes ([6c6ec77](https://github.com/lambdasistemi/singular/commit/6c6ec774c3711c68d07c0cf5617925c3f05dec93))
* read the fold's required signers from the submitted transaction ([52b413a](https://github.com/lambdasistemi/singular/commit/52b413af1ec858995708892a83855629d462e130))
* recover CLI state after uncertain submission and rollback ([6bcc1d1](https://github.com/lambdasistemi/singular/commit/6bcc1d10360cd42d8d3aafa9ea552b41f5e82dc3))
* render the conformance evidence page from receipts ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([ff66ed4](https://github.com/lambdasistemi/singular/commit/ff66ed44e4b83cfecbc66637c78d77bdb46e6a62))
* report reject-before-deadline-consumer-requirement as an unmet consumer requirement kept by ruling ([c389c90](https://github.com/lambdasistemi/singular/commit/c389c90024ebdc4febc704487fbf2f6590ac4f27))
* run the protected open-datum lifecycle through the ordinary CLI ([3f04e50](https://github.com/lambdasistemi/singular/commit/3f04e50d293b80360a3234ebf3114abc8172d851))
* run the singular registry commands through the production builders ([a0bb1ba](https://github.com/lambdasistemi/singular/commit/a0bb1ba23cd09c124dbe96cc559b640234773a4c))
* select the indexer backend at singular startup ([#324](https://github.com/lambdasistemi/singular/issues/324)) ([85da504](https://github.com/lambdasistemi/singular/commit/85da504773d5f899fba37e686d6ee65ff5609c9f))
* ship the ordinary CLI's run page, DEMO1, in the on-chain archive and require it ([6b163ef](https://github.com/lambdasistemi/singular/commit/6b163ef4ac0dd7e076972a8c11f8faede1f91d5a))
* state and compare retraction admission ([80eba16](https://github.com/lambdasistemi/singular/commit/80eba16049be11d90564db5d8a285ace695b33a8))
* state every exit's obligations in the model ([6cc928d](https://github.com/lambdasistemi/singular/commit/6cc928d9be989174769891efd3c9028b8ad04623))
* state which pending requests their owner can retract, and when ([5a6e307](https://github.com/lambdasistemi/singular/commit/5a6e307c1caf1b4cdd6b2fae082d4b0c33c338f4))
* tell the CLI's process cases as client obligations bound to its specification's rows ([3c1f001](https://github.com/lambdasistemi/singular/commit/3c1f0016d98dce8706c41cfbe2392770fc857de8))
* the next command journals a rolled-back inclusion and an excluded transaction ([#325](https://github.com/lambdasistemi/singular/issues/325)) ([97a1cf4](https://github.com/lambdasistemi/singular/commit/97a1cf47abaeef87272047cba1007b66aa5d7ab5))
* the next ordinary command reconciles an interrupted local commit ([#325](https://github.com/lambdasistemi/singular/issues/325)) ([1d22a69](https://github.com/lambdasistemi/singular/commit/1d22a698d1b620008cb6f8e79d4454061027e938))
* the on-chain release states the model revision the conformance evidence reads ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([b414dc1](https://github.com/lambdasistemi/singular/commit/b414dc14d47af03726a2105f1daa4bc45cf9bcbc))
* verify-release checks a published release from its downloaded bytes ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([5a8a108](https://github.com/lambdasistemi/singular/commit/5a8a1085a39a22af96e4e2a657652c79d362654f))
* verify-release checks the released command's test-harness hooks stay inert ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([1bcb018](https://github.com/lambdasistemi/singular/commit/1bcb018ff79ea78865ccacb98297542bd450921e))


### Fixes

* a closed confirmation window is a wait failure; bound the window reads [#281](https://github.com/lambdasistemi/singular/issues/281) ([c58dd00](https://github.com/lambdasistemi/singular/commit/c58dd00143aed4e89334594f9e94b4180df3598a))
* a Terminal read books with nothing under the application ([a68c8bf](https://github.com/lambdasistemi/singular/commit/a68c8bf2ddc55a6a0f45512bdf3ed7332fd087af))
* a wait failure's elapsed time is measured from the start of the call [#281](https://github.com/lambdasistemi/singular/issues/281) ([8d31827](https://github.com/lambdasistemi/singular/commit/8d31827e13e4f14e4ddbc9e2e24016b35dccac67))
* admit a refusal only on its retained body and rejection, read back and attributed from their bytes ([24378ec](https://github.com/lambdasistemi/singular/commit/24378ec7797bb360122b260da8d39c6fe9a7855d))
* admit a reject in every window at both purposes ([db9354b](https://github.com/lambdasistemi/singular/commit/db9354bd8e156e141ef4eaedbcafd84f7015d32e))
* admit an ordinary command from the journal span it gained, not from its receipt's own read-backs ([e23a9c5](https://github.com/lambdasistemi/singular/commit/e23a9c58e373631359667c663363879133ff2480))
* admit an ordinary command's claims only on the bodies its journal kept ([ce5d4cf](https://github.com/lambdasistemi/singular/commit/ce5d4cf24103d5a4302db86a9c17c478ca7b80c1))
* allow a folder to reject a pending request before the retraction deadline ([95eb279](https://github.com/lambdasistemi/singular/commit/95eb2793b3cda30d36ec43e5db21a06bd5689c49))
* authenticate a key's leaf by the candidate that reproduces the chain's root ([e950dad](https://github.com/lambdasistemi/singular/commit/e950dadeafb24204094ac3f14e91b636cee0e13a))
* bind a reference create read back, pay the controller short of its obligation, and meet an added asset's minimum ([d568c14](https://github.com/lambdasistemi/singular/commit/d568c1479ccbc7c25f417b97c64b806f6df42ae5))
* bind the CLI's recovery, holdings and fold to exactly what each step names ([6f46c26](https://github.com/lambdasistemi/singular/commit/6f46c26b4d3ddeb3a0a3aadcb757fbc45c5c2605))
* book a Terminal read through the library approval decision ([be6a1e5](https://github.com/lambdasistemi/singular/commit/be6a1e525c124a18f46029626c47cec615ff3589))
* bound every wait on a submitted transaction [#281](https://github.com/lambdasistemi/singular/issues/281) ([e6a6f80](https://github.com/lambdasistemi/singular/commit/e6a6f8050d0b00ef86f270556825beba6880bc02))
* bound submission and confirmation waits [#281](https://github.com/lambdasistemi/singular/issues/281) ([0ce4569](https://github.com/lambdasistemi/singular/commit/0ce4569941280c32b43ae9a17cb862f82dc9ff45))
* build live retractions the ledger accepts ([3bf245d](https://github.com/lambdasistemi/singular/commit/3bf245d26ddbf4ab09c6b5556d2659862452b5bb))
* build the conformance runner and list the builders in the API reference ([848e22b](https://github.com/lambdasistemi/singular/commit/848e22b6688ea3eaf7b71e0ea3a31961ffd8e3b0))
* check the archive page's seven numbered commands in position, with omission controls ([8d9d595](https://github.com/lambdasistemi/singular/commit/8d9d595134986d52439156496d6ed84d99ae9768))
* **conformance:** preserve nested programs in rendered stories ([0376260](https://github.com/lambdasistemi/singular/commit/03762606943c5e829184de4554ad7c712c89b98f))
* **coverage:** regenerate the insert-absent record population ([cf8f0d4](https://github.com/lambdasistemi/singular/commit/cf8f0d44880a5f774af1dc493302aec1aa2c595e))
* declare the journey's flock, pgrep and pkill in the demo1-cli-check app ([17436ba](https://github.com/lambdasistemi/singular/commit/17436ba68087bdde7274b83c3546692050bff9f9))
* declare what a live fold measures and say why the node refused it ([139abca](https://github.com/lambdasistemi/singular/commit/139abca0842daacc5be7ccda210615d4d6836bbf))
* declare what a live fold measures and say why the node refused it ([a2b0a0a](https://github.com/lambdasistemi/singular/commit/a2b0a0a797fa4046693adec10df6ef832301b417))
* deleteActive consumes the active witness it burns ([#236](https://github.com/lambdasistemi/singular/issues/236)) ([8c638c3](https://github.com/lambdasistemi/singular/commit/8c638c35058c2d28b1dc7d580568f396b963522a))
* derive absent custody identity from its sole asset ([e0a682f](https://github.com/lambdasistemi/singular/commit/e0a682f6656656798620f8b07682aa001a89f067))
* describe only outputs that exist and observe their datum forms [#304](https://github.com/lambdasistemi/singular/issues/304) [#288](https://github.com/lambdasistemi/singular/issues/288) ([#313](https://github.com/lambdasistemi/singular/issues/313)) ([a077031](https://github.com/lambdasistemi/singular/commit/a0770318f5037e79e815e7831cfa539213f2853e))
* every transaction the conformance harness assembles reads one view ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([45776d5](https://github.com/lambdasistemi/singular/commit/45776d56b33ca498c11ac6a4d93e25f239614b22))
* fold the short-payment control and its accepting pair from a wallet other than the controller ([bd0a568](https://github.com/lambdasistemi/singular/commit/bd0a568a4b9b4068e6ea27a0d239457e32feb28e))
* format and document the wait owner [#281](https://github.com/lambdasistemi/singular/issues/281) ([f059821](https://github.com/lambdasistemi/singular/commit/f0598213735939ddc740384707ddb5e1051b97e5))
* found every refusal claim on its reached premise and credit only phase-2 script failures ([5951bec](https://github.com/lambdasistemi/singular/commit/5951becdfab44d2b1590877e6c0ac9afdb9b8f0a))
* give a placed reject an upper bound that outlasts its build ([de6ed5e](https://github.com/lambdasistemi/singular/commit/de6ed5e356423ce652997dee55d93be670ccb7dc))
* give the exit controls their own conformance row ([73594ba](https://github.com/lambdasistemi/singular/commit/73594ba4f624fe53922c6850d4e2bc581fb6c14b))
* hold the journey's writer lock by its own pid, and format the demo scripts ([64167cc](https://github.com/lambdasistemi/singular/commit/64167ccd1499f52751be4550c525802757719c52))
* keep a fold's fallback validity bound inside the node's horizon by rounding down ([ab3d371](https://github.com/lambdasistemi/singular/commit/ab3d371260968af047a89d483616844e2a279798))
* let a cancellation escape a fold's slot conversion instead of taking a fallback ([ec78e4c](https://github.com/lambdasistemi/singular/commit/ec78e4c33ca3f170ba615d529c5613897ecff60e))
* name a failed premise's cause in every clause it leaves uncovered ([58cbe7f](https://github.com/lambdasistemi/singular/commit/58cbe7f9d35d7a2479e139737fef241a15c81f56))
* **naming:** recognise the current registry state validator ([72d682d](https://github.com/lambdasistemi/singular/commit/72d682d7ac1d74952d8314d27b2e0a656badd0ae))
* **naming:** recognise the current registry state validator ([861034b](https://github.com/lambdasistemi/singular/commit/861034b0228ddd13effe24397f07ff9f64e0f3f0))
* prove the premise's leaf from committed tree nodes against the chain's root ([51738a2](https://github.com/lambdasistemi/singular/commit/51738a275651424b26721df64beb6c86a9103d24))
* race two creates on distinct live seeds and require the late one to be refused RegistryExists ([f61d1af](https://github.com/lambdasistemi/singular/commit/f61d1af70cbe68c6ade717a00271bccf81c7d59b))
* read an authenticated leaf as the trie stores it, by its BLAKE2b-256 digest ([56bed62](https://github.com/lambdasistemi/singular/commit/56bed62e868b9437c939c0155ef2a49791d01dea))
* recheck create under its lock, keep an interrupted create inspectable, bound every confirmation ([c61910b](https://github.com/lambdasistemi/singular/commit/c61910b59e853939a734adbb2e472311d6539d96))
* record reject-before-deadline-consumer-requirement's accepted early reject as held ([e9102fb](https://github.com/lambdasistemi/singular/commit/e9102fba748ece24119a2396df37d047b8caba29))
* refresh witness state identity ([d4978f9](https://github.com/lambdasistemi/singular/commit/d4978f979f2ae0d8505dfb9ae7e0832b8d6f7460))
* refuse a node call from inside a view and end calls on a lost connection ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([3a1e8d7](https://github.com/lambdasistemi/singular/commit/3a1e8d7000dabf116b10c1ffb9be2131bfe0caa0))
* refuse a retraction outside phase 2 by name instead of crashing ([a17c320](https://github.com/lambdasistemi/singular/commit/a17c3209eb6927cb76c37ff9dffcbd5d9eae0f0c))
* refuse to start actionlint when a run: script exceeds the pipe buffer ([579779a](https://github.com/lambdasistemi/singular/commit/579779abd5290d62cbd6f20082e6d81ee80d523b))
* refuse to start actionlint when a run: script exceeds the pipe buffer ([e9d1662](https://github.com/lambdasistemi/singular/commit/e9d16622c9b3fdbf074f9aaafcea17eab4d1b23e)), closes [#248](https://github.com/lambdasistemi/singular/issues/248)
* reject every pending request without a deadline-bound validity ([6b22215](https://github.com/lambdasistemi/singular/commit/6b222159eceea4084493a3e857a85f59cafef8b1))
* remove a deleted key from the model trie ([88957e4](https://github.com/lambdasistemi/singular/commit/88957e41876911a993c5d9a338f8ab006c9f6843))
* replace the mirror and state.json whole or not at all ([#325](https://github.com/lambdasistemi/singular/issues/325)) ([51fe1e6](https://github.com/lambdasistemi/singular/commit/51fe1e6a53f0079fe82b93608fc2dd2c923c2474))
* report a fold that cannot follow its confirmed booking as partial, naming the pending request ([4ac3a10](https://github.com/lambdasistemi/singular/commit/4ac3a10173e1989d2023f08bc9875a4668adabcf))
* report out-of-window retraction refusals ([ba194e2](https://github.com/lambdasistemi/singular/commit/ba194e2730c92387d8a48f85daf40a73072fc843))
* return everything a retracted request holds to its owner ([f513e15](https://github.com/lambdasistemi/singular/commit/f513e1559578038e28ba286ea599584223991891))
* return everything a retracted request holds to its owner ([4d7f1b1](https://github.com/lambdasistemi/singular/commit/4d7f1b1649bddf7797615e71f4e2e95f71e0cdf9))
* return the deposit of every non-delivering fold, settled once per payee ([6e0a964](https://github.com/lambdasistemi/singular/commit/6e0a9649ab9b0bfbd05fcb645117536cbeebb08a))
* return the deposit of every non-delivering fold, settled once per payee ([59b6cfd](https://github.com/lambdasistemi/singular/commit/59b6cfd1daa4d1214d4477187af73b9df38fbf6d))
* share one node session across backend actions and select the controller's settlement and a token output correctly ([6c229f3](https://github.com/lambdasistemi/singular/commit/6c229f38029d79337a19a02e6f36e7bfdbfc40c0))
* **simulator:** check observable effects and report evidence boundaries ([bab7406](https://github.com/lambdasistemi/singular/commit/bab7406bcd0c66bd3657ce03103fc69211e7dcfa))
* **simulator:** full supply biconditional; laws unconditional over reachable states ([7c5dd4d](https://github.com/lambdasistemi/singular/commit/7c5dd4d5612d1f4c2945ff5b17a87f62b8a2769f))
* **simulator:** observe the whole modeled result; report the evidence boundary ([e4b97cb](https://github.com/lambdasistemi/singular/commit/e4b97cbb4b0a40e2cccbcbb32b49ebc5bc3ca946))
* state skipped-evaluation units that fit the block, and never credit a budget failure as a refusal ([d693e20](https://github.com/lambdasistemi/singular/commit/d693e2071236b877382d892f6c4c41f1ecb0369e))
* the conformance harness reads a fold's context and the fold from one view ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([8476ce4](https://github.com/lambdasistemi/singular/commit/8476ce47c12c152ede7dd742dd3c1cc970dccf4e))
* use refund-only absent custody datums ([86a56a4](https://github.com/lambdasistemi/singular/commit/86a56a42533f9f9ab7849226b03b795cbe391243))
* verify-release removes the temporary directory it made ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([f7bd145](https://github.com/lambdasistemi/singular/commit/f7bd14522135e2d4ce83a34900f718f4576ac09d))
* verify-release reports its build stage and reads the archive manifest as the assembler writes it ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([890acca](https://github.com/lambdasistemi/singular/commit/890accab5a9be82846e8cb3bf396adef792b0aee))


### Documentation

* absorb the intake findings into the early rejection plan ([b7d005f](https://github.com/lambdasistemi/singular/commit/b7d005fe9defcab2ccd355648f1315a658518e48))
* add dated Singular demo plays ([8c9856a](https://github.com/lambdasistemi/singular/commit/8c9856a688d5081688d267f38a76b1539769825c))
* add dated Singular demo plays ([c54b2b1](https://github.com/lambdasistemi/singular/commit/c54b2b1a4b07b0c41b87996c83dc23454744961a))
* add first registry model demo cast ([327b9c6](https://github.com/lambdasistemi/singular/commit/327b9c66a912069b2b317b14a7f02f00926f2c85))
* align absent custody narration ([88a7bce](https://github.com/lambdasistemi/singular/commit/88a7bceb3fc18115b7b1966401ae9f51cffd246e))
* **conformance:** explain every test in stakeholder language ([71a7895](https://github.com/lambdasistemi/singular/commit/71a7895b7397384e4faa6f585fc023e2f275a0a2))
* **conformance:** present the book as stakeholder stories ([414175b](https://github.com/lambdasistemi/singular/commit/414175bc3af4be528565299ecf8017d0e02bb6dc))
* **conformance:** specify model-driven execution and worker slices ([4f061b1](https://github.com/lambdasistemi/singular/commit/4f061b1e3db3488a50e7a3b708834b6cb582dd39))
* correct two first-slice task statements ([20074be](https://github.com/lambdasistemi/singular/commit/20074be80366b6b50622f79dabc8294d0adb4c8e))
* cover final task narration ([c10cb3b](https://github.com/lambdasistemi/singular/commit/c10cb3b3cf9285c7b6ed278ebae06635044bb1d3))
* download and verify a release, and every singular registry flag ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([9abcf36](https://github.com/lambdasistemi/singular/commit/9abcf367ab6bea22827de19d2c316d330ce7b318))
* drop removed cast from preview byte check ([447e9aa](https://github.com/lambdasistemi/singular/commit/447e9aaddc375821ecd2627958429581c1d61f0c))
* fix the recorder's output and cleanup contract [#280](https://github.com/lambdasistemi/singular/issues/280) ([7300652](https://github.com/lambdasistemi/singular/commit/7300652ab21c96c37578f8fe3fbba496d2dd4f2f))
* give the CLI plan pages their speech and list the refusal controls module ([3298c14](https://github.com/lambdasistemi/singular/commit/3298c1473ebd22c7290863cb779135f106bdad0e))
* keep the deletion ticket's planning records out of the published site ([c313921](https://github.com/lambdasistemi/singular/commit/c313921f2fe4e62cb1e00e8ce01f844352fb1d0d))
* keep the gate table's root CI row from swallowing the page ([5653803](https://github.com/lambdasistemi/singular/commit/5653803093657162bc99cf1fc5db0139bce2cc2b))
* keep the retirement ticket's planning records out of the published site ([073ba48](https://github.com/lambdasistemi/singular/commit/073ba48b6c331c272615822f4c2920665cc0c0f2))
* label historical Koios naming query ([8aa3c73](https://github.com/lambdasistemi/singular/commit/8aa3c7363888bdd8c2a1f00b903fb5fd593a4f72))
* **lean:** scope insert-absent transaction contract ([1e63de7](https://github.com/lambdasistemi/singular/commit/1e63de75972d577e7d3b62a6c51a24048f68cdac))
* list Conformance.EvidencePage in the Conformance API reference ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([4503617](https://github.com/lambdasistemi/singular/commit/45036170777955b12f6b2a4d177131687300c6fc))
* list the early rejection story in the conformance API reference ([b590523](https://github.com/lambdasistemi/singular/commit/b5905230d79aaa2209211560a899474e1260af9e))
* make first registry demo a preprod play plan ([704b358](https://github.com/lambdasistemi/singular/commit/704b358b17ed101a9931bcb69467d7d30a6d5ddb))
* make the conformance suite's audience constitutional ([2cc156b](https://github.com/lambdasistemi/singular/commit/2cc156bc8e766ec1d4fe6711d37e32e8a2902845)), closes [#215](https://github.com/lambdasistemi/singular/issues/215)
* map the early rejection residuals and bind reject-before-deadline-consumer-requirement's control ([6d07fd6](https://github.com/lambdasistemi/singular/commit/6d07fd66a342f79c0aff8e060a3546b051d89bf2))
* mark planned Singular demo releases and indexer path ([81dad53](https://github.com/lambdasistemi/singular/commit/81dad537463faac0c39e5a03aa554056c5314a71))
* name registry handoff release and indexed read path ([3e5660a](https://github.com/lambdasistemi/singular/commit/3e5660af5be317a2a303a535cf5131868d62e7d3))
* name the recorder as a shell script and retain raw logs [#280](https://github.com/lambdasistemi/singular/issues/280) ([f1974bd](https://github.com/lambdasistemi/singular/commit/f1974bde63dc94c71e0afc0cbad57bc755f825b5))
* name the request an excluded or rejected fold leaves pending ([#325](https://github.com/lambdasistemi/singular/issues/325)) ([e2574c3](https://github.com/lambdasistemi/singular/commit/e2574c3b9f7732f05fb0f0a3e6204010565e9911))
* order the recorder's cleanup before its records [#280](https://github.com/lambdasistemi/singular/issues/280) ([d265005](https://github.com/lambdasistemi/singular/commit/d26500526a4ec05046e92678de70ce013f01c377))
* plan [#326](https://github.com/lambdasistemi/singular/issues/326) contract suite, consumer migration and artifact evidence ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([0cb5a5b](https://github.com/lambdasistemi/singular/commit/0cb5a5ba12bb7db3fd48b201e2078f55e54d09fc))
* plan acquired node interface for the ordinary CLI ([#323](https://github.com/lambdasistemi/singular/issues/323)) ([e8600ca](https://github.com/lambdasistemi/singular/commit/e8600caa0c340b552f23645130e6f8c48a51aa72))
* plan CLI backend selection and the indexer journey ([#324](https://github.com/lambdasistemi/singular/issues/324)) ([aabd791](https://github.com/lambdasistemi/singular/commit/aabd7915a911df7ea8cda62cc1a274b037c49b44))
* plan CLI recovery after uncertain submission and rollback ([#325](https://github.com/lambdasistemi/singular/issues/325)) ([46288a3](https://github.com/lambdasistemi/singular/commit/46288a3e4156fe20cbe551dda62915112b67019b))
* plan indexer-backed coherent reads ([#324](https://github.com/lambdasistemi/singular/issues/324)) ([53f6644](https://github.com/lambdasistemi/singular/commit/53f66448613379d459376bb3b7be481770ea4352))
* plan the early request rejection repair ([bed7449](https://github.com/lambdasistemi/singular/commit/bed7449711607ae277d792495bef308b54f6193b))
* publish retraction window evidence and remaining limits ([6e200a4](https://github.com/lambdasistemi/singular/commit/6e200a43be14f446d374ad7cac890a343d8c7e87))
* publish that retraction admission is compared on the chain ([22c736c](https://github.com/lambdasistemi/singular/commit/22c736ced9dfaa6cbaddfb1bf5460e16a08816cc))
* publish the Aiken reference and align the integrated documentation ([#309](https://github.com/lambdasistemi/singular/issues/309)) ([502cb93](https://github.com/lambdasistemi/singular/commit/502cb9329fc7a6615b722102516d8d3d9e20d806)), closes [#278](https://github.com/lambdasistemi/singular/issues/278)
* publish the conformance evidence page computed from the receipts of c17309ee ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([db31721](https://github.com/lambdasistemi/singular/commit/db317214fb72930903011bd4e651d0c17429bce0))
* publish the extra-signer registration and the difference it was detected by ([661fbdd](https://github.com/lambdasistemi/singular/commit/661fbdd26843bdbd95b032139816d7aa7e168689))
* record one view per transaction and no node call inside a view ([#323](https://github.com/lambdasistemi/singular/issues/323)) ([7ca7fce](https://github.com/lambdasistemi/singular/commit/7ca7fceb409c65c186713743889d29aa229b3aec))
* record the contract for deleting a registry key ([1aaae19](https://github.com/lambdasistemi/singular/commit/1aaae19223d5759a10e7ba5bca2a93ac55ffeca0))
* record the operator's ruling on the duplicated-carrier case and cite it where the case is reported ([72f7d7c](https://github.com/lambdasistemi/singular/commit/72f7d7c0515befe9b3b1a1849a6722b7f13855a5))
* record verified absent custody delivery ([d7a877a](https://github.com/lambdasistemi/singular/commit/d7a877a329d7ebb9793af1b6e634af84b59196d0))
* record why deleteActive fails value conservation ([f8028e2](https://github.com/lambdasistemi/singular/commit/f8028e2f491063556587aaf097153b7ddf5c8be0))
* recovering a registry command ([#325](https://github.com/lambdasistemi/singular/issues/325)) ([c45bb2d](https://github.com/lambdasistemi/singular/commit/c45bb2dd1c44c99b06220c456a61c1bfaef8d3a2))
* recovering a registry command after a rollback or an exclusion ([#325](https://github.com/lambdasistemi/singular/issues/325)) ([6fcea99](https://github.com/lambdasistemi/singular/commit/6fcea997b311a2d0ade7bdba05c241f751dd0b3e))
* regenerate the conformance book ([5ae22e6](https://github.com/lambdasistemi/singular/commit/5ae22e6ce74681c86be95847088dff3ef660d49f))
* regenerate the conformance book at the ticket's head ([889a77c](https://github.com/lambdasistemi/singular/commit/889a77c5f19c4dd5f736fc7c66a65658edbb958a))
* regenerate the running book from a clean devnet run ([e0ae589](https://github.com/lambdasistemi/singular/commit/e0ae5893f63e26338a24622a615a1de162f86cbd))
* regenerate the running book from a clean devnet run ([beade75](https://github.com/lambdasistemi/singular/commit/beade75f65b11838c22515640ffce2d5a1efded7))
* regenerate the running book with deleteActive agreeing ([#236](https://github.com/lambdasistemi/singular/issues/236)) ([2584c70](https://github.com/lambdasistemi/singular/commit/2584c706ee7382dd76075c428d195c12a08008ba))
* regenerate the running book with witnessTerminal agreeing ([4e089ef](https://github.com/lambdasistemi/singular/commit/4e089ef28149820b5b15367980da7d1768e1a780))
* rehearse first registry demo with model asciicast ([ac6b419](https://github.com/lambdasistemi/singular/commit/ac6b4196f8d9f8e3b8e5af759b290b4bdbeff018))
* route the fold budget mutant through the runner's declaration [#280](https://github.com/lambdasistemi/singular/issues/280) ([4794aeb](https://github.com/lambdasistemi/singular/commit/4794aeb34a414fbd01530fe69c06f040d78b9674))
* say reject-before-deadline-consumer-requirement is unmet by ruling wherever its current disposition is stated ([bf1e747](https://github.com/lambdasistemi/singular/commit/bf1e74769b2c8559102434ddcd4a510b6906f970))
* say reject-before-deadline-consumer-requirement's requirement in words, not its identifier ([acfd508](https://github.com/lambdasistemi/singular/commit/acfd508b30146c7768dd92461852ec1e30a766bc))
* say the conformance API reference lists twenty-six modules ([1225431](https://github.com/lambdasistemi/singular/commit/12254318050484ede7138f32b361cafa405eabfe))
* say the modules model's reject-before-deadline-consumer-requirement responsibility is unmet by ruling ([eb67d3f](https://github.com/lambdasistemi/singular/commit/eb67d3ffca2d8d7e90abbce3b1dd73e8204aef62))
* say which checks remain open after the third slice ([8f4dd3d](https://github.com/lambdasistemi/singular/commit/8f4dd3d304eb886771ecd65aa6be66299ca29bbd))
* settle the early rejection row scope and freeze the gate bodies ([ae5f71f](https://github.com/lambdasistemi/singular/commit/ae5f71f0b56abffe08b4583f04189a04c554b638))
* specify refund-only absent custody ([6d2b79d](https://github.com/lambdasistemi/singular/commit/6d2b79d026a61cf26f4a0149c39661e754977abb))
* specify the fold budget CI control [#280](https://github.com/lambdasistemi/singular/issues/280) ([2e13bc8](https://github.com/lambdasistemi/singular/commit/2e13bc8957e8371c676515badc92e793b5d52d30))
* **specs:** add speech companion for the [#196](https://github.com/lambdasistemi/singular/issues/196) mapping page ([5bf0d0a](https://github.com/lambdasistemi/singular/commit/5bf0d0a799158d62a46d7f71f35963779db8dd64))
* **specs:** add speech companions for the six [#209](https://github.com/lambdasistemi/singular/issues/209) conformance pages ([bdb5975](https://github.com/lambdasistemi/singular/commit/bdb5975447fd1cdd39dba8e08aa998c0eac371f4))
* **specs:** clarify simulator verification narration ([122c143](https://github.com/lambdasistemi/singular/commit/122c143abd294cb9f48d4d98289931a780157861))
* **specs:** qualify model declarations as Singular.*, not Singular.Model.* ([d6059ce](https://github.com/lambdasistemi/singular/commit/d6059ce23581006b15038f6e8865938e25c0572a))
* stamp [#325](https://github.com/lambdasistemi/singular/issues/325) tasks and record the recovery rulings ([#325](https://github.com/lambdasistemi/singular/issues/325)) ([1c2089c](https://github.com/lambdasistemi/singular/commit/1c2089c58138ab74f17cdc440b7dd158ab63bf82))
* stamp [#326](https://github.com/lambdasistemi/singular/issues/326) tasks and record the slice amendments ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([9d13928](https://github.com/lambdasistemi/singular/commit/9d13928447c2107c01b5cd5ebfdb6b337ecb184e))
* stamp the [#280](https://github.com/lambdasistemi/singular/issues/280) tasks at the audited pair ([714bedc](https://github.com/lambdasistemi/singular/commit/714bedcb67cd2f1a85659960f18b3e8793cbda6b))
* stamp the first slice's tasks with their evidence and limits ([5aeea4c](https://github.com/lambdasistemi/singular/commit/5aeea4ce1470635cd40b3f492dd221709cdd0a59))
* stamp the second and third slices' tasks with their evidence and limits ([00b3011](https://github.com/lambdasistemi/singular/commit/00b30116a7bb86eb106eaf84fd89914669a8fe51))
* state reject-before-deadline-consumer-requirement as held and the reject without a timing refusal ([4d8772d](https://github.com/lambdasistemi/singular/commit/4d8772d9018cc87f620133c21cfbc5d5935b26fc))
* state the settled early rejection row in the checklist ([9462beb](https://github.com/lambdasistemi/singular/commit/9462beb05621f0d72f11515644154e33020dddc7))
* stop publishing the deletion as a model disagreement ([71a30b3](https://github.com/lambdasistemi/singular/commit/71a30b3fb03138c9c2d5af47c13033810c11a854))
* target preprod keripy and ckeri for dated plays ([1383644](https://github.com/lambdasistemi/singular/commit/13836446f29123632127485aec9d2be8fe670ba5))
* the test-harness hooks of the released singular ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([34680bf](https://github.com/lambdasistemi/singular/commit/34680bf4638755dd83e21794ab4976a28ea66091))
* use durable registry handoff link ([d60244d](https://github.com/lambdasistemi/singular/commit/d60244d3893b851d625462bf6c599c28a9b46f04))


### Automation

* admit the extra-signer registration step in the register-active-key evidence check ([ad9dd30](https://github.com/lambdasistemi/singular/commit/ad9dd30d9a9c9d49d575577eca239d1c18ff0400))
* documented singular flags must equal what its --help prints ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([61c306e](https://github.com/lambdasistemi/singular/commit/61c306ee45792a4e131bd16f4e4a707f0f02b63c))
* keep the contract results and receipts the evidence page reads ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([2f8d4db](https://github.com/lambdasistemi/singular/commit/2f8d4db9267c5c24b1516896f8a32192a112348e))
* run the offchain lint on every pull request ([cab222f](https://github.com/lambdasistemi/singular/commit/cab222f0beb27500c155483f79b3243548e85bc9))
* run the offchain lint on every pull request ([1cf5275](https://github.com/lambdasistemi/singular/commit/1cf52753a719c78e2fe10a55c73bb0e266b19a33))
* say that the Demo 1 job verifies the release it assembles ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([8e519eb](https://github.com/lambdasistemi/singular/commit/8e519eb0de0c403539b28f3ff7efa62f298232c5))
* the flags check reads every Markdown page and any spelling of singular ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([f205c63](https://github.com/lambdasistemi/singular/commit/f205c63986161743033b2146ef6027a8673be881))
* verify each published release from its downloaded assets ([#326](https://github.com/lambdasistemi/singular/issues/326)) ([da2cfe4](https://github.com/lambdasistemi/singular/commit/da2cfe4a784ac64c64b784df3ab2332eaa76b8bc))

## [0.7.0](https://github.com/lambdasistemi/singular/compare/v0.6.1...v0.7.0) (2026-09-20)


### Features

* [#157](https://github.com/lambdasistemi/singular/issues/157) genesis-policy-pins carrier, and X1's harness on the derived pins ([9cba521](https://github.com/lambdasistemi/singular/commit/9cba521fdf244b12bf508ad83c01b193866411cd))
* [#157](https://github.com/lambdasistemi/singular/issues/157) derive the obligations a registry-mode edge owes a fold ([1b44867](https://github.com/lambdasistemi/singular/commit/1b44867a8647f3df4a54005fac24209438207e0d))
* [#157](https://github.com/lambdasistemi/singular/issues/157) registry-mode encodings and the four derived pins (genesis-policy-pins) ([f71c0d2](https://github.com/lambdasistemi/singular/commit/f71c0d25a87a0925f7ad41ce20375e3f361958ad))
* [#157](https://github.com/lambdasistemi/singular/issues/157) the blueprint reads a fixed tuple, and X1's local rows execute ([a13b855](https://github.com/lambdasistemi/singular/commit/a13b855d1e786346089f10cffd7527205fbc8931))
* [#157](https://github.com/lambdasistemi/singular/issues/157) the generic rows fold real edges ([75dfad5](https://github.com/lambdasistemi/singular/commit/75dfad52b771a2332f79cb2f75943ba5192c48d6))
* **173:** admit the open application's approvals, and sweep the witness move ([6bff250](https://github.com/lambdasistemi/singular/commit/6bff2502c1499060bc6edb1ed80b4f92bbc3ab2b))
* **173:** boot the open registry from its own blueprint, with no naming input ([0122cba](https://github.com/lambdasistemi/singular/commit/0122cba09a76245e839801305e459fb286f600c0))
* **173:** fold insertActive to a named wallet, and mirror each landed fold ([7944105](https://github.com/lambdasistemi/singular/commit/7944105025590cb3bbf551ca05715ebb9db0171a))
* **173:** give a receipt somewhere to record an insertActive observation ([d64f895](https://github.com/lambdasistemi/singular/commit/d64f8953700958d11f0cf6bccf607413c488b7c2))
* **173:** model insertActive at transaction level and key the fold's mint guard ([bc5852b](https://github.com/lambdasistemi/singular/commit/bc5852baa799d763804593890c92c447e47a70c3))
* **173:** refuse the duplicate insert instead of crashing on it ([63f36c8](https://github.com/lambdasistemi/singular/commit/63f36c804b65266001a0a8675e0b6ef3c734970c))
* **173:** ship insert-active in the release archive and run it from there ([f5064f0](https://github.com/lambdasistemi/singular/commit/f5064f06dc0b90902e59bbb223b821f1d39de686))
* **177:** observe the retirement live as conformance row retire-active-key ([056cf9b](https://github.com/lambdasistemi/singular/commit/056cf9b6a8b7e016feffd705b67c993aad2e93f4))
* **177:** reference the state validator at boot and restore the full guard ([e71e893](https://github.com/lambdasistemi/singular/commit/e71e893d852388eab2ba5fc49ed1055ced851259))
* **177:** refuse a retirement by name instead of dying in the library ([aed74e2](https://github.com/lambdasistemi/singular/commit/aed74e213a007bec6fd1a3b7b70a196c0fcab6e2))
* **177:** run the retirement from the extracted archive ([3a6aa25](https://github.com/lambdasistemi/singular/commit/3a6aa25dd205289213e242386d97478c882237f3))
* **177:** source the retirement's burn from the holder that carries it ([a4e86e4](https://github.com/lambdasistemi/singular/commit/a4e86e4203d3e820ec8ca1c92a187588710e4d55))
* execute the insertActive conformance row ([e88e306](https://github.com/lambdasistemi/singular/commit/e88e3069f4d4a4ceb447e4cc3a85b2a59a2e1749))
* implement registry-mode Aiken cage ([#157](https://github.com/lambdasistemi/singular/issues/157)) ([240ede1](https://github.com/lambdasistemi/singular/commit/240ede16b37c0dccf797c8c0e222e3d782331803))
* model the updateTerminal transaction row ([019e258](https://github.com/lambdasistemi/singular/commit/019e2584a67148d62d40b58a74f117763060d924))
* **model:** complete all seven edge inversions in both directions ([792b5ad](https://github.com/lambdasistemi/singular/commit/792b5ad66fff8eae0ad80ea4c989f2653664f8f6))
* **model:** construct updateTerminal transaction row ([759ceba](https://github.com/lambdasistemi/singular/commit/759cebae38612a9b25bf727726d708778416810d))
* **model:** prove request-spent-once-in-order and restate fold_batch_cons over the inner fold ([1319bc4](https://github.com/lambdasistemi/singular/commit/1319bc489bcf7c4b99d9a7534d378717e144d9e8))
* **model:** prove tree-change-requires-approval, the read facts and the fold refusal ([a047c9e](https://github.com/lambdasistemi/singular/commit/a047c9e4ee9caaf2f983d51e6efffc9393a5e00a))
* **model:** prove terminal-attestation-sound/supply-matches-leaf-state/active-witness-unique/absent-witness-unique/witness-kinds-exclude and the tree-edge inversions ([bbacfae](https://github.com/lambdasistemi/singular/commit/bbacfae9ac3d46845d32ab4c9655bb45b665d78e))
* **model:** prove terminal-attestation-permanent permanence, booking-requires-untaken-key occupancy and terminal-key-cannot-change termination ([7ee6ecb](https://github.com/lambdasistemi/singular/commit/7ee6ecb07551eefc2eae887197a3171b4fb7cb0d))
* **model:** prove the lifecycle statements; the model is sorry-free ([567e84f](https://github.com/lambdasistemi/singular/commit/567e84fb67ebae1609e3609b9aefc07b33b080e3))
* **model:** prove the naming instance statements (naming-approvals-bind-request, naming-approval-rules, recovery-preserves-record-rules) ([a676001](https://github.com/lambdasistemi/singular/commit/a67600184010d883909fa1ac26f29e76fdc7d392))
* **model:** prove the occupancy converse and the terminal-mint provenance ([0c47025](https://github.com/lambdasistemi/singular/commit/0c470254ef14307506fc1746b2acacc3a1587283))
* **model:** prove the two workhorse lemmas the statements rest on ([565f82d](https://github.com/lambdasistemi/singular/commit/565f82d79a679671aacebdab0f9d462cae8cd16b))
* **model:** prove the wire statements, byte-exactly ([cf48231](https://github.com/lambdasistemi/singular/commit/cf48231ef088a4d119f0aa0cee36c93b63d8db85))
* **model:** prove terminal-witnesses-plural, the plurality of the terminal witness ([be66a50](https://github.com/lambdasistemi/singular/commit/be66a50868893aeb95f3091bd490dded71e91db2))
* **model:** regenerate the manifests, corpora and theorem page; just model green ([3917517](https://github.com/lambdasistemi/singular/commit/39175170e42db024e2fd629f6eff14a0e0c3117d))
* **simulator:** transcribe the registry model; replay naming and its lifecycle ([5bbfba1](https://github.com/lambdasistemi/singular/commit/5bbfba11895a645083251c12ea4f455b08cea997))


### Fixes

* [#157](https://github.com/lambdasistemi/singular/issues/157) authenticate the coupled transitions the audit found unbound ([ca8611f](https://github.com/lambdasistemi/singular/commit/ca8611fa4703f9cd92550516a42031b9f2447551))
* [#157](https://github.com/lambdasistemi/singular/issues/157) bind the custody fold to its own registry, and fit the boot ([de430ff](https://github.com/lambdasistemi/singular/commit/de430ffc1711ff5f7b95d8a19fcebe3ee808de5b))
* [#157](https://github.com/lambdasistemi/singular/issues/157) carry the retired encodings through the derived executables ([7b76227](https://github.com/lambdasistemi/singular/commit/7b76227d184ee830b14dd4b04dfb77b4d4053946))
* [#157](https://github.com/lambdasistemi/singular/issues/157) empty-fold, surplus-fold-actions and request-value-and-refund-routing's bookings are edges ([f22cc37](https://github.com/lambdasistemi/singular/commit/f22cc3795c7c09a4af59f8343dc6b6c88a0ba27a))
* [#157](https://github.com/lambdasistemi/singular/issues/157) duties follow the action, and the row folds discharge them ([9edcb29](https://github.com/lambdasistemi/singular/commit/9edcb292baf7225680dbb8cd90c603e3348d05a1))
* [#157](https://github.com/lambdasistemi/singular/issues/157) every issue-70 request is a booking, and the folds balance it ([6c5872f](https://github.com/lambdasistemi/singular/commit/6c5872fb754d2ccab0a70c92017191939a2b746a))
* [#157](https://github.com/lambdasistemi/singular/issues/157) the custody rule binds by token, not by address ([fdcf841](https://github.com/lambdasistemi/singular/commit/fdcf841c54c79c242210cefebc8c672a933100c2))
* [#157](https://github.com/lambdasistemi/singular/issues/157) the generic session funds, seeds and boots under registry mode ([c9ebd0f](https://github.com/lambdasistemi/singular/commit/c9ebd0fb63d0a933abf0232e9ed6144a26c922e6))
* [#157](https://github.com/lambdasistemi/singular/issues/157) the generic session's cages publish once and fund cleanly ([fcfc085](https://github.com/lambdasistemi/singular/commit/fcfc08558541b13e78f1be24c8cc1d9efed920ac))
* [#157](https://github.com/lambdasistemi/singular/issues/157) the issue-70 rows book edges too ([9461344](https://github.com/lambdasistemi/singular/commit/9461344f11836797be889d5c9ad1f92441bb9fc1))
* [#157](https://github.com/lambdasistemi/singular/issues/157) the wallet sweep leaves the registry-identity seed alone ([1dac2d4](https://github.com/lambdasistemi/singular/commit/1dac2d490d8a2638fa8f51822ae7401913fd59d4))
* **157:** bind the end-to-end rows and the journey to real registry edges ([dfe06f1](https://github.com/lambdasistemi/singular/commit/dfe06f198f452074502df352f062a361e93180de))
* **157:** drop the deleted consumer hook from the request-value-and-refund-routing control binding ([2da66f4](https://github.com/lambdasistemi/singular/commit/2da66f4ac10b9e31e7c56566c12be97d4e7ce84e))
* **157:** find Fork [#81](https://github.com/lambdasistemi/singular/issues/81)'s state UTxO by its policy token ([b0ccdd8](https://github.com/lambdasistemi/singular/commit/b0ccdd8a7c8d0a0bcb94f81bd43cd2683267119c))
* **157:** re-cut request-value-and-refund-routing against the interface's routing, no hook ([2006f5c](https://github.com/lambdasistemi/singular/commit/2006f5c146656dec1f34a1b4f65d4564443b285d))
* **157:** read the fold's script identities from its reference inputs ([c7c8ddd](https://github.com/lambdasistemi/singular/commit/c7c8dddaf2e165566e74ca1f52f5919ff2eea1b1))
* **173:** build the transaction, bridge the keyed witness, key the JS fold ([854f56f](https://github.com/lambdasistemi/singular/commit/854f56fd3e2765ef19270b3a40398d53092748f2))
* **173:** read a validator's parameter count instead of writing it down ([3587bcb](https://github.com/lambdasistemi/singular/commit/3587bcb2fd6813d5e2ba31e2612a2d974a6e6234))
* **177:** carry the rebased receipt fields on register-active-key and the retire-active-key refusal legs ([7b75a4e](https://github.com/lambdasistemi/singular/commit/7b75a4e5e6e8fa81c43e444c01c3a677daaee6d2))
* **177:** fit the retirement guard inside the boot transaction ([c848855](https://github.com/lambdasistemi/singular/commit/c848855aabfaa286dc30075d6e67fd3d65727850))
* **177:** suppress the retire-active-key shellcheck finding, name the refused keys, resolve boot by reference ([c9afb2d](https://github.com/lambdasistemi/singular/commit/c9afb2d132921739855ac549e4dd5155d2379225))
* **ci:** cover Lean and HTML registry rename inputs ([d542c9f](https://github.com/lambdasistemi/singular/commit/d542c9ff2b1df2eeea5739b6128d513ba6df668b))
* **ci:** cover Lean and HTML registry rename inputs ([28a6819](https://github.com/lambdasistemi/singular/commit/28a6819deafab87a559182a62e98b4a4fe6e572e))
* **coverage,wire:** adopt the registry-mode inventory in both protected judges ([5422fe0](https://github.com/lambdasistemi/singular/commit/5422fe0b945b1b3780d109fbe4734974c8cf44ca))
* make rename-registry control pass on main ([8c5e053](https://github.com/lambdasistemi/singular/commit/8c5e053018aa297d22e5f2635a6164fc7a7cd820))
* **model:** build the naming axiom gate, and check that every module is reachable ([5ed6df8](https://github.com/lambdasistemi/singular/commit/5ed6df8e5332aa92df0dce1feae0ed07f761352f))
* **model:** split retirement request completion ([f70af8a](https://github.com/lambdasistemi/singular/commit/f70af8a97dd44c581f53aa69a6f89714d2eff708))
* **model:** split retirement request completion ([09ba0c9](https://github.com/lambdasistemi/singular/commit/09ba0c9afd7b64ea54fb07dd381ee0fdaa51eff1))
* preserve naming record asset shape ([1bee7ca](https://github.com/lambdasistemi/singular/commit/1bee7ca1d069737c81d441d1e895beff32392886))
* preserve naming record asset shape ([5acd8d2](https://github.com/lambdasistemi/singular/commit/5acd8d2fffe96ca3f18bf9f2067834d3c7ffd0b7))
* **tools:** test the tree under test and survive deleted rename targets ([d0fef25](https://github.com/lambdasistemi/singular/commit/d0fef25d6f78a3188b7d55359dd7d51d54d1a297))


### Documentation

* [#157](https://github.com/lambdasistemi/singular/issues/157) request-value-and-refund-routing says what it now does ([a32d2d9](https://github.com/lambdasistemi/singular/commit/a32d2d93313283472d16e06a4d71b14d7faec36d))
* [#157](https://github.com/lambdasistemi/singular/issues/157) mandate — genesis-policy-pins carrier: CageParts carries the four derived pins; Deployment.hs and Register.hs in the fence; consumer registration deleted ([cb6b46e](https://github.com/lambdasistemi/singular/commit/cb6b46e61c8a3afe70ff834a653c6c5446765a89))
* [#157](https://github.com/lambdasistemi/singular/issues/157) mandate — genesis-policy-pins: the four pins are derived at genesis; X1 executable stays here with the five files the encodings force ([56c2863](https://github.com/lambdasistemi/singular/commit/56c2863f339a409b8b0312be283d9efe46653687))
* [#157](https://github.com/lambdasistemi/singular/issues/157) mandate — request-destination-binding encoding is Aiken's fixed tuple; Blueprint.hs parses it (eighth file in the fence) ([b5df2b0](https://github.com/lambdasistemi/singular/commit/b5df2b082d3b864859068b5203d653598144306c))
* [#157](https://github.com/lambdasistemi/singular/issues/157) mandate — N10 excludes the read: Read(0x02) on a terminal leaf is accepted ([44ecdd7](https://github.com/lambdasistemi/singular/commit/44ecdd7955609ab7d8524eca3757c5b712c5896c))
* [#157](https://github.com/lambdasistemi/singular/issues/157) mandate — retirement gated on the recovery key, deposits returned, known weaknesses stated (want-ledger R1–R4) ([cd43313](https://github.com/lambdasistemi/singular/commit/cd43313940ee021d06eeb8f0b171df9a160ec445))
* [#157](https://github.com/lambdasistemi/singular/issues/157) mandate — X3: the existing journeys are re-cut here; main is never red on a journey job ([d0bef8d](https://github.com/lambdasistemi/singular/commit/d0bef8df1017f7d956c494431ab3c0059132a0d3))
* **157:** move Naming Your Assets journeys to epic 174 ([54503cc](https://github.com/lambdasistemi/singular/commit/54503cc4039aa7fdd3c7fdd75cb681e4a7b3d86e))
* **157:** record registry journey and request-value-and-refund-routing routing ([a298c3f](https://github.com/lambdasistemi/singular/commit/a298c3fd00be6576389f87ab779e8e921d503d3d))
* **157:** record request residual and journey ownership ([156931d](https://github.com/lambdasistemi/singular/commit/156931dcc73c7b1e1519cc5eca5becc9d74d6b1f))
* **157:** record serialization row split ([0caa84f](https://github.com/lambdasistemi/singular/commit/0caa84f78d0010eb39a0373128ade57a3162ec7e))
* **173:** apply slicing audit recut ([b446626](https://github.com/lambdasistemi/singular/commit/b44662631e6869f2f01c904a119e8a67897fa19f))
* **173:** define the insert-active vertical slice ([3401083](https://github.com/lambdasistemi/singular/commit/3401083785ae84e11de804fd7269cb181a0c16ef))
* **173:** describe what the insertActive devnet spec actually does ([805f0c2](https://github.com/lambdasistemi/singular/commit/805f0c2a7040aa572eb76c21c6a028b157f29a2c))
* **177:** say which control belongs to which refusal ([98f0ac4](https://github.com/lambdasistemi/singular/commit/98f0ac4203c6d8e78f1a5d19546212ddc102bb00))
* add the speech companions the planning pages owe ([71b114d](https://github.com/lambdasistemi/singular/commit/71b114da5c88d5eb4edc3f910aaf2cb9a77820fc))
* apply the operator's specification findings (packet v3) ([9668eee](https://github.com/lambdasistemi/singular/commit/9668eee4b20f9eb87e31ec9c9ed5ea77e82529c7))
* carry two operator rulings into the slice-A mandate ([fac6645](https://github.com/lambdasistemi/singular/commit/fac6645c78dd3df4c4cdf7701a8359b3e27e1c6d))
* define insertActive conformance mandate ([0d5282b](https://github.com/lambdasistemi/singular/commit/0d5282be0e6c52fd9706a5cdde419fce016e5256))
* mark insertActive conformance as pending ([01f14f2](https://github.com/lambdasistemi/singular/commit/01f14f2f9f4057af49c018e1702a4301132ec47c))
* plan [#157](https://github.com/lambdasistemi/singular/issues/157) — the cage in registry mode replaces consumer.ak ([6db37a0](https://github.com/lambdasistemi/singular/commit/6db37a092be065b8510b3e5de97a072b943fb85b))
* plan the registry-mode Lean model ([3c91180](https://github.com/lambdasistemi/singular/commit/3c91180d828050806f5d1445ad412f304215df1d))
* recompile the [#156](https://github.com/lambdasistemi/singular/issues/156) mandate as two slices ([5db006e](https://github.com/lambdasistemi/singular/commit/5db006eff362589e5c3f7a9cdf5a03f860e8d297))
* record frozen insertActive gate ([1bdb437](https://github.com/lambdasistemi/singular/commit/1bdb437f3f94ebdd907dcb342289bc0883282252))
* record insertActive ticket readiness ([38e311a](https://github.com/lambdasistemi/singular/commit/38e311a2794c7058986614485700f1429a2b4416))
* record the theorem-page finding as two mandate obligations ([97e2f31](https://github.com/lambdasistemi/singular/commit/97e2f3118884c050379733ee9bc90db1c1f1205b))
* require the oracle observation surface the repaired gate reads ([3101222](https://github.com/lambdasistemi/singular/commit/3101222d29b413a40b20eebb4587611e137bc359))
* rewrite the model ledger and mutation ledger for registry mode ([941c6d2](https://github.com/lambdasistemi/singular/commit/941c6d24289c4e24858eb3c99cb56384e9f2f14b))
* **spec:** add root CI rename repair task ([aabd291](https://github.com/lambdasistemi/singular/commit/aabd29137055d8fad9954e75b415aa436bd78181))
* speech for the regenerated theorem manifest page ([7362ef1](https://github.com/lambdasistemi/singular/commit/7362ef155e6db5dda644b77c1c771098fa6e9f20))


### Automation

* **157:** retire the Naming Your Assets application journey jobs ([a488924](https://github.com/lambdasistemi/singular/commit/a4889241079ba2052803817774e1ed2657446d70))
* **157:** split serialization rows by edge ([abcb690](https://github.com/lambdasistemi/singular/commit/abcb69037960648cacdfdb11b3508290d03f6ddb)), closes [#157](https://github.com/lambdasistemi/singular/issues/157)
* **177:** tell shellcheck the frozen jq body is not shell ([c1d5eff](https://github.com/lambdasistemi/singular/commit/c1d5eff710c8456563abdd140e9530c9f2403986))

## [0.6.1](https://github.com/lambdasistemi/singular/compare/v0.6.0...v0.6.1) (2026-09-15)


### Fixes

* classify a pending request by phase before resuming it ([58dae70](https://github.com/lambdasistemi/singular/commit/58dae70515a70c69e9d2dca2bc63dfc8762c7542))
* classify a pending request by phase before resuming it ([9ae4d3f](https://github.com/lambdasistemi/singular/commit/9ae4d3fcc6540fac10ce58f412544ebb2e3436a8))
* create the evidence directory before the Koios echo writes into it ([fceba9c](https://github.com/lambdasistemi/singular/commit/fceba9c3f2c4f903e72145e51155cc604c1d6e4b))
* create the evidence directory before the Koios echo writes into it ([447b484](https://github.com/lambdasistemi/singular/commit/447b4844cee43657751d87b316378c3cf6fee4cc))
* deploy window parameters; complete retirement inside its window ([c27c3dd](https://github.com/lambdasistemi/singular/commit/c27c3dd8ba5aac84732067deb996abd633c88202))
* deploy window parameters; complete retirement inside its window ([1580d32](https://github.com/lambdasistemi/singular/commit/1580d32c151266f7fb342ae8548a4dc6677c7231))
* echo every register submission to Koios; gate resume on attached mode ([84d9b17](https://github.com/lambdasistemi/singular/commit/84d9b17287481f1ba1cf6df1a4b51eab335a2537))
* fund public naming lifecycles from live protocol parameters ([6ab1093](https://github.com/lambdasistemi/singular/commit/6ab1093367e00290a4b74638f03f5ef44b3137e6))
* fund public naming lifecycles from live protocol parameters ([345658d](https://github.com/lambdasistemi/singular/commit/345658df4231bc2623e77c11ba50d86add03359c))
* preserve reserved lifecycle inputs during request funding ([e4ae941](https://github.com/lambdasistemi/singular/commit/e4ae94111e02e87f766b75a220c1bad97a76c2ba))
* **release:** publish version changes and usable archive instructions ([454aec3](https://github.com/lambdasistemi/singular/commit/454aec3858f0aa029d93928f09b5c4447bf49894))
* **release:** publish version changes and usable archive instructions ([1f85239](https://github.com/lambdasistemi/singular/commit/1f85239ddb5df15b9f0d5e9acd9865ad2f02892d))
* resume a pending claim and bound confirmation polls by validity window ([4657615](https://github.com/lambdasistemi/singular/commit/46576154450dc1dab70dda92a9d9f0ea7519118d))
* resume a pending claim and bound confirmation polls by validity window ([b1c453f](https://github.com/lambdasistemi/singular/commit/b1c453f1f57197e58012c6677d657ff44ee47514))
* run the custody refusal probes before completion on devnet ([01602a4](https://github.com/lambdasistemi/singular/commit/01602a4881747464b3b83f2547e018dfe6b168d9))
* treat an unforecastable completion deadline as not-yet-passed ([5808d77](https://github.com/lambdasistemi/singular/commit/5808d77e2c19a26db605eae9dbd8aabff68c933c))


### Documentation

* **specs:** repair 122 record per audit-123 FAIL (gist link, coverage residual) ([6306c95](https://github.com/lambdasistemi/singular/commit/6306c952acf292afa656b88ddcb741c72cd3d328))
* **specs:** retroactive record for PR [#106](https://github.com/lambdasistemi/singular/issues/106) persistent deployment ([b63055c](https://github.com/lambdasistemi/singular/commit/b63055ca0f510be7deb9ba7d5376204b139a6cea))
* **specs:** retroactive record for PR [#106](https://github.com/lambdasistemi/singular/issues/106) persistent deployment ([25c99a1](https://github.com/lambdasistemi/singular/commit/25c99a11fe8442dc0189293ee830753ca5e0ac87))
* **specs:** retroactive record for PR [#109](https://github.com/lambdasistemi/singular/issues/109) rename script gate ([76105ca](https://github.com/lambdasistemi/singular/commit/76105ca6b8fa9d500a363618611b82cb7f6efc60))
* **specs:** retroactive record for PR [#109](https://github.com/lambdasistemi/singular/issues/109) rename script gate ([de8f957](https://github.com/lambdasistemi/singular/commit/de8f9577934bcca780fddd7775f81ce43de2ea7d))
* **specs:** retroactive record for PR [#112](https://github.com/lambdasistemi/singular/issues/112) representative name ([7c5618a](https://github.com/lambdasistemi/singular/commit/7c5618a0ac7759656c90a098f7c3cf56a55aafbb))
* **specs:** retroactive record for PR [#112](https://github.com/lambdasistemi/singular/issues/112) representative name ([745eaae](https://github.com/lambdasistemi/singular/commit/745eaae9a7d8f9aabdc2e46ad63ac887829b5037))
* **specs:** retroactive record for PR [#121](https://github.com/lambdasistemi/singular/issues/121) release notes ([bb06044](https://github.com/lambdasistemi/singular/commit/bb060443e8c0812a6528b98bc83b8f5f690b854d))
* **specs:** retroactive record for PR [#121](https://github.com/lambdasistemi/singular/issues/121) release notes ([9734298](https://github.com/lambdasistemi/singular/commit/97342984b40cd64dde662e92db6241fc4737c498))
* **specs:** retroactive record for PR [#122](https://github.com/lambdasistemi/singular/issues/122) lifecycle funding ([7fbbb12](https://github.com/lambdasistemi/singular/commit/7fbbb124cb7d78ba7e4f305942a02d2c96ff01ab))
* **specs:** retroactive record for PR [#122](https://github.com/lambdasistemi/singular/issues/122) lifecycle funding ([437611a](https://github.com/lambdasistemi/singular/commit/437611aab46ffdfd7fb19151b353e2ccac91c9b4))
* **specs:** speech companions for the 122 lifecycle funding record ([b8586ee](https://github.com/lambdasistemi/singular/commit/b8586ee1241fcdeb07fce5f47f9fcbbce50d05e3))

## [0.6.0](https://github.com/lambdasistemi/singular/compare/v0.5.0...v0.6.0) (2026-09-14)


### Features

* a deployment manifest, and the deploy and verify commands ([c86bd3f](https://github.com/lambdasistemi/singular/commit/c86bd3f2b4134aa78977addf8be67411d13540ab)), closes [#102](https://github.com/lambdasistemi/singular/issues/102)
* a devnet check that the attach path boots and publishes nothing ([7ab2e56](https://github.com/lambdasistemi/singular/commit/7ab2e5665106d064cf3380283899504ed02af06d)), closes [#102](https://github.com/lambdasistemi/singular/issues/102)
* a persistent deployment — manifest, verifier, deploy command ([f558d0e](https://github.com/lambdasistemi/singular/commit/f558d0e8fc916eef494fffcef09cfe2ac5582b8e))
* bind representative policies to their registry ([0a75b76](https://github.com/lambdasistemi/singular/commit/0a75b764d17f79893e64facfa79567df865f0d53))
* deploy and verify registry-bound representative policies ([d796fda](https://github.com/lambdasistemi/singular/commit/d796fdabff43be7f74045f242754f6e9423aa58f))
* derive representative names from spelling ([b4a36ea](https://github.com/lambdasistemi/singular/commit/b4a36eaf72d8a355d9048a00081a8f999c195e27))
* derive representatives from spelling and witness retirement registry ([bea5e36](https://github.com/lambdasistemi/singular/commit/bea5e36a3ce5d823575a11417b0c5da7b0ffb18c))
* the naming runners attach to a recorded deployment ([85bed5a](https://github.com/lambdasistemi/singular/commit/85bed5ae0a02ce79380de1d404d868089f30bbc3)), closes [#102](https://github.com/lambdasistemi/singular/issues/102)


### Fixes

* **ci:** keep checks out of the build gate ([279d141](https://github.com/lambdasistemi/singular/commit/279d14191c892218719235a0b031668eb28a79eb))
* **ci:** run every required check on all pull requests ([7e49825](https://github.com/lambdasistemi/singular/commit/7e49825a6c6a52dde674ef57d3052d917a923776))
* count reference scripts at every journey publisher ([acd3ab8](https://github.com/lambdasistemi/singular/commit/acd3ab8cf132c60beb51a3322ff273e57d59dd6c))
* create the trie an attaching run needs, and give the check its own chain ([be2280e](https://github.com/lambdasistemi/singular/commit/be2280efa32faec02dabdb5c9398502ad01950f0)), closes [#102](https://github.com/lambdasistemi/singular/issues/102)
* exercise registry refusal and follow accepted retirement evidence ([900936f](https://github.com/lambdasistemi/singular/commit/900936f948441c9dbbbcd48c08660bdf065c629a))
* observe confirmations and reuse registered credentials ([f0c6506](https://github.com/lambdasistemi/singular/commit/f0c65061cbd7ad33c45242e73368a1b2b0442a17))
* **offchain:** preserve reference publications when funding bootstrap ([e8079e4](https://github.com/lambdasistemi/singular/commit/e8079e4fbe25c974a8078674e1a4b4f8dddb87e3))
* preserve exact spellings when attaching to a deployment ([df655ea](https://github.com/lambdasistemi/singular/commit/df655eacbf73390617b2fe4c59849b8621469da7))
* the retract window, the staking credential, and picking a big UTxO ([b53bff7](https://github.com/lambdasistemi/singular/commit/b53bff75a3bd5176add2663a4dfac47feb70c2f5)), closes [#102](https://github.com/lambdasistemi/singular/issues/102)
* **tools:** scan sh/py files and derive the rename gate allowlist ([#108](https://github.com/lambdasistemi/singular/issues/108)) ([fc2ad9e](https://github.com/lambdasistemi/singular/commit/fc2ad9e5987b171ca33a430f5bbe170ab6423fd5))
* **tools:** scan sh/py files and derive the rename gate allowlist ([#108](https://github.com/lambdasistemi/singular/issues/108)) ([a622ff7](https://github.com/lambdasistemi/singular/commit/a622ff72d45b320509d1e35cf7b09b062fb63e31))
* verify attached request identity without a local boot ([64b0053](https://github.com/lambdasistemi/singular/commit/64b005363f1f201a4593616d4b5420bbd96590ab))
* wait to the end of the retract window, not the start ([d07296e](https://github.com/lambdasistemi/singular/commit/d07296e52e09b8f9a640631e35e7a13fc4246cf5)), closes [#102](https://github.com/lambdasistemi/singular/issues/102)


### Documentation

* distinguish Over from an unclaimed spelling ([83da8c6](https://github.com/lambdasistemi/singular/commit/83da8c6e228df7c2c19bc1d4be2bc35f1ac841e8))
* what a deployment is, and what has to travel with its manifest ([6bf33d2](https://github.com/lambdasistemi/singular/commit/6bf33d2692617b280331884ab5eaaf8ffdebf557)), closes [#102](https://github.com/lambdasistemi/singular/issues/102)

## [0.5.0](https://github.com/lambdasistemi/singular/compare/v0.4.1...v0.5.0) (2026-09-14)


### Features

* external-node mode, joiner wallet and the onboarding runbook ([dd88246](https://github.com/lambdasistemi/singular/commit/dd88246a85fb0fe45e724ab1fce5d4a99f15affc))
* external-node mode, joiner wallet and the onboarding runbook ([dfd22de](https://github.com/lambdasistemi/singular/commit/dfd22de8e7003b13bc8c72a84dbe0ea20b12bac7)), closes [#78](https://github.com/lambdasistemi/singular/issues/78)


### Fixes

* keep the docs link in-tree and drop a dep external mode retired ([e0493ce](https://github.com/lambdasistemi/singular/commit/e0493ce96274f000b06c50496dde308cf34e5590))
* **release:** carry RELEASE-COMMIT so the on-chain archive replays without a git checkout ([#91](https://github.com/lambdasistemi/singular/issues/91)) ([7bad3dc](https://github.com/lambdasistemi/singular/commit/7bad3dcc545e4a3467d45630fb2053ee3af40c20))

## [0.4.1](https://github.com/lambdasistemi/singular/compare/v0.4.0...v0.4.1) (2026-09-14)


### Fixes

* check proof-step-constructor-witnesses inventory with runner-available Bash ([b258622](https://github.com/lambdasistemi/singular/commit/b258622c63732d56cc77b06053ee7f7f245184a8))
* execute proof-step-constructor-witnesses proof variants with devnet receipts ([e7021ce](https://github.com/lambdasistemi/singular/commit/e7021cefb16a9e4a444daa6cc53ec2f989b39e38))
* execute proof-step-constructor-witnesses proof variants with devnet receipts ([6853aba](https://github.com/lambdasistemi/singular/commit/6853abaeca3e022ad96240bef58d839c8df391d3))
* replace the vendored MPF patch with upstream v2.1.0 ([8a83cd6](https://github.com/lambdasistemi/singular/commit/8a83cd6582852deda20623254eb56cd3efbacf57))
* replace the vendored MPF patch with upstream v2.1.0 ([a4e8e8f](https://github.com/lambdasistemi/singular/commit/a4e8e8ff8c61478d50ef51817f37c0a3601ae745))

## [0.4.0](https://github.com/lambdasistemi/singular/compare/v0.3.0...v0.4.0) (2026-09-13)


### Features

* bind completion burn policy to registry representative policy (intermediate, not final) ([0a691af](https://github.com/lambdasistemi/singular/commit/0a691af3c6370b319833b1166aa0fe133136d0b8))
* **conformance:** 40-row inventory with list and unit tests ([284bbc4](https://github.com/lambdasistemi/singular/commit/284bbc4920d20d17d1cb14ac33981e1a345229b7))
* **conformance:** canonical-seed-identity-tokenless-output-authentication canonical identity rows on the devnet ([619969e](https://github.com/lambdasistemi/singular/commit/619969ebc7f01154ac3fbb43e1ce0241f5a2e7e6))
* **conformance:** update-existing-key-insert-occupied-key rows with node verdicts and receipts ([f59f542](https://github.com/lambdasistemi/singular/commit/f59f5427d9e8c5c45b71768787ac87fd154f074b))
* **conformance:** blueprint-encoding-round-trip Haskell encodings vs compiled blueprint schema ([d36e992](https://github.com/lambdasistemi/singular/commit/d36e9927e770154080b3bc20444b74bf76734506))
* **conformance:** submitted-datum-byte-round-trip datum bytes survive chain round trip ([792ae19](https://github.com/lambdasistemi/singular/commit/792ae19a2b28dfaf89e49c602df3820f054ed2bd))
* **conformance:** script-parameter-application parameter application derived in Haskell ([fe7a30c](https://github.com/lambdasistemi/singular/commit/fe7a30c2864f68ca5a176dd54433c52be3ef7237))
* **conformance:** proof-step-constructor-witnesses unmarked, Fork instruments retained as finding tools ([d3e74da](https://github.com/lambdasistemi/singular/commit/d3e74da3bb84ac95402c563f1213dc4fcc7c821c))
* **conformance:** state-fields-chain-round-trip token state six fields survive None and Some ([59f7e0f](https://github.com/lambdasistemi/singular/commit/59f7e0f3b494e2495b9b638c56971795b1cccd62))
* **conformance:** executed is a receipt, not a field ([bc4af9c](https://github.com/lambdasistemi/singular/commit/bc4af9c45c2e89e686757e2baa087df48b68eae3))
* **conformance:** explicit CA/CG/CS partitions; proof-step-constructor-witnesses vector-shaped Fork retry ([07aa224](https://github.com/lambdasistemi/singular/commit/07aa22478706b1d158298bff78f961b69f32cc90))
* **conformance:** local-check receipts for blueprint-encoding-round-trip blueprint and script-parameter-application params ([5fa914c](https://github.com/lambdasistemi/singular/commit/5fa914cd61440b17ec7683e6bd290e64cfc23e2d))
* **conformance:** present-key Fork grind and devnet probe instruments ([4a5cf1c](https://github.com/lambdasistemi/singular/commit/4a5cf1c36f7ce30871b1eb6e307945bd529c40ee))
* **conformance:** receipts bind tree state and rejected txids ([d1fd8cd](https://github.com/lambdasistemi/singular/commit/d1fd8cd160d4e7a94f7943dbd07663bb3cb8cf17))
* **conformance:** spike the synthesized-src build mechanism ([995f92a](https://github.com/lambdasistemi/singular/commit/995f92a1ca93e93e0fc4d787c654f3b0a7c49cbc))
* **conformance:** the pure canonical authenticator and its policy-address-only-authentication-control control ([22afeb7](https://github.com/lambdasistemi/singular/commit/22afeb79062d23b05a6ff71909f9b299d91a7851))
* connected Over journey with bound permissionless completion (intermediate, not final) ([27e5f9a](https://github.com/lambdasistemi/singular/commit/27e5f9a34f2a96356ce319885d5d0acc282dba62))
* **coverage:** obligation gate core — discovery, manifests, three debt axes, ratchet, completion (issue [#80](https://github.com/lambdasistemi/singular/issues/80)) ([3460896](https://github.com/lambdasistemi/singular/commit/34608963e485c5b08d1e733ae6eed0fc0fd29d39))
* **coverage:** package the gate — nix app, nix-built tests, CI job with distinct results (issue [#80](https://github.com/lambdasistemi/singular/issues/80)) ([dfb5215](https://github.com/lambdasistemi/singular/commit/dfb5215b1bdc1464bd4460b655b33d7dc11d871b))
* **coverage:** strict completion check and reporting CI job ([fb654d7](https://github.com/lambdasistemi/singular/commit/fb654d7ea9688491ce2fde1e7ee9583985a2f3ba))
* E17 delivery preflight repair — consumer-witness fixtures, connected Over story, truthful archive (intermediate, not final) ([bbd81f2](https://github.com/lambdasistemi/singular/commit/bbd81f2f86c07a9963e9a6aa35c1a8457d7ba38e))
* evidence-derived hook consumer with full ledger exhibit (intermediate, not final) ([a332b6a](https://github.com/lambdasistemi/singular/commit/a332b6a517b4c31242d815028582c65abac015f0))
* fold spelling-keyed names into Active with real representatives ([46d2e25](https://github.com/lambdasistemi/singular/commit/46d2e258b854c9366b28fe85f2035897729a861c))
* LX01/N2 eval-branch controls plus 83b359f re-integration (intermediate, not final) ([80ba8ef](https://github.com/lambdasistemi/singular/commit/80ba8eff8d06cdc89fc01ae9a55369ef42226cfc))
* recover control with the committed next key on a real ledger ([f01493e](https://github.com/lambdasistemi/singular/commit/f01493ef7f6580ab512490ce273a819104a584a6))
* recovery-then-retire journeys with public full-asset reader (intermediate, not final) ([954928c](https://github.com/lambdasistemi/singular/commit/954928c7d3f0da866f00c972fc64b641ebb9982a))
* release the connected claim, recovery and permanent retirement journey ([9c4dee1](https://github.com/lambdasistemi/singular/commit/9c4dee155f8463924fc4e58b6c087e56f9b022c2))
* retire by controller or registration quorum into completion-only custody ([646cc1b](https://github.com/lambdasistemi/singular/commit/646cc1b5e986a4a2543041b1c55fb3da695bf8b6))
* sixth State field pinning the consumer with a mandatory withdrawal hook ([ff0cbd3](https://github.com/lambdasistemi/singular/commit/ff0cbd3fd20e694c9f93480576e1f4277b93be75))


### Fixes

* adopt reviewed 196-obligation coverage baseline ([d21106f](https://github.com/lambdasistemi/singular/commit/d21106f0fab62e5db4665231e59f095fc9a8039e))
* bind representative policy to registry state (E-001) ([617e434](https://github.com/lambdasistemi/singular/commit/617e43440758d779a94a2aea35aab6540ec796ec))
* carry git in on-chain release assembler closure ([ddfc4e9](https://github.com/lambdasistemi/singular/commit/ddfc4e961d530ee4e62361aabbcc730a9b9809ed))
* **ci:** enforce partial inventory using Bash builtins ([2321e1b](https://github.com/lambdasistemi/singular/commit/2321e1bbe8e45ca5b07404c8452101cb3a120e68))
* **conformance:** keep every failing script hash in refusal attribution ([3a74b5d](https://github.com/lambdasistemi/singular/commit/3a74b5d4b1886669b58119c3fe54c2466f4c4dd0))
* **conformance:** observe tree identity before creating receipts output ([b2201c3](https://github.com/lambdasistemi/singular/commit/b2201c3b2e3cd27b7ad261ee2f6a0fcbeedc5a8b))
* **conformance:** parseable workflow, speech companion, lint gate ([ca3af4a](https://github.com/lambdasistemi/singular/commit/ca3af4a2b06c68814da83fa14467bba6d0960fce))
* **coverage:** failure-safe session teardown for devnet stories ([e48de2c](https://github.com/lambdasistemi/singular/commit/e48de2c889a8670b88704c9b6cb15f4dba4d41ee))
* make folding permissionless and retraction insert-only ([bf9f42d](https://github.com/lambdasistemi/singular/commit/bf9f42db5ca420171f9f13cd892f005292a1aa7e))
* ownerless prose consistency for the operator ruling ([55dea40](https://github.com/lambdasistemi/singular/commit/55dea40d6140ed8f42372e4b787f9e3e96e8cffc))
* ownerless registry ([f3a68b1](https://github.com/lambdasistemi/singular/commit/f3a68b1bcd63119f8db79548a7d15926bf408856))
* **rebase:** merge duplicate Scripts.Data import after registry-identity rebase ([a5104c2](https://github.com/lambdasistemi/singular/commit/a5104c21e64ddca5ccc5ce4651dfd791dacb5801))
* rename tampered representative row to misnamed ([0891eb1](https://github.com/lambdasistemi/singular/commit/0891eb1c4d6c5caff4ccd495eac72a0eca4a1ad5))
* repair-batch E-001 cause, producer identity, release source binding ([fe89e68](https://github.com/lambdasistemi/singular/commit/fe89e686d6be5343a9818f470b99942a5f5589f2))
* two more ownerless prose sites ([d1fc24a](https://github.com/lambdasistemi/singular/commit/d1fc24a67b732d10320cf4decc59013d5647f9b7))


### Documentation

* **conformance:** bind measurements to the ship run ([6252912](https://github.com/lambdasistemi/singular/commit/62529127294893fa6c5020105a3f8902e190e676))
* **conformance:** bind measurements to the ship run ([b08e458](https://github.com/lambdasistemi/singular/commit/b08e458717db02a561067f8ab909957d82bc53dd))
* **conformance:** serialization boundary rows, unmarked proof-step-constructor-witnesses, workflow family step ([b6f7a51](https://github.com/lambdasistemi/singular/commit/b6f7a518cce96925aaefeeee19c81f63c335c817))
* **conformance:** numbers from the clean-tree run ([8cd9ef0](https://github.com/lambdasistemi/singular/commit/8cd9ef02d1934abf77b6f25a884145e93afc02c2))
* **conformance:** the canonical identity rows in the consumer page ([b3f4b5a](https://github.com/lambdasistemi/singular/commit/b3f4b5a8f243a72627d74bc6a0fe112ea614bb28))
* correct fold value-routing citation and owner-pinning framing ([#89](https://github.com/lambdasistemi/singular/issues/89)) ([c800023](https://github.com/lambdasistemi/singular/commit/c8000231afc32510fe9851c6727f3e0fe8961c96))
* **coverage:** bind cleanup evidence to transcripts, fix marker uniqueness ([8fcc532](https://github.com/lambdasistemi/singular/commit/8fcc532b180e367b5fcbf5616ecea76b9405dc36))
* **coverage:** correct fold_iff correspondence page ([7db148b](https://github.com/lambdasistemi/singular/commit/7db148b2c2a43a03faab056442fe0d185985a4ed))
* **coverage:** inhabit the fold_iff Insert exhibit, separate held zero-side ([30b6d03](https://github.com/lambdasistemi/singular/commit/30b6d0378e10b0b36d771d14a7505fbd6c420c91))
* **coverage:** name the candidate commit in evidence transcripts ([0aba3ae](https://github.com/lambdasistemi/singular/commit/0aba3ae7c77e4ff309703a0b12e5e3976d0369c6))
* **coverage:** qualify non-vacuity wording both directions ([062017c](https://github.com/lambdasistemi/singular/commit/062017cfecd3cf54aff9e0141ae65282efa8de1d))
* **coverage:** render fold_iff — the correspondence format under load (issue [#80](https://github.com/lambdasistemi/singular/issues/80)) ([569bfa7](https://github.com/lambdasistemi/singular/commit/569bfa700aaa63f9f4c09883a3fdfff151cf0962))
* **coverage:** show the S13d arithmetic and the empty-fold absence check ([64567dd](https://github.com/lambdasistemi/singular/commit/64567dd54fed8af19e85ca9e99e797a054940077))
* **coverage:** tasty-bdd bounded evaluation, human-correspondence view, gate README (issue [#80](https://github.com/lambdasistemi/singular/issues/80)) ([c1865d9](https://github.com/lambdasistemi/singular/commit/c1865d9900bf94986d53f12ea233fe182472106d))
* establish Lean authority in the repository constitution ([91f0053](https://github.com/lambdasistemi/singular/commit/91f005321d3678c423e1656121fb18cca06ae466))
* make Lean authority binding across implementation and releases ([ef25464](https://github.com/lambdasistemi/singular/commit/ef25464775d871e230f095740100738738647cac))


### Automation

* bind held observations and refund controls to complete evidence ([fec5ab2](https://github.com/lambdasistemi/singular/commit/fec5ab23dc25b16a6bcb1d0c19f80c03247bae2a))
* **conformance:** run the canonical-identity rows ([21246cb](https://github.com/lambdasistemi/singular/commit/21246cb51ea2305172ff0cd042b8232665effbca))
* keep conformance receipts outside the source checkout ([cd40fe5](https://github.com/lambdasistemi/singular/commit/cd40fe59cacf782287a89f3b0b2e5afe1e2571bf))
* lint jq programs with their intended variable scope ([3b749ce](https://github.com/lambdasistemi/singular/commit/3b749cec5272fb4709019d1a4333aefcb4786f8a))
* pass MPFS blueprint to recovery/retirement jobs plus truthful scope comments ([e3349f0](https://github.com/lambdasistemi/singular/commit/e3349f008cba3ef65dc1c36614e1397110b7dfbd))

## [0.3.0](https://github.com/lambdasistemi/singular/compare/v0.2.0...v0.3.0) (2026-09-11)


### Features

* author Singular's naming validators, and fix an unenforced LC04 ([330063c](https://github.com/lambdasistemi/singular/commit/330063c135f9c73438e2a4be64b1cab3352773ae))
* execute the contract's LI01 canonical initialization on a real ledger ([b23199a](https://github.com/lambdasistemi/singular/commit/b23199a651a425ed00fa46d0fdbfe8b523c8eda7))
* execute the maintenance and cancellation rows on a real ledger ([9fc92a7](https://github.com/lambdasistemi/singular/commit/9fc92a7d1e1734725e82f874a240b67b9858f1ac))
* exercise the seven wrong canonical initializations on a real ledger ([0a6f6a1](https://github.com/lambdasistemi/singular/commit/0a6f6a12fa3d0afefab1bc66236810cad2e02a79))
* implement the naming datum codec against the contract's own bytes ([5302fe6](https://github.com/lambdasistemi/singular/commit/5302fe61226f0b11372bf9c329bddc8e76c7f7bc))
* make drift between the vendored vectors and the live corpus visible ([9e7a7d9](https://github.com/lambdasistemi/singular/commit/9e7a7d9ede0db028d79cdd338baf4c48ba93a7cc))
* package the epic's on-chain work as a retrievable release ([43af209](https://github.com/lambdasistemi/singular/commit/43af209dc812f7314f335c83acf02eed153ebc0e))
* tie the applied script identities to the pinned unapplied ones ([dd9f552](https://github.com/lambdasistemi/singular/commit/dd9f55208a9343e5a8518964eac8241878006835))


### Fixes

* keep the parameter counts when regenerating the identity manifest ([925222b](https://github.com/lambdasistemi/singular/commit/925222b6f3c91f87a03f43698528a0aad74a1e9d))
* restore the newline that merged two workflow steps into one ([572182f](https://github.com/lambdasistemi/singular/commit/572182f43ec059576f7974c348f866ac9485cfcd))

## [0.2.0](https://github.com/lambdasistemi/singular/compare/v0.1.0...v0.2.0) (2026-09-10)


### Features

* add admitted Lean model and playable Singular simulation ([b23f1f7](https://github.com/lambdasistemi/singular/commit/b23f1f7c4fb9628971208d5ec80e6b647c5bacbf))
* add playable Lean-derived Singular simulation ([d5e6795](https://github.com/lambdasistemi/singular/commit/d5e679557f9301998fc640cc525e2c8b4fee364a))
* give epic 16 a runnable artifact that narrates the journey ([244c189](https://github.com/lambdasistemi/singular/commit/244c189958db44e55d41d730dca4e564e8309dc8))
* make the imported MPFS trees build and pass their devnet end-to-end ([1737f84](https://github.com/lambdasistemi/singular/commit/1737f8496d90da1d2467a8365c543db0e72bcb35))
* make the journey verify absence, liveness and a false claim ([1177f47](https://github.com/lambdasistemi/singular/commit/1177f470bc2d0fcb14381bcb5c25ffd6c6d64929))
* model Singular with admitted statements ([f1d59a7](https://github.com/lambdasistemi/singular/commit/f1d59a7ad1fbd7aeb74e1e528e7d49e391bf7c20))
* naming lifecycle and cancellation (maintenance, recovery, retirement, consumer binding) ([#35](https://github.com/lambdasistemi/singular/issues/35)) ([eb90b66](https://github.com/lambdasistemi/singular/commit/eb90b66af5f2f46552e4b4628343d7150352492d))
* naming lifecycle transitions (maintenance, recovery, retirement) + consumer scenarios ([#32](https://github.com/lambdasistemi/singular/issues/32)) ([c977ad6](https://github.com/lambdasistemi/singular/commit/c977ad67f26605af71faac389b7fa9d0a55c617e))
* observe the validators refusing forged and tampered transactions ([7abe1c3](https://github.com/lambdasistemi/singular/commit/7abe1c3527c5ddf5446686e40b60c9833caa454d))
* pin and enforce compiled script identity ([24bb301](https://github.com/lambdasistemi/singular/commit/24bb30148327f3d77fa28081938fa93feb0759d4))
* pin the proved model and its manifest in the simulator ([5efcde2](https://github.com/lambdasistemi/singular/commit/5efcde2e034b6ec3e906f20b9eb5da3cf4b18b55))
* prove the 41 model statements and gate compiled axioms ([176693e](https://github.com/lambdasistemi/singular/commit/176693ed5573e33cb99ec6a8acb8b9cce7e7a3d6))
* split the imported MPFS trees into two self-contained flakes ([f3e77cc](https://github.com/lambdasistemi/singular/commit/f3e77cccefa12d699c72cb91bf2118abc0307cb8))


### Fixes

* bind the checker to its source tree instead of its site argument ([76d4476](https://github.com/lambdasistemi/singular/commit/76d447653d2d57d62ee95b2d756ff8c5b2fb0d9d))
* cover simulator documentation in read-aloud metadata ([da3a37a](https://github.com/lambdasistemi/singular/commit/da3a37aac3e78eafcbb1d00f0abfe0d801f81d3f))
* initialize isolated CI caches in job steps ([0de7939](https://github.com/lambdasistemi/singular/commit/0de79399fd37cfe64ddffdbb7c542de064be2003))
* preserve presentation and support restricted CI browsers ([9d43347](https://github.com/lambdasistemi/singular/commit/9d43347a1078ab56c81a98945223fd04aa3c39cb))
* report each served surface's own identity evidence ([31fcde7](https://github.com/lambdasistemi/singular/commit/31fcde75242eeeaa6f813c663e0b001b2b53a6a7))
* run the devnet gate from the Nix-built binary instead of cabal ([20f88f6](https://github.com/lambdasistemi/singular/commit/20f88f6c178dc0aeb287c9be8813b9fbb56495fb))


### Documentation

* anchor application authorization to configured policy ([d27c2b6](https://github.com/lambdasistemi/singular/commit/d27c2b6b164d66c014481951259472beca7c2b2a))
* bind candidate narration to the final page sources ([5917d47](https://github.com/lambdasistemi/singular/commit/5917d470a01ecf828b6d02bc8c7024b53f8b1462))
* bind every speech companion to its page hash and gate staleness ([7878675](https://github.com/lambdasistemi/singular/commit/78786757146faf96d0fe5bb2c2155c2dc7abcd9c))
* bind every speech companion to its page hash and gate staleness ([fec14fb](https://github.com/lambdasistemi/singular/commit/fec14fb8848bdb3f35fa09fbd3c15678b5ed84cd))
* bind Insert and Withdraw to application action tokens ([1c30484](https://github.com/lambdasistemi/singular/commit/1c30484c1840994ee83a06b53c92a1daabf340a8))
* bind published model evidence to the shipped candidate artifacts ([f03eac8](https://github.com/lambdasistemi/singular/commit/f03eac8ef27a5fe812f708f52d4f6795a3eb8fbe))
* compare MPFS and separate the reuse layers ([8f83ffe](https://github.com/lambdasistemi/singular/commit/8f83ffeca383e9a1c668c7d2fbecda97b0fafc36))
* compare MPFS and separate the reuse layers ([ffdb6e7](https://github.com/lambdasistemi/singular/commit/ffdb6e7c2ce015ef2ba69642f403062a13114a57))
* complete action-token custody and cancellation description ([ac52fa5](https://github.com/lambdasistemi/singular/commit/ac52fa545bbf4aaf3cb9fbd1d7c8445d8d709663))
* define certified registry and naming demonstration ([fac38e6](https://github.com/lambdasistemi/singular/commit/fac38e643aa5d93f5bb6bb88acd9b9dd5b78e66f))
* deliver MkDocs site with pinned Nix checks and previews ([06553e4](https://github.com/lambdasistemi/singular/commit/06553e484de98bb09ccbb33a6fade2356657b3ee))
* derive draft registry protocol requirements ([c0eb958](https://github.com/lambdasistemi/singular/commit/c0eb9584ce892aad1cd10b4f7040da820ac8b4c8))
* derive witness and naming conformance obligations ([bb54e02](https://github.com/lambdasistemi/singular/commit/bb54e02fff2e8a54a4055629872d014362551f9c))
* distinguish action approval from Singular admission ([311b6b4](https://github.com/lambdasistemi/singular/commit/311b6b41d1b80e070678af5ba0e3813682fcaffa))
* distinguish scoped approval reuse from replay ([c1f3410](https://github.com/lambdasistemi/singular/commit/c1f3410be73873eacd2709882b493b0cbea0c703))
* explain certified requests and NFT custody ([da73019](https://github.com/lambdasistemi/singular/commit/da7301973bb4c88930163b562ec3346fe5022b95))
* explain net minting and token movement boundaries ([65fdf74](https://github.com/lambdasistemi/singular/commit/65fdf745a1b6cdd9845e1fcc7fe4ca8d2e25e842))
* ground protocol boundaries and add naming walkthrough ([606239f](https://github.com/lambdasistemi/singular/commit/606239f6ce854098242247e5ea93f64508f81062))
* leave request issuer composition explicit in draft spec ([00f8e4c](https://github.com/lambdasistemi/singular/commit/00f8e4cfa52c2b6c6e7751710261d6d3900ff863))
* point simulator CTAs at the playable GitHub Pages URL ([3469efa](https://github.com/lambdasistemi/singular/commit/3469efa2b8c7fb1ccc721d9ab0d1138e87b8751f))
* present the design through stories and diagrams and gate it ([40aa6fc](https://github.com/lambdasistemi/singular/commit/40aa6fc0c1a79c324f7562f585d57614d8014261))
* present the design through stories and diagrams and gate it ([f37a538](https://github.com/lambdasistemi/singular/commit/f37a538fff104f6e32dae1ec6022ffc76c5b5bae))
* qualify policy invocation and date source comparison ([2d867f2](https://github.com/lambdasistemi/singular/commit/2d867f27c2ab8d776db6ec77d81c4adb0a4d1e84))
* quote flowchart edge labels and reflow the tall diagrams ([82e6d9b](https://github.com/lambdasistemi/singular/commit/82e6d9be3afa59eb08c4235f900d58b379c43654))
* read prior art on the reuse axis and separate the retirement modes ([d69a2fa](https://github.com/lambdasistemi/singular/commit/d69a2fae011e5f24951d595c34d88f9c34931b0f))
* remove a statement separator from a sequence message ([f60f2a4](https://github.com/lambdasistemi/singular/commit/f60f2a40ac9b250e7fcbd19523af2342138a9709))
* repair README/docs links with candidate-bound evidence and served-route verification ([4169662](https://github.com/lambdasistemi/singular/commit/41696628105ea12610251ce8f2ac759e5e985889))
* report the proved statement surface ([a1d5fc2](https://github.com/lambdasistemi/singular/commit/a1d5fc2ff282a940d5fcaa98e509ab4ba09a48bb))
* serve the pinned Mermaid from the site and forbid external resources ([d806d93](https://github.com/lambdasistemi/singular/commit/d806d932b821b1ce0925c612da484ac439ad90cb))
* specify application action assets for Insert and Withdraw ([3acbe36](https://github.com/lambdasistemi/singular/commit/3acbe36012a85d5e342e60dd9e2a49a9ffab6fcb))
* specify live README and documentation link repair ([f00b580](https://github.com/lambdasistemi/singular/commit/f00b5800024dcc5dfe6d2a64404fed3157ee81d0))
* verify published bytes through a dedicated Nix app ([240499e](https://github.com/lambdasistemi/singular/commit/240499e462174bb3fa63d10240743f0b368d155f))


### Automation

* execute browser checks and realize the complete build gate ([2702a1f](https://github.com/lambdasistemi/singular/commit/2702a1fc881976e51f0950e14c46bf7f3cb74fa3))
* gate the documentation development shell build ([9d410d3](https://github.com/lambdasistemi/singular/commit/9d410d33ab6f30d4935175258c83991e490bf8a4))
* prepare comment-free documentation releases and tagged artifacts ([b0bc6bf](https://github.com/lambdasistemi/singular/commit/b0bc6bff2e20d56eb443fe0c358b7509403d01b9))

## 0.1.0 (2026-09-09)


### Features

* add admitted Lean model and playable Singular simulation ([b23f1f7](https://github.com/lambdasistemi/singular/commit/b23f1f7c4fb9628971208d5ec80e6b647c5bacbf))
* add playable Lean-derived Singular simulation ([d5e6795](https://github.com/lambdasistemi/singular/commit/d5e679557f9301998fc640cc525e2c8b4fee364a))
* model Singular with admitted statements ([f1d59a7](https://github.com/lambdasistemi/singular/commit/f1d59a7ad1fbd7aeb74e1e528e7d49e391bf7c20))
* pin the proved model and its manifest in the simulator ([5efcde2](https://github.com/lambdasistemi/singular/commit/5efcde2e034b6ec3e906f20b9eb5da3cf4b18b55))
* prove the 41 model statements and gate compiled axioms ([176693e](https://github.com/lambdasistemi/singular/commit/176693ed5573e33cb99ec6a8acb8b9cce7e7a3d6))


### Fixes

* cover simulator documentation in read-aloud metadata ([da3a37a](https://github.com/lambdasistemi/singular/commit/da3a37aac3e78eafcbb1d00f0abfe0d801f81d3f))
* initialize isolated CI caches in job steps ([0de7939](https://github.com/lambdasistemi/singular/commit/0de79399fd37cfe64ddffdbb7c542de064be2003))
* preserve presentation and support restricted CI browsers ([9d43347](https://github.com/lambdasistemi/singular/commit/9d43347a1078ab56c81a98945223fd04aa3c39cb))


### Documentation

* anchor application authorization to configured policy ([d27c2b6](https://github.com/lambdasistemi/singular/commit/d27c2b6b164d66c014481951259472beca7c2b2a))
* bind candidate narration to the final page sources ([5917d47](https://github.com/lambdasistemi/singular/commit/5917d470a01ecf828b6d02bc8c7024b53f8b1462))
* bind every speech companion to its page hash and gate staleness ([7878675](https://github.com/lambdasistemi/singular/commit/78786757146faf96d0fe5bb2c2155c2dc7abcd9c))
* bind every speech companion to its page hash and gate staleness ([fec14fb](https://github.com/lambdasistemi/singular/commit/fec14fb8848bdb3f35fa09fbd3c15678b5ed84cd))
* bind Insert and Withdraw to application action tokens ([1c30484](https://github.com/lambdasistemi/singular/commit/1c30484c1840994ee83a06b53c92a1daabf340a8))
* compare MPFS and separate the reuse layers ([8f83ffe](https://github.com/lambdasistemi/singular/commit/8f83ffeca383e9a1c668c7d2fbecda97b0fafc36))
* compare MPFS and separate the reuse layers ([ffdb6e7](https://github.com/lambdasistemi/singular/commit/ffdb6e7c2ce015ef2ba69642f403062a13114a57))
* complete action-token custody and cancellation description ([ac52fa5](https://github.com/lambdasistemi/singular/commit/ac52fa545bbf4aaf3cb9fbd1d7c8445d8d709663))
* define certified registry and naming demonstration ([fac38e6](https://github.com/lambdasistemi/singular/commit/fac38e643aa5d93f5bb6bb88acd9b9dd5b78e66f))
* deliver MkDocs site with pinned Nix checks and previews ([06553e4](https://github.com/lambdasistemi/singular/commit/06553e484de98bb09ccbb33a6fade2356657b3ee))
* derive draft registry protocol requirements ([c0eb958](https://github.com/lambdasistemi/singular/commit/c0eb9584ce892aad1cd10b4f7040da820ac8b4c8))
* derive witness and naming conformance obligations ([bb54e02](https://github.com/lambdasistemi/singular/commit/bb54e02fff2e8a54a4055629872d014362551f9c))
* distinguish action approval from Singular admission ([311b6b4](https://github.com/lambdasistemi/singular/commit/311b6b41d1b80e070678af5ba0e3813682fcaffa))
* distinguish scoped approval reuse from replay ([c1f3410](https://github.com/lambdasistemi/singular/commit/c1f3410be73873eacd2709882b493b0cbea0c703))
* explain certified requests and NFT custody ([da73019](https://github.com/lambdasistemi/singular/commit/da7301973bb4c88930163b562ec3346fe5022b95))
* explain net minting and token movement boundaries ([65fdf74](https://github.com/lambdasistemi/singular/commit/65fdf745a1b6cdd9845e1fcc7fe4ca8d2e25e842))
* ground protocol boundaries and add naming walkthrough ([606239f](https://github.com/lambdasistemi/singular/commit/606239f6ce854098242247e5ea93f64508f81062))
* leave request issuer composition explicit in draft spec ([00f8e4c](https://github.com/lambdasistemi/singular/commit/00f8e4cfa52c2b6c6e7751710261d6d3900ff863))
* present the design through stories and diagrams and gate it ([40aa6fc](https://github.com/lambdasistemi/singular/commit/40aa6fc0c1a79c324f7562f585d57614d8014261))
* present the design through stories and diagrams and gate it ([f37a538](https://github.com/lambdasistemi/singular/commit/f37a538fff104f6e32dae1ec6022ffc76c5b5bae))
* qualify policy invocation and date source comparison ([2d867f2](https://github.com/lambdasistemi/singular/commit/2d867f27c2ab8d776db6ec77d81c4adb0a4d1e84))
* quote flowchart edge labels and reflow the tall diagrams ([82e6d9b](https://github.com/lambdasistemi/singular/commit/82e6d9be3afa59eb08c4235f900d58b379c43654))
* read prior art on the reuse axis and separate the retirement modes ([d69a2fa](https://github.com/lambdasistemi/singular/commit/d69a2fae011e5f24951d595c34d88f9c34931b0f))
* remove a statement separator from a sequence message ([f60f2a4](https://github.com/lambdasistemi/singular/commit/f60f2a40ac9b250e7fcbd19523af2342138a9709))
* report the proved statement surface ([a1d5fc2](https://github.com/lambdasistemi/singular/commit/a1d5fc2ff282a940d5fcaa98e509ab4ba09a48bb))
* serve the pinned Mermaid from the site and forbid external resources ([d806d93](https://github.com/lambdasistemi/singular/commit/d806d932b821b1ce0925c612da484ac439ad90cb))
* specify application action assets for Insert and Withdraw ([3acbe36](https://github.com/lambdasistemi/singular/commit/3acbe36012a85d5e342e60dd9e2a49a9ffab6fcb))
* verify published bytes through a dedicated Nix app ([240499e](https://github.com/lambdasistemi/singular/commit/240499e462174bb3fa63d10240743f0b368d155f))


### Automation

* execute browser checks and realize the complete build gate ([2702a1f](https://github.com/lambdasistemi/singular/commit/2702a1fc881976e51f0950e14c46bf7f3cb74fa3))
* gate the documentation development shell build ([9d410d3](https://github.com/lambdasistemi/singular/commit/9d410d33ab6f30d4935175258c83991e490bf8a4))
* prepare comment-free documentation releases and tagged artifacts ([b0bc6bf](https://github.com/lambdasistemi/singular/commit/b0bc6bff2e20d56eb443fe0c358b7509403d01b9))
