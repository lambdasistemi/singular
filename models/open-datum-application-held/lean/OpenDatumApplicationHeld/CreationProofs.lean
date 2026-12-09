import OpenDatumApplicationHeld.RefundLifecycleProofs

/-! The application-held open-datum model beside the current one. -/

namespace OpenDatumApplicationHeld.RefundLifecycle.Proofs
open Singular Lean SingularApplicationHeld

local instance : LawfulBEq TokenId where
  eq_of_beq := SingularApplicationHeld.Proofs.token_eq _ _
  rfl := by intro a; cases a; simp

/-- Proof helper: accepted creation: the state token is minted once in this transaction under the
parameter hash, named from the seed, and its one holder names this application. -/
theorem creation_binding (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (registry : TokenId) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation)
    (accepted : configurationCreate .none h c decode release registry seed output observation = true) :
    registry.policy = release.statePolicy ∧
    registry.name = h (c (.state seed)) ∧
    observation.assets.spent.count seed = 1 ∧
    observation.assets.invoked.contains release.statePolicy = true ∧
    SingularApplicationHeld.Assets.mintQty observation.assets registry = 1 ∧
    ∃ holder ∈ observation.outputs, quantity holder registry > 0 ∧
      (∃ commitment, holder.datum = .root commitment release.applicationPolicy) ∧
      ∀ other ∈ observation.outputs, quantity other registry > 0 → other = holder := by
  simp only [configurationCreate, SingularApplicationHeld.Proofs.appGuard_none, Bool.and_eq_true] at accepted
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
  · cases datum : holder.datum <;> simp_all
  · intro other otherMember otherPositive
    have inFilter : other ∈ observation.outputs.filter (fun output => quantity output registry > 0) :=
      List.mem_filter.mpr ⟨otherMember, by simpa using otherPositive⟩
    rw [holderEq] at inFilter
    simpa using inFilter

end OpenDatumApplicationHeld.RefundLifecycle.Proofs
