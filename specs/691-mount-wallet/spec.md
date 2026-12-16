# Mount the shared wallet command tree (issue 691)

Issue: https://github.com/lambdasistemi/singular/issues/691

Model position: Below. The change moves the command-line surface that signs
and submits already-built bundles to a shared library. No transaction law,
validator, registry fold or Lean definition changes. Registry writes keep
building the same transactions; only the signer and submitter they call, and
where their network and provider settings come from, change.

## User stories

- As a Singular user, I run `singular wallet create|address|sign|submit|send`
  and get exactly the commands, flags, environment variables, configuration
  keys, help text and exit statuses of `cwt`, because they are the same tree.
- As a Singular user, I submit a signed bundle with `singular wallet submit`;
  `singular submit` is refused as an unknown command.
- As a Singular user, I pay ada on a development chain with
  `singular wallet send` and see the payment confirmed.
- As an operator, `singular --version` tells me the wallet library version and
  commit inside this program, next to Singular's own.
- As an operator with an old shell, a removed setting name that is still set
  (`SINGULAR_KOIOS_URL`, `SINGULAR_KOIOS_TOKEN_FILE`, `SINGULAR_NETWORK_MAGIC`,
  their flags, the `singular.json` network and provider keys) makes the command
  refuse, naming the setting, instead of being silently ignored.
- As a registry writer, `singular` registry commands read network, provider and
  vault from the wallet library's shared settings; registry-only settings
  (registry, state, trace, blueprint and similar) stay Singular's own.
- As a cardano-keri maintainer, the library surface ckeri uses for registry
  writes (staging, journal, signer and submitter hooks) remains importable;
  the PR lists every export removed that a downstream program imported.

## Requirements

- wallet-tree-mounted-unchanged: `singular wallet <command> --help` equals
  `cwt <command> --help` once the invocation text is replaced.
- top-level-submit-removed: `singular submit …` exits as an unknown command.
- version-names-wallet-library: `singular --version` prints the wallet library
  version and commit it was built against.
- removed-setting-refused-by-name: each removed setting name, when present,
  makes every command refuse with a message naming it.
- shared-settings-only: network, provider and vault are read only through the
  wallet library's settings; no Koios access outside provider construction.
- bundle-profile-v1: the bundle reader accepts an absent `stateToken`, accepts
  a wrapped witness on input, and its envelope error names both accepted
  labels.
- wallet-exit-table: the wallet commands exit with the wallet library's table.
- registry-writes-preserved: registry writes keep their own staging, journal
  and session evidence and call the wallet library's signer and submitter
  through haskell-lockness.
- replaced-code-deleted: the modules named in the issue are deleted in the
  same diff, with their help and declarations.
- devnet-send-leg: a hosted devnet journey runs `singular wallet send`, beside
  sign and submit, through this program's mount.
- docs-follow: the wallet documentation page is the generated
  cardano-wallet-tools page included unchanged; runbooks and the agent skill
  say `singular wallet submit`.

## Out of scope

FIDO2 signing (cardano-wallet-tools issue 21). The open-datum program keeps its
own command set; it follows only what the shared Singular libraries change.
