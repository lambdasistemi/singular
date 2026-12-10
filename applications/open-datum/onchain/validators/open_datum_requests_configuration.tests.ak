//// The configuration record of a registry, against the model's
//// `configurationCreate`, `configurationShape` and `configurationRead`
//// (statements `configurationCreate_inversion`, `configuration_created_once`
//// and `configuration_immutable`, bound at the revision of the epic branch
//// that landed the open-datum model).
////
//// The guards are tested one function each, so a refused row names the guard
//// that refused it; the validator rows at the end run the whole handlers.
//// Every refusal row has a passing control that differs from it in the one
//// fact under test.

use aiken/collection/list
use application/births.{fresh_asset}
use application/configuration.{
  configuration_asset, configuration_create, configuration_minted_once,
  configuration_parameters, configuration_read, configuration_seed,
  configuration_shape, configuration_state_mint, configuration_terms_natural,
  configuration_unspendable, opened_registry,
}
use application/held.{
  ApplicationParameters, Configuration, Live, Registration, TokenId,
}
use application/mint.{ApplicationAction}
use application/registration.{registration_asset}
use application/spend.{
  BookTermination as BookingSpend, ExpiredCleanup, LiveUpdate, OwnerReclaim,
  RegistrationFold, SpendAction, TerminationFold,
}
use cardano/address.{
  Address, Inline, Script, from_script, from_verification_key,
}
use cardano/assets.{add, from_asset, from_lovelace, zero}
use cardano/transaction.{
  DatumHash, InlineDatum, Input, NoDatum, Output, OutputReference, Transaction,
}
use open_datum_requests
use open_datum_requests_fixtures.{
  application_policy, configuration_input, configuration_output,
  configuration_reference, control_of, controller, creation_actions,
  creation_transaction, holding_address, key_a, live_datum, other_policy,
  other_script, parameters, payload, registration_a, registries, registry_of,
  seed_a, seed_b, seed_c, seed_d, seeds, spent, state_output, state_policy,
  token_value,
}
use singular_state/preimage.{
  RegistryIdentity, configuration_token_name, state_token_name,
}

fn genuine(seed: OutputReference) -> Output {
  configuration_output(registry_of(seed), parameters)
}

fn asset_of(seed: OutputReference) -> TokenId {
  configuration_asset(application_policy, registry_of(seed))
}

