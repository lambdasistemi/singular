//// The state script spends only the opened state, against the model's `fold`
//// (statements `spend_refuses_locator`, `spend_refuses_other_inputs`,
//// `fold_approvals_under_opened_application` and
//// `fold_pairing_under_opened_application`): the compiled handlers of the
//// validator refuse a locator, in the fold that spends it beside the state and
//// recreates it unchanged, and a spend whose opening names another seed or
//// another application, and accept the valid fold the refusals differ from.
////
//// Every refusal row differs from the accepted fold in one part and has the
//// accepted fold as its control.

use aiken/builtin
use aiken/collection/list
use cardano/address.{Address, Inline, Script}
use cardano/assets.{add, from_lovelace, zero}
use cardano/transaction.{
  InlineDatum, Input, Output, OutputReference, Transaction,
}
use singular_state
use singular_state/fold.{Fold, StateSpend, fold_spends_only_state}
use singular_state/genesis.{Folded, locator_datum}
use singular_state/preimage.{active_token_name}
use singular_state/state.{LocatorDatum}
use singular_state_fixtures.{
  application_policy, locator_name, locator_output, ordinary_output,
  other_policy, other_script, seed_a, seed_b, spent, state_name, state_policy,
}
use singular_state_fold_fixtures.{
  Registration, Scenario, approval_of, changes_of, funding_reference,
  redeemer_of, registry_of, request_input, state_input, state_reference,
  three_registrations, transaction_of,
}

// ---------------------------------------------------------------------------
// The scripts of a transaction, run as the ledger runs them
// ---------------------------------------------------------------------------

/// Where the locator of the registry sits.
const locator_reference: OutputReference =
  OutputReference {
    transaction_id: #"4c4f4341544f5200000000000000000000000000000000000000000000000000",
    output_index: 0,
  }

fn locator_input() -> Input {
  Input {
    output_reference: locator_reference,
    output: locator_output(state_policy, seed_a),
  }
}

/// The datum a script sees for its own input.
fn datum_of(input: Input) -> Option<Data> {
  when input.output.datum is {
    InlineDatum(data) -> Some(data)
    _ -> None
  }
}

fn spend_handler(input: Input, redeemer: StateSpend, tx: Transaction) -> Bool {
  singular_state.singular_state.spend(
    datum_of(input),
    redeemer,
    input.output_reference,
    tx,
  )
}

/// Every script the ledger runs for `tx`: the mint handler when the state
/// policy is minted, and the spend handler of each input at the state script,
/// each with the redeemer of the fold.
fn ledger_accepts(redeemer: StateSpend, tx: Transaction) -> Bool {
  let minting =
    if list.has(assets.policies(tx.mint), state_policy) {
      singular_state.singular_state.mint(Folded, state_policy, tx)
    } else {
      True
    }
  minting && list.all(
    list.filter(
      tx.inputs,
      fn(input) {
        input.output.address.payment_credential == Script(state_policy)
      },
    ),
    fn(input) { spend_handler(input, redeemer, tx) },
  )
}

fn scenario() -> Scenario {
  three_registrations()
}

fn valid() -> Transaction {
  transaction_of(scenario())
}

fn redeemer() -> StateSpend {
  redeemer_of(scenario())
}

/// The fold with the locator spent beside the state and recreated unchanged.
fn with_locator_spent_and_recreated(tx: Transaction) -> Transaction {
  Transaction {
    ..tx,
    inputs: list.concat(tx.inputs, [locator_input()]),
    outputs: list.concat(tx.outputs, [locator_output(state_policy, seed_a)]),
  }
}

// ---------------------------------------------------------------------------
// The control: the valid fold is accepted by every script it runs
// ---------------------------------------------------------------------------

test the_valid_fold_is_accepted_by_every_script() {
  ledger_accepts(redeemer(), valid())
}

test the_valid_fold_is_accepted_by_the_spend_handler_of_the_state() {
  spend_handler(state_input(seed_a, scenario().before), redeemer(), valid())
}

