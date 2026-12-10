//// ## Responsibility
//// The one Singular state script, shared by every registry and application:
//// it creates a registry with its state and its locator, recognises the state
//// from the seed and application supplied with each use, and folds
//// registrations into it.
////
//// ## Dependencies
//// `singular_state/genesis` decides the creation of a registry;
//// `singular_state/fold` decides the registration fold.
////
//// ## Assumptions
//// The script takes no parameter: its hash is the one release constant, and
//// the state name of a registry commits to its application.
////
//// ## Invariants
//// A state token is minted only by genesis; the tokens of registered keys are
//// minted only by a fold that spends the state; only the state output of a
//// registry is spent, and only by a fold under the application its name
//// opens; a locator is never spent.

use cardano/assets.{PolicyId}
use cardano/transaction.{OutputReference, Transaction}
use singular_state/fold.{Fold, StateSpend, fold, fold_spends_state_script}
use singular_state/genesis.{Folded, Genesis, StateMint, genesis}

/// The state validator.
///
/// - `mint`: `Genesis(seed, application)` creates the registry state of `seed`
///   opened with `application`, and its locator, under the rule of
///   `singular_state/genesis`; `Folded` is a mint that belongs to a fold, which
///   requires a state input to be spent and leaves the decision to its spend
///   handler.
/// - `spend`: `Fold(seed, application, changes)` folds the changes into the
///   registry state of `seed` opened with `application` under the rule of
///   `singular_state/fold`; an input that is not that state, a locator among
///   them, is refused.
/// - `else`: every other purpose fails.
validator singular_state {
  mint(redeemer: StateMint, policy_id: PolicyId, tx: Transaction) {
    when redeemer is {
      Genesis { seed, application } -> genesis(seed, application, policy_id, tx)
      Folded -> fold_spends_state_script(policy_id, tx.inputs)
    }
  }

  spend(
    _datum: Option<Data>,
    redeemer: StateSpend,
    own_reference: OutputReference,
    tx: Transaction,
  ) {
    let Fold { seed, application, changes } = redeemer
    fold(seed, application, changes, own_reference, tx)
  }

  else(_) {
    fail
  }
}