fn shaped(seed: OutputReference, output: Output) -> Bool {
  configuration_shape(application_policy, registry_of(seed), output)
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: the name of the token
// ---------------------------------------------------------------------------

test the_token_of_a_registry_is_under_the_application_policy() {
  list.all(
    registries(),
    fn(registry) {
      configuration_asset(application_policy, registry).policy == application_policy
    },
  )
}

test the_tokens_of_two_registries_have_two_names() {
  list.all(
    registries(),
    fn(a) {
      list.all(
        registries(),
        fn(b) {
          a == b || configuration_token_name(a) != configuration_token_name(b)
        },
      )
    },
  )
}

test the_name_of_a_registry_under_another_policy_is_not_the_name_of_that_registry() {
  let registry = registry_of(seed_a)
  let other = RegistryIdentity { ..registry, policy: other_policy }
  configuration_token_name(registry) != configuration_token_name(other)
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: guard configurationShape
// ---------------------------------------------------------------------------

test the_shape_accepts_the_record_of_every_registry() {
  list.all(seeds, fn(seed) { shaped(seed, genuine(seed)) })
}

test the_shape_accepts_any_parameters() {
  let zero_parameters =
    ApplicationParameters {
      registration_cost: 0,
      minimum_tip: 0,
      process_time: 0,
      retract_time: 0,
      booking_width: 0,
    }
  let large_parameters =
    ApplicationParameters {
      registration_cost: 9_000_000_000_000,
      minimum_tip: 9_000_000_000_000,
      process_time: 9_000_000_000_000,
      retract_time: 9_000_000_000_000,
      booking_width: 9_000_000_000_000,
    }
  list.all(
    [zero_parameters, parameters, large_parameters],
    fn(record) {
      configuration_shape(
        application_policy,
        registry_of(seed_a),
        configuration_output(registry_of(seed_a), record),
      )
    },
  )
}

test the_shape_refuses_a_record_at_another_script() {
  let output = Output { ..genuine(seed_a), address: from_script(other_script) }
  !shaped(seed_a, output)
}

test the_shape_refuses_a_record_at_a_wallet() {
  let output =
    Output {
      ..genuine(seed_a),
      address: from_verification_key(
        #"0202020202020202020202020202020202020202020202020202020202",
      ),
    }
  !shaped(seed_a, output)
}

test the_shape_refuses_an_output_whose_datum_is_not_a_configuration_record() {
  let registration_datum =
    InlineDatum(Registration { registration: registration_a() })
  let live =
    InlineDatum(
      Live {
        control: control_of(registry_of(seed_a), key_a, controller, 2_000_000),
        payload,
      },
    )
  let not_a_record: Data = 42
  list.all(
    [
      registration_datum,
      live,
      NoDatum,
      DatumHash(
        #"0000000000000000000000000000000000000000000000000000000000000000",
      ),
      InlineDatum(not_a_record),
    ],
    fn(datum) { !shaped(seed_a, Output { ..genuine(seed_a), datum }) },
  )
}

test the_shape_refuses_an_output_without_the_token() {
  !shaped(seed_a, Output { ..genuine(seed_a), value: from_lovelace(2_000_000) })
}

test the_shape_refuses_the_token_of_another_registry() {
  list.all(
    seeds,
    fn(other) {
      other == seed_a || !shaped(
        seed_a,
        Output { ..genuine(seed_a), value: token_value(asset_of(other), 1) },
      )
    },
  )
}

test the_shape_refuses_the_token_of_the_name_under_another_policy() {
  let asset = asset_of(seed_a)
  !shaped(
    seed_a,
    Output {
      ..genuine(seed_a),
      value: token_value(TokenId { ..asset, policy: other_policy }, 1),
    },
  )
}

test the_shape_refuses_two_tokens() {
  !shaped(
    seed_a,
    Output { ..genuine(seed_a), value: token_value(asset_of(seed_a), 2) },
  )
}

test the_shape_refuses_another_token_beside_the_one() {
  let value = token_value(asset_of(seed_a), 1) |> add(other_policy, #"01", 1)
  !shaped(seed_a, Output { ..genuine(seed_a), value })
}

test the_shape_refuses_the_token_of_another_registry_beside_the_one() {
  let value =
    token_value(asset_of(seed_a), 1)
      |> add(application_policy, asset_of(seed_b).name, 1)
  !shaped(seed_a, Output { ..genuine(seed_a), value })
}

test the_shape_refuses_a_registration_approval_in_place_of_the_token() {
  let approval = registration_asset(application_policy, registration_a())
  !shaped(seed_a, Output { ..genuine(seed_a), value: token_value(approval, 1) })
}

// ---------------------------------------------------------------------------
// configuration-opens-the-registry: the registry a creation opens
// ---------------------------------------------------------------------------

test the_opened_registry_is_the_state_token_of_the_seed_and_this_application() {
  list.all(
    seeds,
    fn(seed) {
      opened_registry(state_policy, application_policy, seed) == RegistryIdentity {
        policy: state_policy,
        name: state_token_name(seed, application_policy),
      }
    },
  )
}

test the_opened_registry_is_the_one_the_fixtures_name() {
  list.all(
    seeds,
    fn(seed) {
      opened_registry(state_policy, application_policy, seed) == registry_of(
        seed,
      )
    },
  )
}

test the_opened_registry_changes_with_the_seed_the_application_and_the_state_script() {
  let base = opened_registry(state_policy, application_policy, seed_a)
  and {
    opened_registry(state_policy, application_policy, seed_b) != base,
    opened_registry(state_policy, other_policy, seed_a) != base,
    opened_registry(other_policy, application_policy, seed_a) != base,
    // the state script is the policy of the registry, not part of its name
    opened_registry(other_policy, application_policy, seed_a).name == base.name,
  }
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: guard configurationSeed
// ---------------------------------------------------------------------------

test the_seed_guard_accepts_the_creation_of_every_registry() {
  list.all(
    seeds,
    fn(seed) { configuration_seed(seed, creation_transaction(seed).inputs) },
  )
}

test the_seed_guard_refuses_a_seed_that_is_not_spent() {
  !configuration_seed(seed_a, [])
}

test the_seed_guard_refuses_a_seed_that_other_inputs_only_resemble() {
  !configuration_seed(seed_a, [spent(seed_b), spent(seed_c), spent(seed_d)])
}

test the_seed_guard_refuses_a_seed_spent_twice() {
  !configuration_seed(seed_a, [spent(seed_a), spent(seed_a)])
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: guard configurationStateMint
// ---------------------------------------------------------------------------

fn state_minted(registry: RegistryIdentity, tx: Transaction) -> Bool {
  configuration_state_mint(registry, tx.mint)
}

test the_state_mint_guard_accepts_the_creation_of_every_registry() {
  list.all(
    seeds,
    fn(seed) { state_minted(registry_of(seed), creation_transaction(seed)) },
  )
}

test the_state_mint_guard_takes_the_policy_the_registry_names() {
  // the registry names its policy; the creation fixes it to the state script
  // the application is parameterised with
  let registry =
    RegistryIdentity { policy: other_policy, name: registry_of(seed_a).name }
  let tx =
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(other_policy, registry.name, 1),
    }
  state_minted(registry, tx)
}

test the_state_mint_guard_refuses_a_transaction_that_mints_no_state_token() {
  !state_minted(
    registry_of(seed_a),
    Transaction { ..creation_transaction(seed_a), mint: zero },
  )
}

test the_state_mint_guard_refuses_a_policy_that_does_not_mint_the_token() {
  let registry =
    RegistryIdentity { policy: other_policy, name: registry_of(seed_a).name }
  !state_minted(registry, creation_transaction(seed_a))
}

test the_state_mint_guard_refuses_a_state_token_minted_twice() {
  let registry = registry_of(seed_a)
  !state_minted(
    registry,
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(registry.policy, registry.name, 2),
    },
  )
}

test the_state_mint_guard_refuses_a_state_token_burned() {
  let registry = registry_of(seed_a)
  !state_minted(
    registry,
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(registry.policy, registry.name, -1),
    },
  )
}

test the_state_mint_guard_refuses_the_state_token_of_another_seed_in_its_place() {
  let other = registry_of(seed_b)
  !state_minted(
    registry_of(seed_a),
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(other.policy, other.name, 1),
    },
  )
}

test the_state_mint_guard_refuses_the_state_token_of_another_application_in_its_place() {
  let foreign =
    RegistryIdentity {
      policy: state_policy,
      name: state_token_name(seed_a, other_policy),
    }
  !state_minted(
    registry_of(seed_a),
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(foreign.policy, foreign.name, 1),
    },
  )
}

