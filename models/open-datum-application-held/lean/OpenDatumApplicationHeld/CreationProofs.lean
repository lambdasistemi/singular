import OpenDatumApplicationHeld.RefundLifecycleProofs

/-! The application-held open-datum model beside the current one. -/

namespace OpenDatumApplicationHeld.RefundLifecycle.Proofs
open Singular Lean SingularApplicationHeld

local instance : LawfulBEq TokenId where
  eq_of_beq := SingularApplicationHeld.Proofs.token_eq _ _
  rfl := by intro a; cases a; simp

/-- Proof helper: an accepted creation spends the seed once, mints the state token once under
the parameter hash named from the seed and this application, and mints its configuration
token once into an output of the right shape. -/
theorem creation_binding (h : Hash) (c : Codec) (decode : DecodeApplication)
    (release : PublishedRelease) (seed : OutRef) (output : ObservedOutput)
    (observation : ApplicationObservation)
    (accepted : configurationCreate .none h c decode release seed output observation = true) :
    observation.assets.spent.count seed = 1 ∧
    observation.assets.invoked.contains release.statePolicy = true ∧
    SingularApplicationHeld.Assets.mintQty observation.assets (openedRegistry h c release seed) = 1 ∧
    SingularApplicationHeld.Assets.mintQty observation.assets
      (configurationAsset h c release (openedRegistry h c release seed)) = 1 ∧
    configurationShape .none h c release (openedRegistry h c release seed) output = true := by
  simp only [configurationCreate, SingularApplicationHeld.Proofs.appGuard_none, Bool.and_eq_true,
    beq_iff_eq] at accepted
  obtain ⟨⟨⟨⟨shape, spent⟩, invoked, minted⟩, configuration⟩, _⟩ := accepted
  exact ⟨spent, invoked, minted, configuration, by simpa using shape⟩

end OpenDatumApplicationHeld.RefundLifecycle.Proofs
