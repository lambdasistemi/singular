//// Shared fixtures of the Singular state validator tests.
////
//// Every expected token name is obtained from `state_token_name`, the
//// producer, at run time. The seeds differ in the transaction id, in the
//// output index, and in the high byte of the output index, so no two of them
//// agree on any part a name could be taken from.

use aiken/builtin
use aiken/fuzz
use aiken/merkle_patricia_forestry.{empty, root}
use cardano/address.{from_script, from_verification_key}
use cardano/assets.{AssetName, PolicyId, Value, add, from_asset, from_lovelace}
use cardano/transaction.{
  Datum, InlineDatum, Input, NoDatum, Output, OutputReference, Transaction,
}
use singular_state/genesis.{locator_datum, registry_identity}
use singular_state/preimage.{
  RegistryIdentity, configuration_token_name, locator_token_name,
  state_token_name,
}
use singular_state/state.{StateDatum}

pub const application_policy: PolicyId =
  #"a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9"

pub const state_policy: PolicyId =
  #"5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"

pub const other_script: PolicyId =
  #"6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b6b"

pub const other_policy: PolicyId =
  #"7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c7c"

const transaction_a: ByteArray =
  #"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

const transaction_b: ByteArray =
  #"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

pub const seed_a: OutputReference =
  OutputReference { transaction_id: transaction_a, output_index: 0 }

pub const seed_b: OutputReference =
  OutputReference { transaction_id: transaction_a, output_index: 1 }

pub const seed_c: OutputReference =
  OutputReference { transaction_id: transaction_b, output_index: 0 }

pub const seed_d: OutputReference =
  OutputReference { transaction_id: transaction_a, output_index: 256 }

/// Four seeds, pairwise different in every part.
pub const seeds: List<OutputReference> = [seed_a, seed_b, seed_c, seed_d]

/// The datum genesis must write: the root of the empty trie.
pub const empty_root_datum: Datum =
  InlineDatum(StateDatum { root: root(empty) })

pub fn root_datum(root: ByteArray) -> Datum {
  InlineDatum(StateDatum { root })
}

/// The state token name of the registry created by spending `seed` and opened
/// with the application of these fixtures.
pub fn state_name(seed: OutputReference) -> AssetName {
  state_token_name(seed, application_policy)
}

/// The registry created by spending `seed` under `policy`, opened with the
/// application of these fixtures.
pub fn registry_of_seed(
  policy: PolicyId,
  seed: OutputReference,
) -> RegistryIdentity {
  registry_identity(policy, seed, application_policy)
}

pub fn token_value(policy: PolicyId, name: AssetName, quantity: Int) -> Value {
  from_lovelace(2_000_000) |> add(policy, name, quantity)
}

/// The state output genesis writes for `seed` opened with `application`.
pub fn state_output_for(
  policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
) -> Output {
  Output {
    address: from_script(policy),
    value: token_value(policy, state_token_name(seed, application), 1),
    datum: empty_root_datum,
    reference_script: None,
  }
}

/// The state output genesis writes for `seed`.
pub fn genuine_output(policy: PolicyId, seed: OutputReference) -> Output {
  state_output_for(policy, seed, application_policy)
}

/// The locator output genesis writes for `seed` opened with `application`: its
/// token alone, at the state script, with the record of the seed and the
/// application.
pub fn locator_output_for(
  policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
) -> Output {
  Output {
    address: from_script(policy),
    value: token_value(
      policy,
      locator_token_name(registry_identity(policy, seed, application)),
      1,
    ),
    datum: locator_datum(seed, application),
    reference_script: None,
  }
}

/// The locator output genesis writes for `seed`.
pub fn locator_output(policy: PolicyId, seed: OutputReference) -> Output {
  locator_output_for(policy, seed, application_policy)
}

/// The name of the configuration token of the registry created by `seed`.
pub fn configuration_name(policy: PolicyId, seed: OutputReference) -> AssetName {
  configuration_token_name(registry_of_seed(policy, seed))
}

/// The name of the locator token of the registry created by `seed`.
pub fn locator_name(policy: PolicyId, seed: OutputReference) -> AssetName {
  locator_token_name(registry_of_seed(policy, seed))
}

/// The output the application writes for the configuration token of the registry
/// created by `seed` opened with `application`: the token alone, at the
/// application script, with no stake credential.
pub fn configuration_output_for(
  policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
) -> Output {
  Output {
    address: from_script(application),
    value: token_value(
      application,
      configuration_token_name(registry_identity(policy, seed, application)),
      1,
    ),
    datum: InlineDatum(builtin.constr_data(0, [])),
    reference_script: None,
  }
}

/// The configuration output of the registry created by `seed`.
pub fn configuration_output(policy: PolicyId, seed: OutputReference) -> Output {
  configuration_output_for(policy, seed, application_policy)
}

/// What genesis mints for `seed` opened with `application`: the state token,
/// the locator and, under the application, the configuration token.
pub fn genesis_mint_for(
  policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
) -> Value {
  let registry = registry_identity(policy, seed, application)
  from_asset(policy, registry.name, 1)
    |> add(policy, locator_token_name(registry), 1)
    |> add(application, configuration_token_name(registry), 1)
}

/// What genesis mints for `seed`.
pub fn genesis_mint_value(policy: PolicyId, seed: OutputReference) -> Value {
  genesis_mint_for(policy, seed, application_policy)
}

/// An ordinary output that carries no state token.
pub const ordinary_output: Output =
  Output {
    address: from_verification_key(
      #"0101010101010101010101010101010101010101010101010101010101",
    ),
    value: from_lovelace(3_000_000),
    datum: NoDatum,
    reference_script: None,
  }

/// An input that spends `reference`.
pub fn spent(reference: OutputReference) -> Input {
  Input {
    output_reference: reference,
    output: Output {
      address: from_verification_key(
        #"0202020202020202020202020202020202020202020202020202020202",
      ),
      value: from_lovelace(5_000_000),
      datum: NoDatum,
      reference_script: None,
    },
  }
}

/// The transaction that creates the registry of `seed` opened with
/// `application` under `policy`: the state, the locator and the configuration
/// token.
pub fn genesis_transaction_for(
  policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
) -> Transaction {
  Transaction {
    ..transaction.placeholder,
    inputs: [spent(seed)],
    outputs: [
      state_output_for(policy, seed, application),
      locator_output_for(policy, seed, application),
      configuration_output_for(policy, seed, application),
    ],
    mint: genesis_mint_for(policy, seed, application),
  }
}

/// The transaction that creates the registry state of `seed` under `policy`.
pub fn genesis_transaction(
  policy: PolicyId,
  seed: OutputReference,
) -> Transaction {
  genesis_transaction_for(policy, seed, application_policy)
}

/// Any seed: a 32-byte transaction id and any 16-bit output index.
pub fn seed_fuzzer() -> Fuzzer<OutputReference> {
  fuzz.map2(
    fuzz.bytearray_fixed(32),
    fuzz.int_between(0, 65535),
    fn(transaction_id, output_index) {
      OutputReference { transaction_id, output_index }
    },
  )
}
