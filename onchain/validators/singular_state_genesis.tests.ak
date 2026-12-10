//// Genesis of the state script, against the model's `genesis` (statements
//// `genesis_inversion`, `genesis_writes_state_and_locator`,
//// `genesis_mints_only_state_and_locator`, `genesis_requires_configuration_mint`
//// and the refusals of an application that is not formed or is the state
//// script).
////
//// The guards are tested one function each, so a refused row names the guard
//// that refused it; the validator rows at the end run the whole mint handler.
//// Every refusal row has a passing control that differs from it in the one
//// guard under test.

use aiken/builtin
use aiken/collection/list
use aiken/fuzz
use cardano/address.{Address, Inline, Script, from_script}
use cardano/assets.{Value, add, from_asset, zero}
use cardano/transaction.{
  DatumHash, InlineDatum, NoDatum, Output, OutputReference, Transaction,
}
use singular_state
use singular_state/genesis.{
  Genesis, genesis_application_distinct, genesis_application_formed,
  genesis_configuration, genesis_empty, genesis_invocation,
  genesis_locator_datum, genesis_locator_output, genesis_mint, genesis_output,
  genesis_seed, locator_candidates, locator_datum, state_candidates,
}
use singular_state/preimage.{
  active_token_name, configuration_token_name, locator_token_name,
  state_token_name,
}
use singular_state/state.{LocatorDatum, StateDatum, policy_delta}
use singular_state_fixtures.{
  application_policy, configuration_name, genesis_mint_value,
  genesis_transaction, genesis_transaction_for, genuine_output, locator_name,
  locator_output, locator_output_for, ordinary_output, other_policy,
  other_script, registry_of_seed, root_datum, seed_a, seed_b, seed_c, seed_d,
  seed_fuzzer, seeds, spent, state_name, state_output_for, state_policy,
  token_value,
}

fn genuine() -> Output {
  genuine_output(state_policy, seed_a)
}

fn locator() -> Output {
  locator_output(state_policy, seed_a)
}

/// The state token of `seed` alone, at `quantity`.
fn minted(seed: OutputReference, quantity: Int) -> Value {
  from_asset(state_policy, state_name(seed), quantity)
}

/// The whole state-policy mint of the genesis of `seed`: its state token and
/// its locator.
fn state_and_locator(seed: OutputReference) -> Value {
  minted(seed, 1) |> add(state_policy, locator_name(state_policy, seed), 1)
}

// ---------------------------------------------------------------------------
// genesis-spends-its-seed-once: guard genesisSeed
// ---------------------------------------------------------------------------

test the_seed_is_spent_when_exactly_one_input_spends_it() {
  let inputs = list.map(seeds, spent)
  list.all(seeds, fn(seed) { genesis_seed(seed, inputs) })
}

test the_seed_is_not_spent_when_no_input_spends_it() {
  !genesis_seed(seed_a, [])
}

test the_seed_is_not_spent_by_inputs_that_differ_from_it_in_any_part() {
  // seed_b: the next index of the same transaction; seed_c: the same index of
  // another transaction; seed_d: an index that differs in the high byte only.
  !genesis_seed(seed_a, [spent(seed_b), spent(seed_c), spent(seed_d)])
}

test the_seed_is_not_spent_once_when_two_inputs_spend_it() {
  !genesis_seed(seed_a, [spent(seed_a), spent(seed_a)])
}

test the_seed_is_not_spent_once_when_two_of_three_inputs_spend_it() {
  !genesis_seed(seed_a, [spent(seed_a), spent(seed_b), spent(seed_a)])
}

// ---------------------------------------------------------------------------
// genesis-spends-its-seed-once: guard genesisInvocation
// ---------------------------------------------------------------------------

test the_state_policy_is_invoked_when_it_is_minted() {
  genesis_invocation(state_policy, minted(seed_a, 1))
}