// ---------------------------------------------------------------------------
// configuration-is-never-spent: guard configurationUnspendable
// ---------------------------------------------------------------------------

fn record_input(seed: OutputReference) -> Input {
  configuration_input(registry_of(seed), parameters, configuration_reference)
}

test no_input_is_a_record_when_a_transaction_spends_no_configuration() {
  configuration_unspendable(application_policy, []) && configuration_unspendable(
    application_policy,
    [spent(seed_a)],
  )
}

test a_configuration_record_among_the_inputs_is_refused_whatever_else_is_spent() {
  and {
    !configuration_unspendable(application_policy, [record_input(seed_a)]),
    !configuration_unspendable(
      application_policy,
      [spent(seed_a), record_input(seed_a), spent(seed_b)],
    ),
    !configuration_unspendable(
      application_policy,
      [record_input(seed_a), record_input(seed_b)],
    ),
  }
}

test a_configuration_record_at_another_script_is_not_a_record_of_this_application() {
  let elsewhere =
    Input {
      ..record_input(seed_a),
      output: Output { ..genuine(seed_a), address: from_script(other_script) },
    }
  configuration_unspendable(application_policy, [elsewhere])
}

test the_configuration_guard_reads_the_datum_not_the_token() {
  // a holding at the application that is not a configuration record is not
  // refused by this guard
  let holding =
    Input {
      output_reference: configuration_reference,
      output: Output {
        ..genuine(seed_a),
        datum: InlineDatum(
          live_datum(
            control_of(registry_of(seed_a), key_a, controller, 1),
            payload,
          ),
        ),
      },
    }
  configuration_unspendable(application_policy, [holding])
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: guard configurationGenesis on
// the configuration token
// ---------------------------------------------------------------------------

fn minted_once(seed: OutputReference, tx: Transaction) -> Bool {
  configuration_minted_once(application_policy, registry_of(seed), tx)
}

test the_minted_once_guard_accepts_the_creation_of_every_registry() {
  list.all(seeds, fn(seed) { minted_once(seed, creation_transaction(seed)) })
}

test the_minted_once_guard_refuses_a_token_minted_twice() {
  !minted_once(
    seed_a,
    records_transaction(seed_a, [genuine(seed_a), genuine(seed_a)], 2),
  )
}

test the_minted_once_guard_refuses_a_token_that_is_not_minted() {
  !minted_once(seed_a, records_transaction(seed_a, [genuine(seed_a)], 0))
}

test the_minted_once_guard_refuses_a_token_burned() {
  !minted_once(seed_a, records_transaction(seed_a, [genuine(seed_a)], -1))
}

test the_minted_once_guard_refuses_the_token_of_another_registry_in_its_place() {
  let registry = registry_of(seed_a)
  let other = asset_of(seed_b)
  let tx =
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(registry.policy, registry.name, 1)
        |> add(other.policy, other.name, 1),
    }
  !minted_once(seed_a, tx)
}

test the_minted_once_guard_refuses_the_name_of_the_token_under_another_policy() {
  let registry = registry_of(seed_a)
  let tx =
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(registry.policy, registry.name, 1)
        |> add(other_policy, asset_of(seed_a).name, 1),
    }
  !minted_once(seed_a, tx)
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: the mint of the token
// ---------------------------------------------------------------------------

