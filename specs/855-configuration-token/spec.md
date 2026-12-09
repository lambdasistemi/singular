# A generic state script: the application names the state program, the state token names the application

Issue: https://github.com/lambdasistemi/singular/issues/855

## Story

As the creator of a registry, I spend a seed and, in the same transaction, the
generic state script mints the registry's state token and the application I
chose mints too. The state token is named by the hash of the seed and that
application, and the state output starts with the empty root. The state script
checks that the application it names is minting in this transaction; the application, which carries the state script's
hash as its only Singular-specific parameter, checks that the state token is
minted under exactly that hash.

As anyone folding registrations later, I spend the state output and give the
seed and the application in the redeemer; the state script checks that their
hash is the state token's name and accepts approvals only under that
application. The continuing state holds the same token, so the application
never changes.

As a reader checking a registry, I compare the state token's policy with the
state script hash published with the Singular release, and derive the expected
state token name from the seed and the application hash published for that
release. No script hash is recomputed.

## Requirements

- **state-script-generic**: the state script takes no parameter. Its hash is a
  constant of the Singular release, the same for every registry and every
  application.
- **application-names-state-program**: an application is parameterised by the
  state script hash. At registry creation it accepts only if the state token is
  minted under exactly that hash.
- **state-token-names-application**: the state token's name is the hash of the
  seed and the application policy. The state datum is the root only. A datum
  field holding the application was considered and not chosen.
- **genesis-checks-named-application-mints**: genesis accepts only if the
  application bound into the new state token's name is minting in the same
  transaction.
- **fold-approvals-under-named-application**: a fold accepts only a redeemer
  whose seed and application hash to the state token's name, and checks
  approvals, pairing and burns only under that application.
- **no-hash-inside-a-validator**: no validator rebuilds or hashes another
  script's bytes; each compares a policy id with a parameter or its own id. The
  one hash a fold computes is over public data (the seed and the application
  policy), never over script bytes.
- **open-datum-binding-enforced**: the open-datum application's creation check
  enforces the state hash it is parameterised with, instead of stating the
  binding as an assumption.

## Model position

Outside until the Lean model change lands: this ticket changes the model first.
The governing models are `models/singular-application-held` (state script,
genesis, fold, reader) and `models/open-datum-application-held` (the open-datum
application's creation and booking checks).

## Order

1. The Lean model and its restated theorems, reviewed before any validator or
   off-chain change.
2. The state script and its genesis, then the open-datum application, then the
   off-chain builders, each to the model.
3. What the KERI application and its per-registry scripts need, listed for
   that repository
   (https://github.com/lambdasistemi/cardano-keri/issues/698).

## Cost accepted

Every script hash changes, so the change applies to new registries only;
existing registries are not migrated. The state script becomes shareable across
registries and applications.