test the_valid_fold_may_spend_ordinary_inputs_and_other_scripts_beside_the_state() {
  let tx = valid()
  ledger_accepts(
    redeemer(),
    Transaction {
      ..tx,
      inputs: list.concat(tx.inputs, [spent(locator_reference)]),
    },
  )
}

// ---------------------------------------------------------------------------
// spend-only-opened-state: a locator spent beside a valid fold
// ---------------------------------------------------------------------------

test a_valid_fold_that_also_spends_and_recreates_the_locator_is_refused_by_the_state_handler() {
  let tx = with_locator_spent_and_recreated(valid())
  and {
    // the control: the same fold without the locator
    spend_handler(state_input(seed_a, scenario().before), redeemer(), valid()),
    !spend_handler(state_input(seed_a, scenario().before), redeemer(), tx),
  }
}

test a_valid_fold_that_also_spends_and_recreates_the_locator_is_refused_by_the_locator_handler() {
  let tx = with_locator_spent_and_recreated(valid())
  !spend_handler(locator_input(), redeemer(), tx)
}

test a_valid_fold_that_also_spends_and_recreates_the_locator_is_refused_by_the_ledger_scripts() {
  and {
    ledger_accepts(redeemer(), valid()),
    !ledger_accepts(redeemer(), with_locator_spent_and_recreated(valid())),
  }
}

test a_locator_recreated_with_another_record_is_refused_too() {
  let tx = with_locator_spent_and_recreated(valid())
  !ledger_accepts(
    redeemer(),
    Transaction {
      ..tx,
      outputs: list.concat(
        valid().outputs,
        [
          Output {
            ..locator_output(state_policy, seed_a),
            datum: InlineDatum(
              LocatorDatum { seed: seed_b, application: other_policy },
            ),
          },
        ],
      ),
    },
  )
}

test the_locator_is_refused_whatever_redeemer_it_is_spent_with() {
  let tx = with_locator_spent_and_recreated(valid())
  let by_other_seed =
    Fold {
      seed: seed_b,
      application: application_policy,
      changes: changes_of(scenario()),
    }
  let by_other_application =
    Fold {
      seed: seed_a,
      application: other_policy,
      changes: changes_of(scenario()),
    }
  let by_no_change =
    Fold { seed: seed_a, application: application_policy, changes: [] }
  list.all(
    [redeemer(), by_other_seed, by_other_application, by_no_change],
    fn(each) { !spend_handler(locator_input(), each, tx) },
  )
}

test a_locator_spent_alone_is_refused() {
  let tx =
    Transaction {
      ..valid(),
      inputs: [locator_input()],
      outputs: [locator_output(state_policy, seed_a)],
      mint: assets.zero,
    }
  !spend_handler(locator_input(), redeemer(), tx)
}

test the_locator_of_another_registry_is_refused_beside_the_fold() {
  let other =
    Input {
      output_reference: locator_reference,
      output: locator_output(state_policy, seed_b),
    }
  let tx = valid()
  !ledger_accepts(
    redeemer(),
    Transaction {
      ..tx,
      inputs: list.concat(tx.inputs, [other]),
      outputs: list.concat(tx.outputs, [other.output]),
    },
  )
}

// ---------------------------------------------------------------------------
// spend-only-opened-state: guard foldSpendsOnlyState
// ---------------------------------------------------------------------------

fn only_state(inputs: List<Input>) -> Bool {
  fold_spends_only_state(state_policy, state_reference, inputs)
}

test the_state_alone_among_ordinary_inputs_is_the_only_state_spent() {
  only_state([spent(funding_reference), state_input(seed_a, [])]) && only_state(
    [state_input(seed_a, [])],
  )
}

test inputs_at_other_scripts_are_not_state_inputs() {
  only_state(
    [
      state_input(seed_a, []),
      Input {
        output_reference: locator_reference,
        output: Output {
          ..locator_output(state_policy, seed_a),
          address: address.from_script(other_script),
        },
      },
    ],
  )
}

