import OpenDatumApplicationHeld.RefundLifecycleStatements

/-! The application's creation binds to the genuine state script. The state token it
sees minted is under exactly the state script hash the application is parameterised with,
and the one output holding it names this application's own policy in its datum. -/

namespace OpenDatumApplicationHeld.CreationStatements
open Singular Lean SingularApplicationHeld

local instance : LawfulBEq TokenId where
  eq_of_beq := Proofs.token_eq _ _
  rfl := by intro a; cases a; simp

/-- Accepted creation: the state token is minted once in this transaction under the
parameter hash, named from the seed, and its one holder names this application. -/
theorem creation_binds_genuine_state (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (registry : TokenId) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation)
    (accepted : configurationCreate .none h c decode release registry seed output observation = true) :
    registry.policy = release.statePolicy ∧
    registry.name = h (c (.state seed)) ∧
    observation.assets.spent.count seed = 1 ∧
    observation.assets.invoked.contains release.statePolicy = true ∧
    SingularApplicationHeld.Assets.mintQty observation.assets registry = 1 ∧
    ∃ holder ∈ observation.outputs, quantity holder registry > 0 ∧
      stateApplication holder = release.applicationPolicy ∧
      ∀ other ∈ observation.outputs, quantity other registry > 0 → other = holder := by
  simp only [configurationCreate, Proofs.appGuard_none, Bool.and_eq_true] at accepted
  obtain ⟨⟨⟨⟨_, hash⟩, genesis⟩, named⟩, _⟩ := accepted
  simp only [Bool.and_eq_true, beq_iff_eq] at hash genesis
  obtain ⟨⟨⟨⟨name, spent⟩, invoked⟩, minted⟩, _⟩ := genesis
  simp only [stateNamesApplication, Bool.and_eq_true, List.all_eq_true, beq_iff_eq,
    List.length_eq_one_iff] at named
  obtain ⟨⟨holder, holderEq⟩, every⟩ := named
  have member : holder ∈ observation.outputs.filter (fun output => quantity output registry > 0) := by
    rw [holderEq]; simp
  obtain ⟨holderMember, holderPositive⟩ := List.mem_filter.mp member
  have names := every holder member
  refine ⟨hash, name, spent, by simpa using invoked, minted, holder, holderMember,
    by simpa using holderPositive, ?_, ?_⟩
  · cases datum : holder.datum <;> simp_all [stateApplication]
  · intro other otherMember otherPositive
    have inFilter : other ∈ observation.outputs.filter (fun output => quantity output registry > 0) :=
      List.mem_filter.mpr ⟨otherMember, by simpa using otherPositive⟩
    rw [holderEq] at inFilter
    simpa using inFilter

/-- A state token under any other policy is refused, even when it carries the seed's name,
is minted once and its holder names this application. -/
theorem creation_refuses_foreign_state_policy (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (registry : TokenId) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation) (foreign : registry.policy ≠ release.statePolicy) :
    configurationCreate .none h c decode release registry seed output observation = false := by
  cases accepted : configurationCreate .none h c decode release registry seed output observation with
  | false => rfl
  | true => exact absurd (creation_binds_genuine_state h c decode release registry seed output observation accepted).1 foreign

/-- A creation whose state output names another application is refused. -/
theorem creation_refuses_foreign_application (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (registry : TokenId) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation)
    (foreign : ∀ holder ∈ observation.outputs, quantity holder registry > 0 →
      stateApplication holder ≠ release.applicationPolicy) :
    configurationCreate .none h c decode release registry seed output observation = false := by
  cases accepted : configurationCreate .none h c decode release registry seed output observation with
  | false => rfl
  | true =>
    obtain ⟨_, _, _, _, _, holder, member, positive, named, _⟩ :=
      creation_binds_genuine_state h c decode release registry seed output observation accepted
    exact absurd named (foreign holder member positive)

/-- A creation with no state token minted under the parameter is refused. -/
theorem creation_refuses_unminted_state (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (registry : TokenId) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation)
    (unminted : SingularApplicationHeld.Assets.mintQty observation.assets registry ≠ 1) :
    configurationCreate .none h c decode release registry seed output observation = false := by
  cases accepted : configurationCreate .none h c decode release registry seed output observation with
  | false => rfl
  | true => exact absurd (creation_binds_genuine_state h c decode release registry seed output observation accepted).2.2.2.2.1 unminted

end OpenDatumApplicationHeld.CreationStatements