test the_mint_is_fresh_when_it_equals_the_births() {
  let asset = asset_of(seed_a)
  fresh_asset(from_asset(asset.policy, asset.name, 1), [asset], asset)
}

test the_mint_is_fresh_when_two_births_mint_two() {
  let asset = asset_of(seed_a)
  fresh_asset(from_asset(asset.policy, asset.name, 2), [asset, asset], asset)
}

test the_mint_is_fresh_beside_the_births_of_other_assets() {
  let asset = asset_of(seed_a)
  let other = asset_of(seed_b)
  fresh_asset(
    from_asset(asset.policy, asset.name, 1)
      |> add(other.policy, other.name, 1),
    [other, asset],
    asset,
  )
}

test the_mint_is_not_fresh_when_nothing_is_minted() {
  let asset = asset_of(seed_a)
  !fresh_asset(zero, [asset], asset)
}

test the_mint_is_not_fresh_when_nothing_is_minted_and_nothing_is_born() {
  let asset = asset_of(seed_a)
  and {
    !fresh_asset(zero, [], asset),
    fresh_asset(from_asset(asset.policy, asset.name, 1), [asset], asset),
  }
}

test the_mint_is_not_fresh_without_a_birth() {
  let asset = asset_of(seed_a)
  !fresh_asset(from_asset(asset.policy, asset.name, 1), [], asset)
}

test the_mint_is_not_fresh_when_only_another_asset_is_born() {
  let asset = asset_of(seed_a)
  !fresh_asset(
    from_asset(asset.policy, asset.name, 1),
    [asset_of(seed_b)],
    asset,
  )
}

test the_mint_is_not_fresh_when_it_exceeds_the_births() {
  let asset = asset_of(seed_a)
  !fresh_asset(from_asset(asset.policy, asset.name, 2), [asset], asset)
}

test the_mint_is_not_fresh_when_it_falls_short_of_the_births() {
  let asset = asset_of(seed_a)
  !fresh_asset(from_asset(asset.policy, asset.name, 1), [asset, asset], asset)
}

test the_mint_is_not_fresh_when_the_asset_is_burned() {
  let asset = asset_of(seed_a)
  !fresh_asset(from_asset(asset.policy, asset.name, -1), [asset], asset)
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: the action
// ---------------------------------------------------------------------------

fn created(seed: OutputReference, index: Int, tx: Transaction) -> Bool {
  configuration_create(
    state_policy,
    application_policy,
    seed,
    index,
    tx,
    [asset_of(seed)],
  )
}

test the_creation_accepts_the_record_in_its_output_for_every_seed() {
  list.all(seeds, fn(seed) { created(seed, 1, creation_transaction(seed)) })
}

test the_creation_refuses_an_output_index_past_the_outputs() {
  !created(seed_a, 2, creation_transaction(seed_a))
}

test the_creation_refuses_a_negative_output_index() {
  !created(seed_a, -1, creation_transaction(seed_a))
}

test the_creation_refuses_the_state_output_in_place_of_the_record() {
  !created(seed_a, 0, creation_transaction(seed_a))
}

test the_creation_refuses_a_record_of_another_registry() {
  let tx =
    Transaction {
      ..creation_transaction(seed_a),
      outputs: [genuine(seed_b), genuine(seed_b)],
    }
  !created(seed_a, 1, tx)
}

test the_creation_refuses_a_transaction_without_the_genesis_of_its_registry() {
  let tx = Transaction { ..creation_transaction(seed_a), inputs: [] }
  !created(seed_a, 1, tx)
}

test the_creation_refuses_a_record_whose_token_is_not_minted() {
  let registry = registry_of(seed_a)
  let tx =
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(registry.policy, registry.name, 1),
    }
  !created(seed_a, 1, tx)
}

test the_creation_refuses_a_token_minted_twice_for_one_birth() {
  let registry = registry_of(seed_a)
  let asset = asset_of(seed_a)
  let tx =
    Transaction {
      ..creation_transaction(seed_a),
      mint: from_asset(registry.policy, registry.name, 1)
        |> add(asset.policy, asset.name, 2),
    }
  !created(seed_a, 1, tx)
}

