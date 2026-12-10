import OpenDatumApplicationHeld.CreationProofs
import OpenDatumApplicationHeld.RefundLifecycleStatements

/-! The application's creation binds to the genuine state script. The state token it
sees minted is under exactly the state script hash the application is parameterised with and
is named from the spent seed and this application's own policy; the configuration record it
creates is never spent. -/

namespace OpenDatumApplicationHeld.RefundLifecycle.Statements
open Singular Lean SingularApplicationHeld

/-- Accepted creation: the seed is spent once, the state script runs, the state token under
exactly the parameter hash, named from the seed and this application's policy, is minted once,
and the configuration token is minted once into an output at this application's own policy
hash, which is its address, with no stake credential, a configuration datum and no other token. -/
theorem creation_binds_genuine_state (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation)
    (accepted : configurationCreate .none h c decode release seed output observation = true) :
    observation.assets.spent.count seed = 1 ∧
    observation.assets.invoked.contains release.statePolicy = true ∧
    SingularApplicationHeld.Assets.mintQty observation.assets
      (stateAsset h c release seed release.applicationPolicy) = 1 ∧
    SingularApplicationHeld.Assets.mintQty observation.assets
      (configurationAsset h c release (stateAsset h c release seed release.applicationPolicy)) = 1 ∧
    output.credential = release.applicationPolicy ∧ output.stakingCredential = none ∧
    (∃ parameters, output.datum = .configuration parameters) ∧
    exactAssets output
      [(configurationAsset h c release (stateAsset h c release seed release.applicationPolicy), 1)] = true := by
  obtain ⟨spent, invoked, state, configuration, shape⟩ :=
    Proofs.creation_binding h c decode release seed output observation accepted
  simp only [configurationShape, SingularApplicationHeld.Proofs.appGuard_none, Bool.and_eq_true,
    beq_iff_eq] at shape
  obtain ⟨⟨⟨credential, stake⟩, datum⟩, assets⟩ := shape
  refine ⟨spent, invoked, state, configuration, credential, by simpa using stake, ?_, assets⟩
  cases decided : output.datum <;> simp_all

/-- A creation with no state token minted under the parameter hash with the name derived from
the seed and this application is refused. -/
theorem creation_refuses_unminted_state (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation)
    (unminted : SingularApplicationHeld.Assets.mintQty observation.assets
      (stateAsset h c release seed release.applicationPolicy) ≠ 1) :
    configurationCreate .none h c decode release seed output observation = false := by
  cases accepted : configurationCreate .none h c decode release seed output observation with
  | false => rfl
  | true => exact absurd (creation_binds_genuine_state h c decode release seed output observation accepted).2.2.1 unminted

/-- A state token minted only under another policy, even with the seed's name, is refused. -/
theorem creation_refuses_foreign_state_policy (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation) (foreign : TokenId)
    (_sameName : foreign.name = (stateAsset h c release seed release.applicationPolicy).name)
    (_otherPolicy : foreign.policy ≠ release.statePolicy)
    (_minted : SingularApplicationHeld.Assets.mintQty observation.assets foreign = 1)
    (genuineAbsent : SingularApplicationHeld.Assets.mintQty observation.assets
      (stateAsset h c release seed release.applicationPolicy) = 0) :
    configurationCreate .none h c decode release seed output observation = false :=
  creation_refuses_unminted_state h c decode release seed output observation (by omega)

/-- A state token whose name derives from another application, minted under the parameter
hash, is refused unless the one named from this application is also minted once. -/
theorem creation_refuses_foreign_application (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation) (application : Nat)
    (_other : application ≠ release.applicationPolicy)
    (_minted : SingularApplicationHeld.Assets.mintQty observation.assets
      (stateAsset h c release seed application) = 1)
    (genuineAbsent : SingularApplicationHeld.Assets.mintQty observation.assets
      (stateAsset h c release seed release.applicationPolicy) = 0) :
    configurationCreate .none h c decode release seed output observation = false :=
  creation_refuses_unminted_state h c decode release seed output observation (by omega)

/-- A creation whose configuration output carries a stake credential is refused. -/
theorem creation_refuses_stake_credential (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation) (staked : output.stakingCredential ≠ none) :
    configurationCreate .none h c decode release seed output observation = false := by
  cases accepted : configurationCreate .none h c decode release seed output observation with
  | false => rfl
  | true => exact absurd (creation_binds_genuine_state h c decode release seed output observation accepted).2.2.2.2.2.1 staked

/-- A creation whose configuration output is at any address other than this application's own
policy hash is refused: the record sits where the application that minted it guards it. -/
theorem creation_refuses_configuration_at_other_credential (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation) (elsewhere : output.credential ≠ release.applicationPolicy) :
    configurationCreate .none h c decode release seed output observation = false := by
  cases accepted : configurationCreate .none h c decode release seed output observation with
  | false => rfl
  | true => exact absurd (creation_binds_genuine_state h c decode release seed output observation accepted).2.2.2.2.1 elsewhere

/-- A creation that does not spend its seed exactly once is refused. -/
theorem creation_refuses_unspent_seed (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation) (unspent : observation.assets.spent.count seed ≠ 1) :
    configurationCreate .none h c decode release seed output observation = false := by
  cases accepted : configurationCreate .none h c decode release seed output observation with
  | false => rfl
  | true => exact absurd (creation_binds_genuine_state h c decode release seed output observation accepted).1 unspent

/-- A configuration record is refused at spend, whatever redeemer or action spends it: any
transaction that spends an input at this application's own policy hash carrying a configuration datum
is refused, whatever the release says of any other credential. -/
theorem configuration_record_refused_at_spend (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (observation : ApplicationObservation) (record : ObservedOutput)
    (member : record ∈ observation.inputs) (atApplication : record.credential = release.applicationPolicy)
    (parameters : ApplicationParameters)
    (isRecord : record.datum = .configuration parameters) :
    applicationStep .none h c decode release observation = false := by
  cases accepted : applicationStep .none h c decode release observation with
  | false => rfl
  | true =>
    have unspendable : (observation.inputs.all fun input =>
        !(input.credential == release.applicationPolicy && configurationRecord input)) = true := by
      simp only [applicationStep, RefundApplication.applicationStep,
        SingularApplicationHeld.Proofs.appGuard_none, Bool.and_eq_true] at accepted
      exact accepted.1.1.1.1.1
    have notRecord := List.all_eq_true.mp unspendable record member
    simp [configurationRecord, isRecord, atApplication] at notRecord

end OpenDatumApplicationHeld.RefundLifecycle.Statements