test the_state_policy_is_invoked_when_other_policies_are_minted_too() {
  genesis_invocation(
    state_policy,
    minted(seed_a, 1) |> add(other_policy, #"01", 1),
  )
}

test the_state_policy_is_not_invoked_by_an_empty_mint() {
  !genesis_invocation(state_policy, zero)
}

test the_state_policy_is_not_invoked_by_the_mint_of_another_policy() {
  !genesis_invocation(
    state_policy,
    from_asset(other_policy, state_name(seed_a), 1),
  )
}

// ---------------------------------------------------------------------------
// the application is a script hash that is not the state script: guards
// genesisApplicationFormed and genesisApplicationDistinct
// ---------------------------------------------------------------------------

test an_application_of_28_bytes_is_formed() {
  genesis_application_formed(application_policy) && genesis_application_formed(
    #"00000000000000000000000000000000000000000000000000000000",
  )
}

test an_application_that_is_not_28_bytes_is_not_formed() {
  list.all(
    [
      #"", #"a9",
      // 27 bytes
      #"a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9",
      // 29 bytes
      #"a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9",
      // 32 bytes
      #"a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9",
    ],
    fn(application) { !genesis_application_formed(application) },
  )
}

test an_application_other_than_the_state_script_is_distinct() {
  genesis_application_distinct(state_policy, application_policy) && genesis_application_distinct(
    state_policy,
    other_script,
  )
}

test the_state_script_is_not_its_own_application() {
  !genesis_application_distinct(state_policy, state_policy)
}

// ---------------------------------------------------------------------------
// genesis-mints-exactly-state-and-locator: guard genesisMint, and the whole-
// policy comparison it is built on
// ---------------------------------------------------------------------------

fn mint_of(seed: OutputReference, mint: Value) -> Bool {
  genesis_mint(state_policy, seed, application_policy, mint)
}

test the_mint_is_one_state_token_and_one_locator_named_from_each_seed() {
  list.all(seeds, fn(seed) { mint_of(seed, state_and_locator(seed)) })
}

test other_policies_may_mint_beside_the_state_token_and_the_locator() {
  mint_of(seed_a, state_and_locator(seed_a) |> add(other_policy, #"01", 5))
}

test the_application_may_mint_beside_the_state_token_and_the_locator() {
  mint_of(
    seed_a,
    genesis_mint_value(state_policy, seed_a)
      |> add(application_policy, #"01", 5),
  )
}

test no_mint_is_not_the_genesis_mint() {
  !mint_of(seed_a, zero)
}

test the_state_token_without_the_locator_is_not_the_genesis_mint() {
  !mint_of(seed_a, minted(seed_a, 1))
}

test the_locator_without_the_state_token_is_not_the_genesis_mint() {
  !mint_of(
    seed_a,
    from_asset(state_policy, locator_name(state_policy, seed_a), 1),
  )
}

test two_state_tokens_are_not_the_genesis_mint() {
  !mint_of(
    seed_a,
    minted(seed_a, 2)
      |> add(state_policy, locator_name(state_policy, seed_a), 1),
  )
}

test two_locators_are_not_the_genesis_mint() {
  !mint_of(
    seed_a,
    minted(seed_a, 1)
      |> add(state_policy, locator_name(state_policy, seed_a), 2),
  )
}

test burning_the_state_token_or_the_locator_is_not_the_genesis_mint() {
  and {
    !mint_of(
      seed_a,
      minted(seed_a, -1)
        |> add(state_policy, locator_name(state_policy, seed_a), 1),
    ),
    !mint_of(
      seed_a,
      minted(seed_a, 1)
        |> add(state_policy, locator_name(state_policy, seed_a), -1),
    ),
  }
}

test a_token_named_from_another_seed_is_not_the_genesis_mint() {
  list.all(
    seeds,
    fn(seed) {
      list.all(
        seeds,
        fn(other) { other == seed || !mint_of(seed, state_and_locator(other)) },
      )
    },
  )
}

test a_state_name_of_another_application_is_not_the_genesis_mint() {
  let registry =
    preimage.RegistryIdentity {
      policy: state_policy,
      name: state_token_name(seed_a, other_policy),
    }
  !mint_of(
    seed_a,
    from_asset(state_policy, registry.name, 1)
      |> add(state_policy, locator_token_name(registry), 1),
  )
}

test the_name_under_another_policy_is_not_the_genesis_mint() {
  !genesis_mint(
    state_policy,
    seed_a,
    application_policy,
    from_asset(other_policy, state_name(seed_a), 1)
      |> add(other_policy, locator_name(state_policy, seed_a), 1),
  )
}

test a_second_name_minted_under_the_state_policy_is_not_the_genesis_mint() {
  !mint_of(
    seed_a,
    state_and_locator(seed_a) |> add(state_policy, state_name(seed_b), 1),
  )
}

test the_locator_of_another_registry_is_not_part_of_the_genesis_mint() {
  !mint_of(
    seed_a,
    state_and_locator(seed_a)
      |> add(state_policy, locator_name(state_policy, seed_b), 1),
  )
}

test an_active_token_minted_beside_the_state_token_is_not_the_genesis_mint() {
  !mint_of(
    seed_a,
    state_and_locator(seed_a)
      |> add(
          state_policy,
          active_token_name(registry_of_seed(state_policy, seed_a), #"6b"),
          1,
        ),
  )
}

test a_second_name_burned_under_the_state_policy_is_not_the_genesis_mint() {
  !mint_of(
    seed_a,
    state_and_locator(seed_a) |> add(state_policy, state_name(seed_b), -1),
  )
}

test a_second_name_that_is_not_a_state_name_is_not_the_genesis_mint() {
  !mint_of(seed_a, state_and_locator(seed_a) |> add(state_policy, #"", 1))
}

test the_policy_delta_of_nothing_is_nothing() {
  policy_delta(zero, state_policy, [])
}

test the_policy_delta_of_nothing_is_not_a_mint() {
  !policy_delta(minted(seed_a, 1), state_policy, [])
}

test the_policy_delta_sums_the_expected_quantities_of_one_name() {
  let name = state_name(seed_a)
  let expected: Pairs<assets.AssetName, Int> = [Pair(name, 1), Pair(name, 2)]
  policy_delta(minted(seed_a, 3), state_policy, expected) && !policy_delta(
    minted(seed_a, 1),
    state_policy,
    expected,
  )
}

test the_policy_delta_requires_every_expected_name() {
  let a = state_name(seed_a)
  let b = state_name(seed_b)
  let expected: Pairs<assets.AssetName, Int> = [Pair(a, 1), Pair(b, -1)]
  policy_delta(
    minted(seed_a, 1) |> add(state_policy, b, -1),
    state_policy,
    expected,
  ) && !policy_delta(minted(seed_a, 1), state_policy, expected)
}

// ---------------------------------------------------------------------------
// genesis-has-one-recognised-state-output: the candidates and guard
// genesisOutput
// ---------------------------------------------------------------------------

fn candidates_of(outputs: List<Output>) -> List<Output> {
  state_candidates(state_policy, seed_a, application_policy, outputs)
}

fn output_of(candidates: List<Output>) -> Bool {
  genesis_output(state_policy, seed_a, application_policy, candidates)
}

test the_candidates_are_the_outputs_that_carry_the_state_token() {
  candidates_of([ordinary_output, genuine(), ordinary_output, locator()]) == [
    genuine(),
  ]
}

test an_output_with_the_name_under_another_policy_is_not_a_candidate() {
  let other =
    Output {
      ..genuine(),
      value: token_value(other_policy, state_name(seed_a), 1),
    }
  candidates_of([other]) == []
}

test an_output_with_the_token_of_another_seed_is_not_a_candidate() {
  candidates_of([genuine_output(state_policy, seed_b)]) == []
}

test an_output_with_the_token_of_another_application_is_not_a_candidate() {
  candidates_of([state_output_for(state_policy, seed_a, other_policy)]) == []
}

test an_output_with_the_token_at_any_quantity_is_a_candidate() {
  let heavy =
    Output {
      ..genuine(),
      value: token_value(state_policy, state_name(seed_a), 2),
    }
  candidates_of([heavy]) == [heavy]
}

test one_recognised_candidate_is_the_genesis_output() {
  list.all(
    seeds,
    fn(seed) {
      genesis_output(
        state_policy,
        seed,
        application_policy,
        [genuine_output(state_policy, seed)],
      )
    },
  )
}

test no_candidate_is_not_the_genesis_output() {
  !output_of([])
}

test two_candidates_are_not_the_genesis_output() {
  !output_of([genuine(), genuine()])
}

test a_candidate_that_is_not_recognised_is_not_the_genesis_output() {
  list.all(
    [
      Output { ..genuine(), address: from_script(other_script) },
      Output { ..genuine(), datum: NoDatum },
      Output {
        ..genuine(),
        address: Address {
          payment_credential: Script(state_policy),
          stake_credential: Some(Inline(Script(other_script))),
        },
      },
      Output {
        ..genuine(),
        value: token_value(state_policy, state_name(seed_a), 2),
      },
      Output {
        ..genuine(),
        value: token_value(state_policy, state_name(seed_a), 1)
          |> add(other_policy, #"01", 1),
      },
    ],
    fn(candidate) { !output_of([candidate]) },
  )
}

test a_recognised_candidate_beside_an_unrecognised_one_is_not_the_genesis_output() {
  !output_of([genuine(), Output { ..genuine(), datum: NoDatum }])
}

// ---------------------------------------------------------------------------
// genesis-root-is-empty: guard genesisEmpty
// ---------------------------------------------------------------------------

test the_candidate_with_the_empty_root_is_empty() {
  genesis_empty([genuine()])
}

test a_candidate_with_another_root_is_not_empty() {
  list.all(
    [
      #"", #"00",
      #"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      // the empty root with a byte appended
      #"000000000000000000000000000000000000000000000000000000000000000000",
    ],
    fn(root) {
      !genesis_empty([Output { ..genuine(), datum: root_datum(root) }])
    },
  )
}

test a_candidate_without_a_root_datum_is_not_empty() {
  list.all(
    [
      NoDatum,
      DatumHash(
        #"0404040404040404040404040404040404040404040404040404040404040404",
      ),
      InlineDatum(
        builtin.b_data(
          #"0000000000000000000000000000000000000000000000000000000000000000",
        ),
      ),
    ],
    fn(datum) { !genesis_empty([Output { ..genuine(), datum }]) },
  )
}

test one_candidate_with_a_root_among_empty_ones_is_not_empty() {
  !genesis_empty([genuine(), Output { ..genuine(), datum: root_datum(#"aa") }])
}

// ---------------------------------------------------------------------------
// genesis-writes-one-locator: the candidates, guards genesisLocatorOutput and
// genesisLocatorDatum
// ---------------------------------------------------------------------------

fn locators_of(outputs: List<Output>) -> List<Output> {
  locator_candidates(state_policy, seed_a, application_policy, outputs)
}

fn locator_output_ok(locators: List<Output>) -> Bool {
  genesis_locator_output(state_policy, seed_a, application_policy, locators)
}

test the_locator_candidates_are_the_outputs_that_carry_the_locator_token() {
  locators_of([ordinary_output, genuine(), locator(), ordinary_output]) == [
    locator(),
  ]
}

test the_locator_of_another_registry_is_not_a_candidate() {
  locators_of(
    [
      locator_output(state_policy, seed_b),
      locator_output_for(state_policy, seed_a, other_policy),
    ],
  ) == []
}

test one_locator_alone_at_the_state_script_is_the_locator_output() {
  list.all(
    seeds,
    fn(seed) {
      genesis_locator_output(
        state_policy,
        seed,
        application_policy,
        [locator_output(state_policy, seed)],
      )
    },
  )
}

test no_locator_is_not_the_locator_output() {
  !locator_output_ok([])
}

test two_locators_are_not_the_locator_output() {
  !locator_output_ok([locator(), locator()])
}

test a_locator_that_is_misplaced_is_not_the_locator_output() {
  list.all(
    [
      // at another script
      Output { ..locator(), address: from_script(other_script) },
      // at the state script with a stake credential
      Output {
        ..locator(),
        address: Address {
          payment_credential: Script(state_policy),
          stake_credential: Some(Inline(Script(other_script))),
        },
      },
      // holding the locator twice
      Output {
        ..locator(),
        value: token_value(state_policy, locator_name(state_policy, seed_a), 2),
      },
      // holding another token beside the locator
      Output {
        ..locator(),
        value: token_value(state_policy, locator_name(state_policy, seed_a), 1)
          |> add(other_policy, #"01", 1),
      },
      // holding the state token beside the locator
      Output {
        ..locator(),
        value: token_value(state_policy, locator_name(state_policy, seed_a), 1)
          |> add(state_policy, state_name(seed_a), 1),
      },
    ],
    fn(output) { !locator_output_ok([output]) },
  )
}

/// The seed as plain data.
fn seed_data() -> Data {
  builtin.constr_data(
    0,
    [builtin.b_data(seed_a.transaction_id), builtin.i_data(seed_a.output_index)],
  )
}

fn datum_ok(locators: List<Output>) -> Bool {
  genesis_locator_datum(seed_a, application_policy, locators)
}

test the_locator_that_records_its_seed_and_application_has_the_locator_datum() {
  list.all(
    seeds,
    fn(seed) {
      genesis_locator_datum(
        seed,
        application_policy,
        [locator_output(state_policy, seed)],
      )
    },
  )
}

test a_locator_that_records_another_seed_or_application_has_not_the_datum() {
  list.all(
    [
      InlineDatum(
        LocatorDatum { seed: seed_b, application: application_policy },
      ),
      InlineDatum(LocatorDatum { seed: seed_a, application: other_policy }),
      InlineDatum(LocatorDatum { seed: seed_a, application: #"" }),
    ],
    fn(datum) { !datum_ok([Output { ..locator(), datum }]) },
  )
}

test a_locator_without_a_locator_record_has_not_the_datum() {
  list.all(
    [
      NoDatum,
      DatumHash(
        #"0404040404040404040404040404040404040404040404040404040404040404",
      ),
      // a state datum
      InlineDatum(StateDatum { root: #"aa" }),
      // the seed alone
      InlineDatum(builtin.constr_data(1, [seed_data()])),
      // a record under the constructor of the state datum
      InlineDatum(
        builtin.constr_data(
          0,
          [seed_data(), builtin.b_data(application_policy)],
        ),
      ),
    ],
    fn(datum) { !datum_ok([Output { ..locator(), datum }]) },
  )
}

test the_locator_datum_is_the_one_the_creation_writes() {
  locator_datum(seed_a, application_policy) == locator().datum
}

// ---------------------------------------------------------------------------
// genesis-requires-the-configuration-token: guard genesisConfiguration
// ---------------------------------------------------------------------------

fn configuration_ok(mint: Value) -> Bool {
  genesis_configuration(state_policy, seed_a, application_policy, mint)
}

test the_configuration_token_of_the_registry_minted_once_is_required() {
  configuration_ok(genesis_mint_value(state_policy, seed_a))
}

test no_configuration_token_is_not_the_configuration_mint() {
  !configuration_ok(state_and_locator(seed_a))
}

test two_configuration_tokens_are_not_the_configuration_mint() {
  !configuration_ok(
    state_and_locator(seed_a)
      |> add(application_policy, configuration_name(state_policy, seed_a), 2),
  )
}

test burning_the_configuration_token_is_not_the_configuration_mint() {
  !configuration_ok(
    state_and_locator(seed_a)
      |> add(application_policy, configuration_name(state_policy, seed_a), -1),
  )
}

test an_unrelated_mint_of_the_application_is_not_the_configuration_mint() {
  !configuration_ok(
    state_and_locator(seed_a) |> add(application_policy, #"01", 1),
  )
}

test the_configuration_token_of_another_registry_is_not_the_configuration_mint() {
  !configuration_ok(
    state_and_locator(seed_a)
      |> add(application_policy, configuration_name(state_policy, seed_b), 1),
  )
}

test the_configuration_name_under_another_policy_is_not_the_configuration_mint() {
  list.all(
    [other_policy, state_policy],
    fn(policy) {
      !configuration_ok(
        state_and_locator(seed_a)
          |> add(policy, configuration_name(state_policy, seed_a), 1),
      )
    },
  )
}

test the_configuration_name_is_the_application_configuration_of_the_registry() {
  configuration_name(state_policy, seed_a) == configuration_token_name(
    registry_of_seed(state_policy, seed_a),
  )
}

// ---------------------------------------------------------------------------
// The mint handler of the validator
// ---------------------------------------------------------------------------

fn mint_with(
  seed: OutputReference,
  application: ByteArray,
  tx: Transaction,
) -> Bool {
  singular_state.singular_state.mint(
    Genesis { seed, application },
    state_policy,
    tx,
  )
}

fn mint(redeemer_seed: OutputReference, tx: Transaction) -> Bool {
  mint_with(redeemer_seed, application_policy, tx)
}

fn valid() -> Transaction {
  genesis_transaction(state_policy, seed_a)
}

test the_validator_accepts_the_genesis_of_every_seed() {
  list.all(
    seeds,
    fn(seed) { mint(seed, genesis_transaction(state_policy, seed)) },
  )
}

test the_validator_accepts_genesis_beside_ordinary_inputs_outputs_and_other_mints() {
  let tx = valid()
  mint(
    seed_a,
    Transaction {
      ..tx,
      inputs: list.concat([spent(seed_b), spent(seed_c)], tx.inputs),
      outputs: [ordinary_output, ..list.concat(tx.outputs, [ordinary_output])],
      mint: tx.mint |> add(other_policy, #"01", 7),
    },
  )
}

test the_validator_accepts_the_same_seed_opened_with_another_application() {
  mint_with(
    seed_a,
    other_script,
    genesis_transaction_for(state_policy, seed_a, other_script),
  )
}

test the_validator_refuses_a_seed_that_is_not_spent() {
  !mint(seed_a, Transaction { ..valid(), inputs: [spent(seed_b)] })
}

test the_validator_refuses_a_seed_that_is_only_a_reference_input() {
  !mint(
    seed_a,
    Transaction { ..valid(), inputs: [], reference_inputs: [spent(seed_a)] },
  )
}

test the_validator_refuses_a_seed_spent_twice() {
  !mint(
    seed_a,
    Transaction { ..valid(), inputs: [spent(seed_a), spent(seed_a)] },
  )
}

test the_validator_refuses_a_redeemer_seed_that_the_mint_and_output_do_not_name() {
  // the transaction creates the state of seed_a and spends seed_a; the
  // redeemer claims seed_b, which is spent as well
  !mint(
    seed_b,
    Transaction { ..valid(), inputs: [spent(seed_a), spent(seed_b)] },
  )
}

test the_validator_refuses_a_redeemer_application_that_the_mint_and_output_do_not_name() {
  // the transaction opens seed_a with the application of the fixtures; the
  // redeemer claims another application
  !mint_with(seed_a, other_policy, valid())
}

test the_validator_refuses_an_application_that_is_not_28_bytes() {
  let short = #"a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9a9"
  !mint_with(
    seed_a,
    short,
    genesis_transaction_for(state_policy, seed_a, short),
  )
}

test the_validator_refuses_the_state_script_as_its_own_application() {
  !mint_with(
    seed_a,
    state_policy,
    genesis_transaction_for(state_policy, seed_a, state_policy),
  )
}

test the_validator_refuses_a_second_state_token() {
  let tx = valid()
  !mint(
    seed_a,
    Transaction {
      ..tx,
      mint: tx.mint |> add(state_policy, state_name(seed_b), 1),
    },
  )
}

test the_validator_refuses_two_state_tokens_of_one_name() {
  let tx = valid()
  !mint(
    seed_a,
    Transaction {
      ..tx,
      mint: tx.mint |> add(state_policy, state_name(seed_a), 1),
    },
  )
}

test the_validator_refuses_a_mint_with_no_state_token() {
  !mint(seed_a, Transaction { ..valid(), mint: zero })
}

test the_validator_refuses_a_state_token_named_from_another_seed() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      mint: genesis_mint_value(state_policy, seed_b),
      outputs: [
        genuine_output(state_policy, seed_b),
        locator_output(state_policy, seed_b),
      ],
    },
  )
}

test the_validator_refuses_a_transaction_with_no_state_output() {
  !mint(
    seed_a,
    Transaction { ..valid(), outputs: [ordinary_output, locator()] },
  )
}

test the_validator_refuses_two_outputs_with_the_state_token() {
  !mint(
    seed_a,
    Transaction { ..valid(), outputs: [genuine(), genuine(), locator()] },
  )
}

test the_validator_refuses_a_state_output_at_another_script() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [
        Output { ..genuine(), address: from_script(other_script) },
        locator(),
      ],
    },
  )
}

test the_validator_refuses_a_state_output_with_a_stake_credential() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [
        Output {
          ..genuine(),
          address: Address {
            payment_credential: Script(state_policy),
            stake_credential: Some(Inline(Script(other_script))),
          },
        },
        locator(),
      ],
    },
  )
}

test the_validator_refuses_a_state_output_with_an_extra_token() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [
        Output {
          ..genuine(),
          value: token_value(state_policy, state_name(seed_a), 1)
            |> add(other_policy, #"01", 1),
        },
        locator(),
      ],
    },
  )
}

test the_validator_refuses_a_state_output_without_a_root_datum() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [Output { ..genuine(), datum: NoDatum }, locator()],
    },
  )
}

test the_validator_refuses_a_state_output_with_a_root_that_is_not_empty() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [Output { ..genuine(), datum: root_datum(#"aa") }, locator()],
    },
  )
}

// A locator that is missing or wrong refuses the genesis, one fault at a time.

test the_validator_refuses_a_genesis_without_a_locator_output() {
  !mint(seed_a, Transaction { ..valid(), outputs: [genuine()] })
}

test the_validator_refuses_a_genesis_that_mints_no_locator() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      mint: minted(seed_a, 1)
        |> add(application_policy, configuration_name(state_policy, seed_a), 1),
    },
  )
}

test the_validator_refuses_two_locator_outputs() {
  !mint(
    seed_a,
    Transaction { ..valid(), outputs: [genuine(), locator(), locator()] },
  )
}

test the_validator_refuses_a_locator_at_another_script() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [
        genuine(),
        Output { ..locator(), address: from_script(other_script) },
      ],
    },
  )
}