test the_creation_refuses_without_the_birth_of_its_token() {
  !configuration_create(
    state_policy,
    application_policy,
    seed_a,
    1,
    creation_transaction(seed_a),
    [],
  )
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: the validator
// ---------------------------------------------------------------------------

fn mint(actions: List<ApplicationAction>, tx: Transaction) -> Bool {
  open_datum_requests.open_datum_requests.mint(
    state_policy,
    actions,
    application_policy,
    tx,
  )
}

test the_validator_accepts_the_creation_of_every_registry() {
  list.all(
    seeds,
    fn(seed) { mint(creation_actions(seed), creation_transaction(seed)) },
  )
}

test the_validator_refuses_a_creation_that_names_the_registry_of_another_seed() {
  mint(creation_actions(seed_b), creation_transaction(seed_a)) == False
}

test the_validator_refuses_a_creation_without_the_genesis_of_its_registry() {
  let tx = Transaction { ..creation_transaction(seed_a), inputs: [] }
  mint(creation_actions(seed_a), tx) == False
}

test the_validator_refuses_a_creation_whose_output_is_the_state() {
  let actions = [mint_action_at(seed_a, 0)]
  mint(actions, creation_transaction(seed_a)) == False
}

fn mint_action_at(seed: OutputReference, index: Int) -> ApplicationAction {
  mint.ConfigurationCreate { seed, output_index: index }
}

test the_validator_refuses_a_creation_whose_record_is_at_another_script() {
  let registry = registry_of(seed_a)
  let tx =
    Transaction {
      ..creation_transaction(seed_a),
      outputs: [
        Output {
          ..configuration_output(registry, parameters),
          address: from_script(other_script),
        },
        Output {
          ..configuration_output(registry, parameters),
          address: from_script(other_script),
        },
      ],
    }
  mint(creation_actions(seed_a), tx) == False
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: one record per registry
// ---------------------------------------------------------------------------

/// The creation of the registry of `seed` with `records` configuration
/// records after the state output, `minted` of the configuration token.
fn records_transaction(
  seed: OutputReference,
  records: List<Output>,
  minted: Int,
) -> Transaction {
  let registry = registry_of(seed)
  let asset = asset_of(seed)
  Transaction {
    ..creation_transaction(seed),
    outputs: [state_output(registry), ..records],
    mint: from_asset(registry.policy, registry.name, 1)
      |> add(asset.policy, asset.name, minted),
  }
}

/// One creation action per output after the state output, in order.
fn record_actions(seed: OutputReference, count: Int) -> List<ApplicationAction> {
  list.map(list.range(1, count), fn(index) { mint_action_at(seed, index) })
}

fn two_registries_transaction() -> Transaction {
  let a = registry_of(seed_a)
  let b = registry_of(seed_b)
  Transaction {
    ..creation_transaction(seed_a),
    inputs: [spent(seed_a), spent(seed_b)],
    outputs: [
      state_output(a),
      genuine(seed_a),
      state_output(b),
      genuine(seed_b),
    ],
    mint: from_asset(a.policy, a.name, 1)
      |> add(b.policy, b.name, 1)
      |> add(asset_of(seed_a).policy, asset_of(seed_a).name, 1)
      |> add(asset_of(seed_b).policy, asset_of(seed_b).name, 1),
  }
}

test the_validator_accepts_one_record_with_a_mint_of_one() {
  mint(
    record_actions(seed_a, 1),
    records_transaction(seed_a, [genuine(seed_a)], 1),
  )
}

test the_validator_refuses_a_second_record_of_one_registry() {
  let tx = records_transaction(seed_a, [genuine(seed_a), genuine(seed_a)], 2)
  mint(record_actions(seed_a, 2), tx) == False
}

test the_validator_refuses_a_third_record_of_one_registry() {
  let tx =
    records_transaction(
      seed_a,
      [genuine(seed_a), genuine(seed_a), genuine(seed_a)],
      3,
    )
  mint(record_actions(seed_a, 3), tx) == False
}

test the_validator_refuses_two_records_that_mint_one_token() {
  let tx = records_transaction(seed_a, [genuine(seed_a), genuine(seed_a)], 1)
  mint(record_actions(seed_a, 2), tx) == False
}

test the_validator_refuses_one_record_whose_token_is_minted_twice() {
  let tx = records_transaction(seed_a, [genuine(seed_a)], 2)
  mint(record_actions(seed_a, 1), tx) == False
}

test the_validator_refuses_one_record_whose_token_is_not_minted() {
  let tx = records_transaction(seed_a, [genuine(seed_a)], 0)
  mint(record_actions(seed_a, 1), tx) == False
}

test the_validator_refuses_one_record_whose_token_is_burned() {
  let tx = records_transaction(seed_a, [genuine(seed_a)], -1)
  mint(record_actions(seed_a, 1), tx) == False
}

test the_validator_accepts_one_record_each_for_two_registries() {
  let actions = [mint_action_at(seed_a, 1), mint_action_at(seed_b, 3)]
  mint(actions, two_registries_transaction())
}

test the_validator_refuses_a_second_record_of_one_of_two_registries() {
  let a = registry_of(seed_a)
  let b = registry_of(seed_b)
  let tx =
    Transaction {
      ..two_registries_transaction(),
      outputs: [
        state_output(a),
        genuine(seed_a),
        state_output(b),
        genuine(seed_b),
        genuine(seed_b),
      ],
      mint: from_asset(a.policy, a.name, 1)
        |> add(b.policy, b.name, 1)
        |> add(asset_of(seed_a).policy, asset_of(seed_a).name, 1)
        |> add(asset_of(seed_b).policy, asset_of(seed_b).name, 2),
    }
  let actions =
    [
      mint_action_at(seed_a, 1),
      mint_action_at(seed_b, 3),
      mint_action_at(seed_b, 4),
    ]
  mint(actions, tx) == False
}

test the_creation_refuses_a_second_birth_of_the_same_token() {
  let tx = records_transaction(seed_a, [genuine(seed_a), genuine(seed_a)], 2)
  !configuration_create(
    state_policy,
    application_policy,
    seed_a,
    1,
    tx,
    [asset_of(seed_a), asset_of(seed_a)],
  )
}

test the_creation_accepts_its_record_beside_the_birth_of_another_registrys_token() {
  configuration_create(
    state_policy,
    application_policy,
    seed_a,
    1,
    two_registries_transaction(),
    [asset_of(seed_a), asset_of(seed_b)],
  )
}

// ---------------------------------------------------------------------------
// configuration-is-immutable-and-read-by-reference: guard configurationRead
// ---------------------------------------------------------------------------

test the_parameters_of_a_record_are_those_it_carries() {
  list.all(
    seeds,
    fn(seed) {
      configuration_parameters(
        application_policy,
        registry_of(seed),
        configuration_output(registry_of(seed), parameters),
      ) == Some(parameters)
    },
  )
}

test a_record_of_another_registry_has_no_parameters_for_this_one() {
  configuration_parameters(
    application_policy,
    registry_of(seed_a),
    genuine(seed_b),
  ) == None
}

test an_output_of_another_shape_has_no_parameters() {
  let output = Output { ..genuine(seed_a), address: from_script(other_script) }
  configuration_parameters(application_policy, registry_of(seed_a), output) == None
}

fn read_by(
  seed: OutputReference,
  reference_inputs: List<transaction.Input>,
  accepts: fn(ApplicationParameters) -> Bool,
) -> Bool {
  configuration_read(
    application_policy,
    registry_of(seed),
    reference_inputs,
    accepts,
  )
}

fn input_of(
  seed: OutputReference,
  record: ApplicationParameters,
  index: Int,
) -> transaction.Input {
  configuration_input(
    registry_of(seed),
    record,
    OutputReference { ..configuration_reference, output_index: index },
  )
}

test the_record_is_read_when_it_is_a_reference_input() {
  list.all(
    seeds,
    fn(seed) { read_by(seed, [input_of(seed, parameters, 1)], fn(_) { True }) },
  )
}

test the_record_is_read_among_other_reference_inputs() {
  read_by(
    seed_a,
    [
      spent(seed_c),
      input_of(seed_b, parameters, 2),
      input_of(seed_a, parameters, 3),
    ],
    fn(_) { True },
  )
}

test the_record_is_not_read_when_there_are_no_reference_inputs() {
  !read_by(seed_a, [], fn(_) { True })
}

test the_record_is_not_read_from_the_reference_inputs_of_another_registry() {
  !read_by(seed_a, [input_of(seed_b, parameters, 1)], fn(_) { True })
}

test the_record_is_not_read_from_a_reference_input_of_another_shape() {
  let wrong =
    configuration_input(
      registry_of(seed_a),
      parameters,
      configuration_reference,
    )
  let at_other_script =
    transaction.Input {
      ..wrong,
      output: Output { ..wrong.output, address: from_script(other_script) },
    }
  !read_by(seed_a, [at_other_script], fn(_) { True })
}

test the_parameters_read_are_the_ones_the_record_carries() {
  let other =
    ApplicationParameters {
      ..parameters,
      process_time: parameters.process_time + 1,
    }
  and {
    read_by(seed_a, [input_of(seed_a, other, 1)], fn(p) { p == other }),
    !read_by(seed_a, [input_of(seed_a, other, 1)], fn(p) { p == parameters }),
  }
}

test the_read_asks_every_record_of_the_registry() {
  let other =
    ApplicationParameters {
      ..parameters,
      process_time: parameters.process_time + 1,
    }
  let inputs = [input_of(seed_a, other, 1), input_of(seed_a, parameters, 2)]
  and {
    read_by(seed_a, inputs, fn(p) { p == other }),
    read_by(seed_a, inputs, fn(p) { p == parameters }),
    !read_by(seed_a, inputs, fn(p) { p.booking_width == 1 }),
  }
}

// ---------------------------------------------------------------------------
// configuration-is-immutable-and-read-by-reference: no spend path
// ---------------------------------------------------------------------------

fn spend_of_record(seed: OutputReference, redeemer: SpendAction) -> Bool {
  let datum: Data = Configuration { parameters }
  open_datum_requests.open_datum_requests.spend(
    state_policy,
    Some(datum),
    redeemer,
    configuration_reference,
    Transaction {
      ..transaction.placeholder,
      inputs: [
        transaction.Input {
          output_reference: configuration_reference,
          output: genuine(seed),
        },
      ],
    },
  )
}

/// Every action of the spend redeemer.
fn every_spend_action(seed: OutputReference) -> List<SpendAction> {
  [
    RegistrationFold { holding_index: 0 },
    OwnerReclaim,
    ExpiredCleanup,
    LiveUpdate { successor_index: 0 },
    BookingSpend { output_index: 0 },
    TerminationFold {
      state_policy: registry_of(seed).policy,
      state_name: registry_of(seed).name,
      key: key_a,
    },
  ]
}

/// Model guard `configurationUnspendable`, at the spend handler: the record is
/// refused whatever the redeemer says, for the record of every registry.
test the_validator_refuses_to_spend_a_configuration_record_with_every_redeemer() {
  list.all(
    seeds,
    fn(seed) {
      list.all(
        every_spend_action(seed),
        fn(action) { !spend_of_record(seed, action) },
      )
    },
  )
}

/// The same guard at the mint handler: a transaction that spends a record is
/// refused by the mint of the application, whatever it mints.
test the_validator_refuses_a_mint_beside_a_spent_configuration_record() {
  let record =
    transaction.Input {
      output_reference: configuration_reference,
      output: genuine(seed_b),
    }
  let tx = creation_transaction(seed_a)
  and {
    mint(creation_actions(seed_a), tx),
    !mint(
      creation_actions(seed_a),
      Transaction { ..tx, inputs: list.concat(tx.inputs, [record]) },
    ),
  }
}

// ---------------------------------------------------------------------------
// configuration-created-once-with-the-registry: the creation checks the state
// token under exactly the state script, and where the record lands
// ---------------------------------------------------------------------------

test the_validator_refuses_a_state_token_minted_under_another_policy() {
  let registry = registry_of(seed_a)
  let tx = creation_transaction(seed_a)
  let asset = asset_of(seed_a)
  and {
    mint(creation_actions(seed_a), tx),
    !mint(
      creation_actions(seed_a),
      Transaction {
        ..tx,
        mint: from_asset(other_policy, registry.name, 1)
          |> add(asset.policy, asset.name, 1),
      },
    ),
  }
}

test the_validator_refuses_a_state_token_named_for_another_application() {
  let foreign = state_token_name(seed_a, other_policy)
  let tx = creation_transaction(seed_a)
  let asset = asset_of(seed_a)
  !mint(
    creation_actions(seed_a),
    Transaction {
      ..tx,
      mint: from_asset(state_policy, foreign, 1)
        |> add(asset.policy, asset.name, 1),
    },
  )
}

test the_validator_refuses_a_state_token_named_from_another_seed() {
  let other = registry_of(seed_b)
  let tx = creation_transaction(seed_a)
  let asset = asset_of(seed_a)
  !mint(
    creation_actions(seed_a),
    Transaction {
      ..tx,
      mint: from_asset(other.policy, other.name, 1)
        |> add(asset.policy, asset.name, 1),
    },
  )
}

test the_validator_refuses_a_state_token_minted_twice_by_a_creation() {
  let registry = registry_of(seed_a)
  let tx = creation_transaction(seed_a)
  let asset = asset_of(seed_a)
  !mint(
    creation_actions(seed_a),
    Transaction {
      ..tx,
      mint: from_asset(registry.policy, registry.name, 2)
        |> add(asset.policy, asset.name, 1),
    },
  )
}

test the_validator_refuses_a_record_with_a_stake_credential() {
  let registry = registry_of(seed_a)
  let tx = creation_transaction(seed_a)
  let record = configuration_output(registry, parameters)
  list.all(
    [
      Address {
        payment_credential: Script(application_policy),
        stake_credential: Some(Inline(Script(other_script))),
      },
      Address {
        payment_credential: Script(application_policy),
        stake_credential: Some(Inline(Script(application_policy))),
      },
    ],
    fn(address) {
      !mint(
        creation_actions(seed_a),
        Transaction {
          ..tx,
          outputs: [state_output(registry), Output { ..record, address }],
        },
      )
    },
  )
}

test the_validator_refuses_a_record_that_holds_another_token_beside_its_own() {
  let registry = registry_of(seed_a)
  let tx = creation_transaction(seed_a)
  let record = configuration_output(registry, parameters)
  !mint(
    creation_actions(seed_a),
    Transaction {
      ..tx,
      outputs: [
        state_output(registry),
        Output { ..record, value: record.value |> add(other_policy, #"01", 1) },
      ],
    },
  )
}

test the_validator_refuses_a_record_with_no_inline_datum() {
  let registry = registry_of(seed_a)
  let tx = creation_transaction(seed_a)
  let record = configuration_output(registry, parameters)
  list.all(
    [NoDatum, DatumHash(#"04")],
    fn(datum) {
      !mint(
        creation_actions(seed_a),
        Transaction {
          ..tx,
          outputs: [state_output(registry), Output { ..record, datum }],
        },
      )
    },
  )
}

test the_validator_parameterised_with_another_state_script_refuses_the_creation() {
  // the state token is minted under the state script of the fixtures; an
  // application parameterised with another script opens another registry
  and {
    mint(creation_actions(seed_a), creation_transaction(seed_a)),
    !open_datum_requests.open_datum_requests.mint(
      other_policy,
      creation_actions(seed_a),
      application_policy,
      creation_transaction(seed_a),
    ),
  }
}

// ---------------------------------------------------------------------------
// configuration-terms-are-natural: the five terms of a configuration are
// natural numbers (ruling on the accepted model); the wire is signed, so the
// creation checks the value. Refs #863.
// ---------------------------------------------------------------------------

/// One configuration for each term, that term set to `value`.
fn each_term_set_to(value: Int) -> List<ApplicationParameters> {
  [
    ApplicationParameters { ..parameters, registration_cost: value },
    ApplicationParameters { ..parameters, minimum_tip: value },
    ApplicationParameters { ..parameters, process_time: value },
    ApplicationParameters { ..parameters, retract_time: value },
    ApplicationParameters { ..parameters, booking_width: value },
  ]
}

fn created_with(record: ApplicationParameters) -> Bool {
  let registry = registry_of(seed_a)
  let tx = creation_transaction(seed_a)
  mint(
    creation_actions(seed_a),
    Transaction {
      ..tx,
      outputs: [state_output(registry), configuration_output(registry, record)],
    },
  )
}

test the_creation_of_the_valid_configuration_is_the_control_of_the_negative_terms() {
  created_with(parameters)
}

test a_negative_term_is_refused_by_the_creation_in_each_field_separately() {
  list.all(
    [-1, -2_000_000, -9_223_372_036_854_775_808],
    fn(value) {
      list.all(each_term_set_to(value), fn(record) { !created_with(record) })
    },
  )
}

test a_negative_process_time_of_minus_one_is_refused_by_the_creation() {
  and {
    created_with(parameters),
    !created_with(ApplicationParameters { ..parameters, process_time: -1 }),
  }
}

test every_term_zero_is_accepted_by_the_creation() {
  created_with(
    ApplicationParameters {
      registration_cost: 0,
      minimum_tip: 0,
      process_time: 0,
      retract_time: 0,
      booking_width: 0,
    },
  )
}

test each_term_zero_beside_valid_terms_is_accepted_by_the_creation() {
  list.all(each_term_set_to(0), created_with)
}

test positive_terms_are_accepted_by_the_creation() {
  list.all(
    [1, 600_000, 9_223_372_036_854_775_807],
    fn(value) { list.all(each_term_set_to(value), created_with) },
  )
}

test the_terms_guard_accepts_the_natural_numbers_and_refuses_each_negative_term() {
  and {
    configuration_terms_natural(parameters),
    list.all(each_term_set_to(0), configuration_terms_natural),
    list.all(
      each_term_set_to(-1),
      fn(record) { !configuration_terms_natural(record) },
    ),
  }
}

test the_shape_refuses_a_record_with_a_negative_term_and_accepts_one_with_zero() {
  let registry = registry_of(seed_a)
  and {
    list.all(
      each_term_set_to(0),
      fn(record) {
        configuration_shape(
          application_policy,
          registry,
          configuration_output(registry, record),
        )
      },
    ),
    list.all(
      each_term_set_to(-1),
      fn(record) {
        !configuration_shape(
          application_policy,
          registry,
          configuration_output(registry, record),
        )
      },
    ),
  }
}

test a_booking_does_not_read_a_record_with_a_negative_term() {
  let registry = registry_of(seed_a)
  and {
    configuration_read(
      application_policy,
      registry,
      [configuration_input(registry, parameters, configuration_reference)],
      fn(_) { True },
    ),
    list.all(
      each_term_set_to(-1),
      fn(record) {
        !configuration_read(
          application_policy,
          registry,
          [configuration_input(registry, record, configuration_reference)],
          fn(_) { True },
        )
      },
    ),
  }
}
