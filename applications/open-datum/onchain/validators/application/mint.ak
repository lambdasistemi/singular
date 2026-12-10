//// The mint of the application policy.
////
//// ## Responsibility
//// Decides a transaction's mint under the application policy from the actions
//// its redeemer lists: each action is accepted by its own rule, no positive
//// quantity is minted that no action brings into being, burning is open, and
//// the treasury receives the sum of the deposits booked for termination.
////
//// ## Dependencies
//// `application/births`, `application/configuration`, `application/held` and
//// `application/registration`; `singular_state/preimage`; the Aiken standard
//// library.
////
//// ## Assumptions
//// The ledger also checks the matching booking spend. Updates do not mint;
//// spending inputs are decided by `application/spend`.
////
//// ## Invariants
//// Everything minted under the policy is either burned or accounted for by an
//// accepted action; two actions never create the same output.

use aiken/collection/list
use application/births.{positive_mints_are_births}
use application/configuration.{
  configuration_asset, configuration_create, configuration_unspendable,
  opened_registry,
}
use application/held.{Live, TokenId, held_datum}
use application/registration.{
  registration_asset, registration_at, registration_book,
}
use application/spend.{
  BookTermination as BookingSpend, donation_matches, request_input,
}
use application/termination.{termination_approval, termination_book}
use cardano/assets.{PolicyId}
use cardano/transaction.{Input, Output, OutputReference, Spend, Transaction}

/// The actions of the model's `ApplicationAction` that take part in a mint.
/// The registry of a configuration creation is not in the redeemer: it is
/// derived from the spent seed, the application policy and the state script the
/// application is parameterised with.
pub type ApplicationAction {
  ConfigurationCreate { seed: OutputReference, output_index: Int }
  BookRegistration { output_index: Int }
  ApprovalBurn
  BookTermination { input_reference: OutputReference, output_index: Int }
}

/// Model `birth`: the asset an action brings into being, when it does.
pub fn birth(
  state_policy: PolicyId,
  application_policy: PolicyId,
  inputs: List<Input>,
  outputs: List<Output>,
  action: ApplicationAction,
) -> Option<TokenId> {
  when action is {
    ConfigurationCreate { seed, .. } ->
      Some(
        configuration_asset(
          application_policy,
          opened_registry(state_policy, application_policy, seed),
        ),
      )
    BookRegistration { output_index } ->
      when registration_at(outputs, output_index) is {
        Some((_, registration)) ->
          Some(registration_asset(application_policy, registration))
        None -> None
      }
    ApprovalBurn -> None
    BookTermination { input_reference, .. } ->
      when request_input(inputs, input_reference) is {
        Some(input) ->
          when held_datum(input) is {
            Some(Live { control, .. }) ->
              Some(
                termination_approval(
                  application_policy,
                  control.registry,
                  control.key,
                ),
              )
            _ -> None
          }
        None -> None
      }
  }
}

/// The assets the actions bring into being, in the order of the actions.
pub fn births_of(
  state_policy: PolicyId,
  application_policy: PolicyId,
  inputs: List<Input>,
  outputs: List<Output>,
  actions: List<ApplicationAction>,
) -> List<TokenId> {
  list.filter_map(
    actions,
    fn(action) {
      birth(state_policy, application_policy, inputs, outputs, action)
    },
  )
}

/// The output an action creates, when it creates one.
fn birth_position(action: ApplicationAction) -> Option<Int> {
  when action is {
    ConfigurationCreate { output_index, .. } -> Some(output_index)
    BookRegistration { output_index } -> Some(output_index)
    BookTermination { output_index, .. } -> Some(output_index)
    ApprovalBurn -> None
  }
}

/// Model conjunct `birthCoverage`: no two actions create the output at one
/// index.
pub fn birth_positions_are_distinct(actions: List<ApplicationAction>) -> Bool {
  let positions = list.filter_map(actions, birth_position)
  list.length(list.unique(positions)) == list.length(positions)
}

/// Model `applicationAction` for the actions of a mint.
pub fn action_accepted(
  state_policy: PolicyId,
  application_policy: PolicyId,
  tx: Transaction,
  births: List<TokenId>,
  action: ApplicationAction,
) -> Bool {
  when action is {
    ConfigurationCreate { seed, output_index } ->
      configuration_create(
        state_policy,
        application_policy,
        seed,
        output_index,
        tx,
        births,
      )
    BookRegistration { output_index } ->
      registration_book(application_policy, output_index, tx, births)
    ApprovalBurn -> True
    BookTermination { input_reference, output_index } ->
      when request_input(tx.inputs, input_reference) is {
        Some(input) ->
          when held_datum(input) is {
            Some(Live { control, .. }) -> and {
                list.has(
                  tx.redeemers,
                  Pair(Spend(input_reference), booking_spend_data(output_index)),
                ),
                termination_book(
                  application_policy,
                  input,
                  control,
                  output_index,
                  tx,
                  births,
                ),
              }
            _ -> False
          }
        None -> False
      }
  }
}

/// Model conjunct `moneyTreasury` for a transaction with no termination
/// booking: the treasury donation is `required`.
pub fn donation_is(tx: Transaction, required: Int) -> Bool {
  when tx.treasury_donation is {
    None -> required == 0
    Some(donation) -> donation == required
  }
}

/// The model's `applicationStep` for the mint handler of the application
/// policy.
pub fn application_mint(
  state_policy: PolicyId,
  application_policy: PolicyId,
  actions: List<ApplicationAction>,
  tx: Transaction,
) -> Bool {
  let births =
    births_of(state_policy, application_policy, tx.inputs, tx.outputs, actions)
  let booked_inputs =
    list.filter_map(
      actions,
      fn(action) {
        when action is {
          BookTermination { input_reference, .. } -> Some(input_reference)
          _ -> None
        }
      },
    )
  and {
    configuration_unspendable(application_policy, tx.inputs),
    list.length(booked_inputs) == list.length(list.unique(booked_inputs)),
    birth_positions_are_distinct(actions),
    list.all(
      actions,
      fn(action) {
        action_accepted(state_policy, application_policy, tx, births, action)
      },
    ),
    positive_mints_are_births(application_policy, tx.mint, births),
    donation_matches(application_policy, tx),
  }
}

fn booking_spend_data(output_index: Int) -> Data {
  let action: Data = BookingSpend { output_index }
  action
}