test a_locator_beside_the_state_is_not_the_only_state_spent() {
  !only_state([state_input(seed_a, []), locator_input()])
}

test the_state_of_another_registry_beside_the_state_is_not_the_only_state_spent() {
  let other =
    Input {
      output_reference: locator_reference,
      output: Output {
        ..state_input(seed_b, []).output,
        value: state_input(seed_b, []).output.value,
      },
    }
  !only_state([state_input(seed_a, []), other])
}

test any_input_at_the_state_script_beside_the_state_is_not_the_only_state_spent() {
  let anything =
    Input {
      output_reference: locator_reference,
      output: Output {
        ..ordinary_output,
        address: address.from_script(state_policy),
      },
    }
  !only_state([state_input(seed_a, []), anything])
}

test an_input_at_the_state_script_with_a_stake_credential_is_still_a_state_script_input() {
  // the guard reads the payment credential
  let staked =
    Input {
      output_reference: locator_reference,
      output: Output {
        ..ordinary_output,
        address: Address {
          payment_credential: Script(state_policy),
          stake_credential: Some(Inline(Script(other_script))),
        },
      },
    }
  !only_state([state_input(seed_a, []), staked])
}

// ---------------------------------------------------------------------------
// fold-opens-the-state-name: the seed and application of the redeemer
// ---------------------------------------------------------------------------

fn fold_opened_with(seed: OutputReference, application: ByteArray) -> StateSpend {
  Fold { seed, application, changes: changes_of(scenario()) }
}

test the_fold_opened_with_the_seed_and_application_of_the_state_is_accepted() {
  ledger_accepts(fold_opened_with(seed_a, application_policy), valid())
}

test a_fold_opened_with_another_seed_is_refused() {
  !ledger_accepts(fold_opened_with(seed_b, application_policy), valid())
}