test the_validator_refuses_a_locator_with_a_stake_credential() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [
        genuine(),
        Output {
          ..locator(),
          address: Address {
            payment_credential: Script(state_policy),
            stake_credential: Some(Inline(Script(other_script))),
          },
        },
      ],
    },
  )
}

test the_validator_refuses_a_locator_with_an_extra_token() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [
        genuine(),
        Output {
          ..locator(),
          value: token_value(
            state_policy,
            locator_name(state_policy, seed_a),
            1,
          )
            |> add(other_policy, #"01", 1),
        },
      ],
    },
  )
}

test the_validator_refuses_a_locator_that_records_another_seed_or_application() {
  list.all(
    [
      LocatorDatum { seed: seed_b, application: application_policy },
      LocatorDatum { seed: seed_a, application: other_policy },
    ],
    fn(record) {
      !mint(
        seed_a,
        Transaction {
          ..valid(),
          outputs: [
            genuine(),
            Output { ..locator(), datum: InlineDatum(record) },
          ],
        },
      )
    },
  )
}

test the_validator_refuses_a_locator_with_no_inline_record() {
  list.all(
    [NoDatum, DatumHash(#"04")],
    fn(datum) {
      !mint(
        seed_a,
        Transaction {
          ..valid(),
          outputs: [genuine(), Output { ..locator(), datum }],
        },
      )
    },
  )
}

test the_validator_refuses_the_state_token_and_the_locator_in_one_output() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      outputs: [
        Output {
          ..genuine(),
          value: token_value(state_policy, state_name(seed_a), 1)
            |> add(state_policy, locator_name(state_policy, seed_a), 1),
        },
      ],
    },
  )
}

