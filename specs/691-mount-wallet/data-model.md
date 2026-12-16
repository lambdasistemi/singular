# Data model

- Singular wallet mount: a `WalletMount` record; only `mountInvocation` and
  host-name additions are Singular's choice.
- Removed setting: name (flag, environment variable or configuration key) and
  the refusal message naming it. The set is exactly the issue's list.
- Bundle v1 profile: envelope label (two accepted), optional `stateToken`,
  witness either plain or wrapped on input.
- Version text: Singular version and commit, wallet library version and commit.