test a_fold_opened_with_another_application_is_refused() {
  list.all(
    [other_policy, other_script, state_policy, #""],
    fn(application) {
      !ledger_accepts(fold_opened_with(seed_a, application), valid())
    },
  )
}

test the_state_of_another_seed_is_refused_under_the_opening_of_this_one() {
  // the transaction folds the state of seed_b; the redeemer opens seed_a
  let other = Scenario { ..scenario(), seed: seed_b }
  and {
    ledger_accepts(redeemer_of(other), transaction_of(other)),
    !ledger_accepts(redeemer(), transaction_of(other)),
  }
}

test the_state_opened_with_its_own_application_is_accepted_whatever_the_seed() {
  let other = Scenario { ..scenario(), seed: seed_b }
  ledger_accepts(redeemer_of(other), transaction_of(other))
}

// ---------------------------------------------------------------------------
// fold-under-opened-application: approvals only under the opened application
// ---------------------------------------------------------------------------

test an_approval_of_another_application_is_not_accepted() {
  // the state is opened correctly; the requests carry, and the fold burns,
  // approvals of the same changes under another application
  let registry = registry_of(seed_a)
  let registrations = scenario().registrations
  let foreign_request =
    fn(registration: Registration) {
      Input {
        output_reference: registration.request,
        output: Output {
          ..request_input(registry, registration).output,
          value: from_lovelace(registration.deposit + 1_000_000)
            |> add(other_policy, approval_of(registry, registration), 1),
        },
      }
    }
  let foreign_mint =
    list.foldl(
      registrations,
      zero,
      fn(registration: Registration, mint) {
        mint
          |> add(
              registry.policy,
              active_token_name(registry, registration.key),
              1,
            )
          |> add(other_policy, approval_of(registry, registration), -1)
      },
    )
  let tx = valid()
  let foreign =
    Transaction {
      ..tx,
      inputs: [
        spent(funding_reference),
        state_input(seed_a, scenario().before),
        ..list.map(registrations, foreign_request)
      ],
      mint: foreign_mint,
    }
  and {
    ledger_accepts(redeemer(), tx),
    !ledger_accepts(redeemer(), foreign),
    // the same fold opened under the foreign application is refused too
    !ledger_accepts(fold_opened_with(seed_a, other_policy), foreign),
  }
}

test the_mint_of_the_fold_holds_only_active_tokens_of_the_registry() {
  let tx = valid()
  and {
    ledger_accepts(redeemer(), tx),
    // a second locator minted by the fold
    !ledger_accepts(
      redeemer(),
      Transaction {
        ..tx,
        mint: tx.mint
          |> add(state_policy, locator_name(state_policy, seed_a), 1),
      },
    ),
    // a state token of another registry minted by the fold
    !ledger_accepts(
      redeemer(),
      Transaction {
        ..tx,
        mint: tx.mint |> add(state_policy, state_name(seed_b), 1),
      },
    ),
  }
}

// ---------------------------------------------------------------------------
// fold-continues-at-the-same-address-with-the-root-only: guards foldAddress
// and foldTrie through the handler
// ---------------------------------------------------------------------------

fn continuation_index() -> Int {
  1
}

fn with_state_output(tx: Transaction, output: Output) -> Transaction {
  Transaction {
    ..tx,
    outputs: list.indexed_map(
      tx.outputs,
      fn(at, kept) {
        if at == continuation_index() {
          output
        } else {
          kept
        }
      },
    ),
  }
}

fn continuation() -> Output {
  expect Some(output) = list.at(valid().outputs, continuation_index())
  output
}

test the_continuation_at_the_address_of_the_state_is_accepted() {
  ledger_accepts(redeemer(), with_state_output(valid(), continuation()))
}

test a_continuation_with_a_stake_credential_is_refused() {
  list.all(
    [
      Address {
        payment_credential: Script(state_policy),
        stake_credential: Some(Inline(Script(other_script))),
      },
      Address {
        payment_credential: Script(state_policy),
        stake_credential: Some(Inline(Script(state_policy))),
      },
    ],
    fn(address) {
      !ledger_accepts(
        redeemer(),
        with_state_output(valid(), Output { ..continuation(), address }),
      )
    },
  )
}

test a_continuation_at_another_script_is_refused() {
  !ledger_accepts(
    redeemer(),
    with_state_output(
      valid(),
      Output { ..continuation(), address: address.from_script(other_script) },
    ),
  )
}

test a_continuation_whose_datum_is_more_than_the_root_is_refused() {
  let root = state.state_root(continuation().datum)
  expect Some(bytes) = root
  list.all(
    [
      // the root with a second field
      InlineDatum(
        builtin.constr_data(0, [builtin.b_data(bytes), builtin.b_data(#"aa")]),
      ),
      // a locator record in place of the root
      locator_datum(seed_a, application_policy),
      // the root under the constructor of a locator
      InlineDatum(builtin.constr_data(1, [builtin.b_data(bytes)])),
    ],
    fn(datum) {
      !ledger_accepts(
        redeemer(),
        with_state_output(valid(), Output { ..continuation(), datum }),
      )
    },
  )
}

test a_continuation_that_holds_the_locator_too_is_refused() {
  !ledger_accepts(
    redeemer(),
    with_state_output(
      valid(),
      Output {
        ..continuation(),
        value: continuation().value
          |> add(state_policy, locator_name(state_policy, seed_a), 1),
      },
    ),
  )
}

// ---------------------------------------------------------------------------
// A state input that is not a state
// ---------------------------------------------------------------------------

test an_input_with_the_state_token_and_a_locator_datum_is_not_a_state_to_spend() {
  let impostor =
    Input {
      output_reference: state_reference,
      output: Output {
        ..state_input(seed_a, scenario().before).output,
        datum: locator_datum(seed_a, application_policy),
      },
    }
  let tx = valid()
  !spend_handler(
    impostor,
    redeemer(),
    Transaction {
      ..tx,
      inputs: list.map(
        tx.inputs,
        fn(input) {
          if input.output_reference == state_reference {
            impostor
          } else {
            input
          }
        },
      ),
    },
  )
}
