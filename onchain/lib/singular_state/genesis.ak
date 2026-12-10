//// Genesis of a registry: its state, its locator and its configuration.
////
//// ## Responsibility
//// The decision sites of the model's `genesis`: one function per guard, and
//// `genesis`, which conjoins them for the mint handler of the state script.
////
//// ## Dependencies
//// `singular_state/state` for recognition and the mint comparison;
//// `singular_state/preimage` for the state, locator and configuration names.
////
//// ## Assumptions
//// The ledger runs the mint handler only when the state policy is among the
//// minted policies, and spends an input at most once. The state script takes
//// no parameter: its hash is the policy the handler runs under.
////
//// ## Invariants
//// A registry is created only by spending its seed once, opened with an
//// application of 28 bytes that is not the state script, minting exactly one
//// state token and one locator token under the state policy and nothing else,
//// into exactly one recognised state output with the empty root and exactly
//// one locator output that records the seed and the application, and with the
//// application's configuration token for the registry minted once.

use aiken/collection/list
use aiken/merkle_patricia_forestry.{empty, root}
use aiken/primitive/bytearray
use cardano/assets.{PolicyId, Value, policies, quantity_of}
use cardano/transaction.{
  Datum, InlineDatum, Input, Output, OutputReference, Transaction,
}
use singular_state/preimage.{
  RegistryIdentity, configuration_token_name, locator_token_name,
  state_token_name,
}
use singular_state/state.{
  LocatorDatum, StateDatum, locator_shape, policy_delta, recognize_state,
}

/// The redeemer of the state policy: the genesis of a registry opened with an
/// application, or a mint that belongs to a fold, whose spend handler decides
/// it.
pub type StateMint {
  Genesis { seed: OutputReference, application: PolicyId }
  Folded
}

/// The registry created by spending `seed` and opened with `application`
/// under `state_policy`.
pub fn registry_identity(
  state_policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
) -> RegistryIdentity {
  RegistryIdentity {
    policy: state_policy,
    name: state_token_name(seed, application),
  }
}

/// Model guard `genesisSeed`: the seed is spent by exactly one input.
pub fn genesis_seed(seed: OutputReference, inputs: List<Input>) -> Bool {
  list.count(inputs, fn(input) { input.output_reference == seed }) == 1
}

/// Model guard `genesisInvocation`: the state policy is among the minted
/// policies.
pub fn genesis_invocation(state_policy: PolicyId, mint: Value) -> Bool {
  list.has(policies(mint), state_policy)
}

/// Model guard `genesisApplicationFormed`: the application is a script hash of
/// 28 bytes.
pub fn genesis_application_formed(application: PolicyId) -> Bool {
  bytearray.length(application) == 28
}

/// Model guard `genesisApplicationDistinct`: the application is not the state
/// script itself.
pub fn genesis_application_distinct(
  state_policy: PolicyId,
  application: PolicyId,
) -> Bool {
  application != state_policy
}

/// Model guard `genesisMint`: the whole state-policy mint is exactly one state
/// token named from the seed and the application, and one locator token named
/// from that registry.
pub fn genesis_mint(
  state_policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
  mint: Value,
) -> Bool {
  let registry = registry_identity(state_policy, seed, application)
  policy_delta(
    mint,
    state_policy,
    [Pair(registry.name, 1), Pair(locator_token_name(registry), 1)],
  )
}

/// The outputs that carry the state token named from `seed` and
/// `application`.
pub fn state_candidates(
  state_policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
  outputs: List<Output>,
) -> List<Output> {
  let name = state_token_name(seed, application)
  list.filter(
    outputs,
    fn(output) { quantity_of(output.value, state_policy, name) > 0 },
  )
}

/// The outputs that carry the locator token of the registry created from
/// `seed` and `application`.
pub fn locator_candidates(
  state_policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
  outputs: List<Output>,
) -> List<Output> {
  let name =
    locator_token_name(registry_identity(state_policy, seed, application))
  list.filter(
    outputs,
    fn(output) { quantity_of(output.value, state_policy, name) > 0 },
  )
}

/// Model guard `genesisOutput`: exactly one candidate, and it is a
/// recognised state.
pub fn genesis_output(
  state_policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
  candidates: List<Output>,
) -> Bool {
  and {
    list.length(candidates) == 1,
    list.all(
      candidates,
      fn(output) { recognize_state(state_policy, seed, application, output) },
    ),
  }
}

/// Model guard `genesisEmpty`: every candidate carries the empty root.
pub fn genesis_empty(candidates: List<Output>) -> Bool {
  list.all(candidates, fn(output) { output.datum == empty_root_datum })
}

const empty_root_datum: Datum = InlineDatum(StateDatum { root: root(empty) })

/// Model guard `genesisLocatorOutput`: exactly one output carries the locator
/// token, and it holds the token alone at the state script with no stake
/// credential.
pub fn genesis_locator_output(
  state_policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
  locators: List<Output>,
) -> Bool {
  let name =
    locator_token_name(registry_identity(state_policy, seed, application))
  and {
    list.length(locators) == 1,
    list.all(locators, fn(output) { locator_shape(state_policy, name, output) }),
  }
}

/// Model guard `genesisLocatorDatum`: every locator output records the seed and
/// the application.
pub fn genesis_locator_datum(
  seed: OutputReference,
  application: PolicyId,
  locators: List<Output>,
) -> Bool {
  list.all(
    locators,
    fn(output) { output.datum == locator_datum(seed, application) },
  )
}

/// The inline datum a locator carries.
pub fn locator_datum(seed: OutputReference, application: PolicyId) -> Datum {
  InlineDatum(LocatorDatum { seed, application })
}

/// Model guard `genesisConfiguration`: the application's configuration token
/// for the registry is minted once.
pub fn genesis_configuration(
  state_policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
  mint: Value,
) -> Bool {
  let registry = registry_identity(state_policy, seed, application)
  quantity_of(mint, application, configuration_token_name(registry)) == 1
}

/// The model's `genesis` for the state script `state_policy`.
pub fn genesis(
  seed: OutputReference,
  application: PolicyId,
  state_policy: PolicyId,
  tx: Transaction,
) -> Bool {
  let candidates = state_candidates(state_policy, seed, application, tx.outputs)
  let locators = locator_candidates(state_policy, seed, application, tx.outputs)
  and {
    genesis_seed(seed, tx.inputs),
    genesis_invocation(state_policy, tx.mint),
    genesis_application_formed(application),
    genesis_application_distinct(state_policy, application),
    genesis_mint(state_policy, seed, application, tx.mint),
    genesis_output(state_policy, seed, application, candidates),
    genesis_empty(candidates),
    genesis_locator_output(state_policy, seed, application, locators),
    genesis_locator_datum(seed, application, locators),
    genesis_configuration(state_policy, seed, application, tx.mint),
  }
}
