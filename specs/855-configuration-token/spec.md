# A generic state script: the application names the state program, the state token's name commits the application

Issue: https://github.com/lambdasistemi/singular/issues/855

## Story

As the creator of a registry, I spend a seed and, in one transaction, the
generic state script (hash S) mints the registry's state token and its locator
token, and the application (hash P, parameterised by S) mints the registry's
configuration token. The state token's name is the hash of `State { seed, P }`,
so the registry identity (S, state name) commits to its application. The state
script checks that P's configuration token for this registry is minted once; P
checks that the state token is minted once under exactly S with the name it
derives from the spent seed and its own hash. Three outputs result: the state
(empty root), the locator (the seed and P, never spent) and the configuration
(the terms, never spent).

As anyone folding registrations later, I spend the state output with the seed
and P in the redeemer; the state script hashes `State { seed, P }`, compares it
with the token on the very input it spends, and accepts approvals only under P.

As a reader, I pin S and P for my network and release. From the registry
identity I find the locator, check that `State { seed, P }` hashes to the state
name and that P is the pinned one, find the configuration created in the same
transaction, and read the root from the state. A missing or ambiguous output
means the registry cannot be verified. No script hash is recomputed.

## Requirements

- **state-script-generic**: the state script takes no parameter. Its hash S is
  a constant of the Singular release, the same for every registry and every
  application.
- **application-names-state-program**: an application is parameterised by S.
  At registry creation it accepts only if the seed is spent and the state token
  is minted once under exactly S, with the name derived from the spent seed and
  its own policy.
- **state-name-commits-application**: the state token's name is the hash of the
  typed preimage `State { seed, application }` (constructor 0). The registry
  identity is (S, state name); every other name derives from it.
- **locator**: a locator token, named from `Locator { registry }` (constructor
  5, appended; other constructors unchanged), is minted at genesis under S into
  an output carrying the spent seed and the application. The state script never
  spends it.
- **genesis-mints-state-locator-configuration**: genesis accepts only if the
  seed is spent; the application is 28 bytes and is not S; the whole S mint is
  the state token and the locator, one each; exactly one state output (empty
  root) and one locator output, each holding only its token, at S with no stake
  credential and an inline datum; and the application's configuration token for
  this registry is minted once.
- **spend-only-opened-state**: the state script's spend accepts only an input
  that holds the opened state token at its own output reference with a state
  datum; it refuses the locator and any other input, including beside a valid
  fold.
- **fold-under-opened-application**: a fold opens the state name with the seed
  and application of its redeemer against the token on its own input, accepts
  approvals only under that application, mints and burns only identifier tokens
  under S, and continues the state at the same full address, no stake
  credential.
- **open-datum-creation-binding**: the open-datum application's creation checks
  the seed spent, the state token minted once under S with its derived name,
  and the configuration token minted once into an output holding only it, at P,
  no stake credential, inline; its spend refuses a configuration record
  explicitly.
- **reader-verifies-locator**: the reader pins S and P, verifies the locator's
  opening against the state name, takes the configuration from the same
  creation transaction, and refuses missing or ambiguous outputs as
  unverifiable.
- **no-hash-of-script-bytes**: no validator rebuilds or hashes another script's
  bytes; each compares a policy id with a parameter, its own id, a redeemer
  value it hashes into a token name, or a datum field.

Considered and not chosen: the application as a state datum field (every fold
carries it, and active tokens would not commit to the application); the
application's mint at genesis as the only binding (any unrelated mint by the
same policy satisfies it).

## Model position

Outside until the Lean model change lands: this ticket changes the model first.
The governing models are `models/singular-application-held` (state script,
genesis, fold, reader) and `models/open-datum-application-held` (the open-datum
application's creation and booking checks).

## Order

1. The Lean model and its restated theorems, reviewed before any validator or
   off-chain change.
2. The state script and its genesis, then the open-datum application, then the
   off-chain builders, each to the model, with compiled-validator tests for the
   refusals the model proves (a locator spent beside a valid fold, a wrong
   opening, a missing configuration mint).
3. What the KERI application and its per-registry scripts need, listed for
   that repository
   (https://github.com/lambdasistemi/cardano-keri/issues/698).

## Cost accepted

Every script hash and every token name changes, so the change applies to new
registries only; existing registries are not migrated. The state script is
shared across registries and applications, so one transaction creates at most
one registry or folds one registry under S. Each registry locks about 1.5 ADA
more for its locator, for as long as the chain exists.
