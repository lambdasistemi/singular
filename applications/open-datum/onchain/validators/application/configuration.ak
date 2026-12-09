//// The configuration record of a registry.
////
//// ## Responsibility
//// The decision sites of the model's `configurationCreate`,
//// `configurationShape` and `configurationRead`: the record that holds the
//// five request parameters is created with the registry, in one output at the
//// application address holding exactly its own token, and a booking reads it
//// by reference. A record is never spent.
////
//// ## Dependencies
//// `application/births` for the accounting of the mint; `application/held`
//// for the records; `singular_state/genesis` for the registry a creation opens;
//// `singular_state/preimage` for the name of the configuration token; the Aiken
//// standard library.
////
//// ## Assumptions
//// The application is parameterised with the hash of the Singular state
//// script. The state script mints the state token only by its own genesis,
//// which also requires the configuration token this creation mints.
////
//// ## Invariants
//// The token of a configuration record is named from the registry it
//// configures, so the record of one registry is never the record of another.
//// A registry has one record: its configuration token is minted once, and the
//// mint accounts for exactly one creation action, so a second record of the
//// same registry is refused.

use aiken/collection/list
use application/births.{fresh_asset}
use application/held.{
  ApplicationParameters, Configuration, TokenId, held_datum, holds_exactly_one,
}
use cardano/address.{Script}
use cardano/assets.{PolicyId, Value, policies, quantity_of}
use cardano/transaction.{Input, Output, OutputReference, Transaction}
use singular_state/genesis.{registry_identity}
use singular_state/preimage.{RegistryIdentity, configuration_token_name}

/// The token of the configuration record of `registry`.
pub fn configuration_asset(
  application_policy: PolicyId,
  registry: RegistryIdentity,
) -> TokenId {
  TokenId {
    policy: application_policy,
    name: configuration_token_name(registry),
  }
}

/// Model domain of the configuration terms: the five terms are natural numbers.
/// The wire keeps a signed integer, so the value is checked here; zero is in the
/// domain and a negative term is refused, which keeps a negative deadline or tip
/// out of the arithmetic of the bookings that read the record.
pub fn configuration_terms_natural(parameters: ApplicationParameters) -> Bool {
  and {
    parameters.registration_cost >= 0,
    parameters.minimum_tip >= 0,
    parameters.process_time >= 0,
    parameters.retract_time >= 0,
    parameters.booking_width >= 0,
  }
}

/// Model guard `configurationShape`: `output` sits at the application
/// address with no stake credential, carries a configuration record inline, and
/// holds exactly the one token of the configuration of `registry` besides ADA.
pub fn configuration_shape(
  application_policy: PolicyId,
  registry: RegistryIdentity,
  output: Output,
) -> Bool {
  and {
    output.address.payment_credential == Script(application_policy),
    output.address.stake_credential == None,
    when held_datum(output) is {
      Some(Configuration { parameters }) ->
        configuration_terms_natural(parameters)
      _ -> False
    },
    holds_exactly_one(output, configuration_asset(application_policy, registry)),
  }
}

/// Model `openedRegistry`: the registry the creation of an application opens,
/// the state token under the state script `state_policy` the application is
/// parameterised with, named from the spent seed and the application own
/// policy. The creation redeemer does not supply it.
pub fn opened_registry(
  state_policy: PolicyId,
  application_policy: PolicyId,
  seed: OutputReference,
) -> RegistryIdentity {
  registry_identity(state_policy, seed, application_policy)
}

/// Model guard `configurationSeed`: the seed is spent by exactly one input.
pub fn configuration_seed(seed: OutputReference, inputs: List<Input>) -> Bool {
  list.count(inputs, fn(input) { input.output_reference == seed }) == 1
}

/// Model guard `configurationStateMint`: the state policy is invoked and the
/// state token of `registry` is minted once.
pub fn configuration_state_mint(registry: RegistryIdentity, mint: Value) -> Bool {
  and {
    list.has(policies(mint), registry.policy),
    quantity_of(mint, registry.policy, registry.name) == 1,
  }
}

/// Model guard `configurationUnspendable`: no input of the transaction is a
/// configuration record at the application address. A record is created and
/// read, never spent.
pub fn configuration_unspendable(
  application_policy: PolicyId,
  inputs: List<Input>,
) -> Bool {
  list.all(
    inputs,
    fn(input) {
      !(input.output.address.payment_credential == Script(application_policy) && is_record(
        input.output,
      ))
    },
  )
}

fn is_record(output: Output) -> Bool {
  when held_datum(output) is {
    Some(Configuration { .. }) -> True
    _ -> False
  }
}

/// Model guard `configurationMint`: the token of the record of `registry` is
/// minted once. With the accounting of `fresh_asset`, which equates the mint
/// with the number of creation actions, a transaction holds one creation of a
/// registry and never two.
pub fn configuration_minted_once(
  application_policy: PolicyId,
  registry: RegistryIdentity,
  tx: Transaction,
) -> Bool {
  let asset = configuration_asset(application_policy, registry)
  quantity_of(tx.mint, asset.policy, asset.name) == 1
}

/// Model `configurationCreate`: the action that creates the configuration
/// record of the registry opened from `seed` in the output at `output_index`:
/// the seed is spent, the state token is minted once under exactly
/// `state_policy` with the name derived from the seed and this application, and
/// the configuration token is minted once into an output holding only it, at
/// this application, with no stake credential and an inline datum.
pub fn configuration_create(
  state_policy: PolicyId,
  application_policy: PolicyId,
  seed: OutputReference,
  output_index: Int,
  tx: Transaction,
  births: List<TokenId>,
) -> Bool {
  let registry = opened_registry(state_policy, application_policy, seed)
  when list.at(tx.outputs, output_index) is {
    Some(output) -> and {
        configuration_shape(application_policy, registry, output),
        configuration_seed(seed, tx.inputs),
        configuration_state_mint(registry, tx.mint),
        configuration_minted_once(application_policy, registry, tx),
        fresh_asset(
          tx.mint,
          births,
          configuration_asset(application_policy, registry),
        ),
      }
    None -> False
  }
}

/// The parameters of the configuration record `output` is, when it is the
/// record of `registry`.
pub fn configuration_parameters(
  application_policy: PolicyId,
  registry: RegistryIdentity,
  output: Output,
) -> Option<ApplicationParameters> {
  if configuration_shape(application_policy, registry, output) {
    when held_datum(output) is {
      Some(Configuration { parameters }) -> Some(parameters)
      _ -> None
    }
  } else {
    None
  }
}

/// Model `configurationRead`: some reference input is the configuration
/// record of `registry` and its parameters satisfy `accepts`.
pub fn configuration_read(
  application_policy: PolicyId,
  registry: RegistryIdentity,
  reference_inputs: List<Input>,
  accepts: fn(ApplicationParameters) -> Bool,
) -> Bool {
  list.any(
    reference_inputs,
    fn(input) {
      when
        configuration_parameters(application_policy, registry, input.output)
      is {
        Some(parameters) -> accepts(parameters)
        None -> False
      }
    },
  )
}
