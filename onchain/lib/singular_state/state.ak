//// The outputs of the state script: the registry state and its locator.
////
//// ## Responsibility
//// Defines the two datum kinds at the state script, decides whether an output
//// is the state or the locator of the registry created from a given seed and
//// application, and compares the whole mint of a policy with the mint a rule
//// expects.
////
//// ## Dependencies
//// `singular_state/preimage` for the state and locator token names; the Aiken
//// standard library.
////
//// ## Assumptions
//// The state policy is the hash of the state script, which is also the
//// credential of the state address.
////
//// ## Invariants
//// An output is a state only when it sits at the state script with no stake
//// credential, holds the one state token named from the supplied seed and
//// application at quantity one and nothing else but ADA, and carries a root
//// datum. An output is a locator only when it sits at the state script with no
//// stake credential and holds nothing but ADA and the one locator token of its
//// registry.

use aiken/collection/dict
use aiken/collection/list
use aiken/collection/pairs
use cardano/address.{Script}
use cardano/assets.{
  AssetName, PolicyId, Value, flatten, quantity_of, tokens, without_lovelace,
}
use cardano/transaction.{Datum, InlineDatum, Output, OutputReference}
use singular_state/preimage.{state_token_name}

/// The datum of an output at the state script: the root of a registry's trie
/// (constructor 0), or the record a locator carries, the seed the registry was
/// created from and the application it was opened with (constructor 1).
pub type ScriptDatum {
  StateDatum { root: ByteArray }
  LocatorDatum { seed: OutputReference, application: PolicyId }
}

/// Whether `output` is the state of the registry created by spending `seed`
/// and opened with `application`, under `state_policy`.
///
/// Its value holds one non-ADA entry, which is the state token: under the
/// state policy, named from `seed` and `application`, at quantity one. It sits
/// at the state script with no stake credential.
pub fn recognize_state(
  state_policy: PolicyId,
  seed: OutputReference,
  application: PolicyId,
  output: Output,
) -> Bool {
  when flatten(without_lovelace(output.value)) is {
    [(policy, name, quantity)] -> and {
        output.address.payment_credential == Script(state_policy),
        output.address.stake_credential == None,
        policy == state_policy,
        quantity == 1,
        state_root(output.datum) != None,
        name == state_token_name(seed, application),
      }
    _ -> False
  }
}

/// Model `locatorShape`: `output` holds its locator token and nothing else but
/// ADA, at the state script, with no stake credential.
pub fn locator_shape(
  state_policy: PolicyId,
  locator: AssetName,
  output: Output,
) -> Bool {
  and {
    output.address.payment_credential == Script(state_policy),
    output.address.stake_credential == None,
    flatten(without_lovelace(output.value)) == [(state_policy, locator, 1)],
  }
}

/// Whether the whole mint of `policy` in `mint` is exactly `expected`.
pub fn policy_delta(
  mint: Value,
  policy: PolicyId,
  expected: Pairs<AssetName, Int>,
) -> Bool {
  and {
    list.all(
      dict.to_pairs(tokens(mint, policy)),
      fn(Pair(name, quantity)) { quantity == expected_quantity(expected, name) },
    ),
    list.all(
      expected,
      fn(Pair(name, _)) {
        quantity_of(mint, policy, name) == expected_quantity(expected, name)
      },
    ),
  }
}

fn expected_quantity(expected: Pairs<AssetName, Int>, name: AssetName) -> Int {
  list.foldl(
    pairs.get_all(expected, name),
    0,
    fn(quantity, total) { quantity + total },
  )
}

/// The root a state output's datum carries, when it carries one.
pub fn state_root(datum: Datum) -> Option<ByteArray> {
  when datum is {
    InlineDatum(data) ->
      if data is StateDatum { root }: ScriptDatum {
        Some(root)
      } else {
        None
      }
    _ -> None
  }
}

/// The seed and application a locator output's datum carries, when it carries
/// them.
pub fn locator_record(datum: Datum) -> Option<(OutputReference, PolicyId)> {
  when datum is {
    InlineDatum(data) ->
      if data is LocatorDatum { seed, application }: ScriptDatum {
        Some((seed, application))
      } else {
        None
      }
    _ -> None
  }
}