// The application's configuration token is required, once.

test the_validator_refuses_a_genesis_without_the_configuration_mint() {
  !mint(seed_a, Transaction { ..valid(), mint: state_and_locator(seed_a) })
}

test the_validator_refuses_an_unrelated_mint_of_the_application_instead() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      mint: state_and_locator(seed_a) |> add(application_policy, #"01", 1),
    },
  )
}

test the_validator_refuses_the_configuration_token_of_another_registry() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      mint: state_and_locator(seed_a)
        |> add(application_policy, configuration_name(state_policy, seed_b), 1),
    },
  )
}

test the_validator_refuses_the_configuration_token_minted_twice() {
  let tx = valid()
  !mint(
    seed_a,
    Transaction {
      ..tx,
      mint: tx.mint
        |> add(application_policy, configuration_name(state_policy, seed_a), 1),
    },
  )
}

test the_validator_refuses_the_configuration_name_under_another_policy() {
  !mint(
    seed_a,
    Transaction {
      ..valid(),
      mint: state_and_locator(seed_a)
        |> add(other_policy, configuration_name(state_policy, seed_a), 1),
    },
  )
}

// ---------------------------------------------------------------------------
// Properties over every seed
// ---------------------------------------------------------------------------

test prop_genesis_is_accepted_for_every_seed(seed via seed_fuzzer()) {
  mint(seed, genesis_transaction(state_policy, seed))
}

test prop_genesis_of_one_seed_never_creates_the_state_of_another(
  pair via fuzz.tuple(seed_fuzzer(), seed_fuzzer()),
) {
  let (seed, other) = pair
  seed == other || !mint(seed, genesis_transaction(state_policy, other))
}

test prop_genesis_of_one_application_never_creates_the_state_of_another(
  seed via seed_fuzzer(),
) {
  !mint_with(
    seed,
    other_script,
    genesis_transaction_for(state_policy, seed, application_policy),
  ) && !mint(seed, genesis_transaction_for(state_policy, seed, other_script))
}
