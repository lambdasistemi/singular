# One-shot configuration token: the state script and the application stop depending on each other

Issue: https://github.com/lambdasistemi/singular/issues/855

## Story

As the creator of a registry, I spend a seed and, in the same transaction,
mint one configuration token under a policy parameterised by that seed. The
token sits in an output nobody can spend, and its datum records the state
policy, the application policy and the registry's terms. The state script and
the application are each parameterised by the configuration policy id alone,
so neither is parameterised by the other and no validator rebuilds or hashes
another script's bytes.

As anyone folding registrations or booking a request later, I add the
configuration output as a reference input. The state script learns which
application policy approves its changes from that record, and the application
learns the state policy and the terms from it.

As a reader checking a registry, I start from the configuration policy id
(computed off chain from the seed), find the one output holding its token, and
read both script identities from it.

## Requirements

- **configuration-policy-one-shot**: the configuration policy is parameterised
  by the seed only. It mints only in a transaction that spends the seed, exactly
  one token under its own id, placed in exactly one output at an address whose
  spending always fails, holding that token and ADA only, with a configuration
  record as its inline datum. Every other mint or burn under it is refused.
- **configuration-record-unspendable**: an output holding the configuration
  token is never spent, so the record never changes.
- **scripts-parameterised-by-configuration-policy**: the state script and the
  application are parameterised by the configuration policy id and nothing else
  registry-specific; neither identity is derived from the other.
- **own-entry-checked-at-creation**: in the creation transaction the record
  names a state policy and an application policy; each of those scripts runs
  and accepts only if its own entry equals its own policy id, as read from its
  script context. No script compares another script's hash.
- **genuine-record-by-token**: every later read of the record (folds, bookings,
  the reader) takes the reference input holding the one configuration token
  under the configuration policy id. A record presented in any other output,
  whatever its datum, is not the record.
- **state-learns-application-from-record**: a fold accepts approvals only under
  the application policy the genuine record names.
- **application-learns-state-and-terms-from-record**: the application's
  creation and booking checks take the state policy and the terms from the
  genuine record.

## Model position

Outside until the Lean model change lands: this ticket changes the model first.
The governing models are `models/singular-application-held` (state script,
genesis, fold, reader) and `models/open-datum-application-held` (the open-datum
application's creation and booking checks).

## Order

1. The Lean model and its restated theorems, reviewed before any validator or
   off-chain change.
2. The state script and the genesis on the model.
3. The open-datum application on the model; its binding becomes enforced.
4. What the KERI application needs, listed for that repository
   (https://github.com/lambdasistemi/cardano-keri/issues/698).

## Cost accepted

Every script is specific to one registry: no reference script is shared
across registries. Each booking and fold carries one more reference input.
Existing registries are not migrated; the change applies to new registries.
