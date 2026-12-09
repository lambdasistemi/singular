import SingularApplicationHeld.HistoryClaims
import SingularApplicationHeld.Statements

/-! Proof helpers for the statements about the state token's name and the locator. -/
set_option maxHeartbeats 2000000
set_option maxRecDepth 8192
namespace SingularApplicationHeld.Proofs
open Singular Lean SingularApplicationHeld

local instance : LawfulBEq TokenId where
  eq_of_beq := token_eq _ _
  rfl := by intro a; cases a; simp

local instance : LawfulBEq OutRef where
  eq_of_beq := by intro a b same; cases a; cases b; simp_all [BEq.beq, instBEqOutRef.beq]
  rfl := by intro a; cases a; simp [BEq.beq, instBEqOutRef.beq]

local instance : LawfulBEq ApplicationParameters where
  eq_of_beq := by intro a b same; cases a; cases b; simp_all [reduceBEq]
  rfl := by intro a; cases a; simp [reduceBEq]

local instance : LawfulBEq OutputDatum where
  eq_of_beq := by intro a b same; cases a <;> cases b <;> simp_all [reduceBEq]
  rfl := by intro a; cases a <;> simp [reduceBEq]

/-- Proof helper: the derived comparison of physical outputs is sound. -/
theorem output_eq (a b : ObservedOutput) (same : (a == b) = true) : a = b := by
  cases a
  cases b
  simp_all [reduceBEq]

/-- Proof helper: an accepted operation exposes the approval it consumes and burns. -/
theorem change_approval (h : Hash) (c : Codec) (r : PublishedRelease)
    (trie next : Trie) (action : Change) (o : FoldObservation)
    (accepted : change .none h c r trie action o = .ok next) :
    ∃ input approval,
      o.spentOutputs.find? (fun output => output.reference == action.reference) = some input ∧
      approvalFor h c r o action = some approval ∧
      input.assets.filter (fun entry => entry.1.policy == r.applicationPolicy && entry.2 > 0) = [(approval, 1)] ∧
      SingularApplicationHeld.Assets.mintQty o.assets approval = -1 := by
  rw [change_eq] at accepted
  unfold changeConditions at accepted
  simp only [bind, Except.bind, pure, Except.pure] at accepted
  cases found : o.spentOutputs.find? (fun output => output.reference == action.reference) with
  | none => simp [found, throw, throwThe] at accepted
  | some input =>
    cases approved : approvalFor h c r o action with
    | none => simp [found, approved, throw, throwThe] at accepted
    | some approval =>
      refine ⟨input, approval, rfl, rfl, ?_⟩
      simp only [found, approved] at accepted
      split at accepted
      · split at accepted
        · rename_i c2
          split at accepted
          · rename_i c3
            split at accepted
            · rename_i c4
              simp only [Bool.and_eq_true, beq_iff_eq] at c2 c3 c4
              obtain ⟨len, snd⟩ := c2
              obtain ⟨entry, entryEq⟩ := List.length_eq_one_iff.mp len
              simp only [entryEq, List.head?_cons, Option.getD_some] at snd c3 c4
              obtain ⟨entryAsset, entryAmount⟩ := entry
              simp only at snd c3
              have asset := c3
              subst snd asset
              exact ⟨by rw [entryEq], c4⟩
            · simp at accepted
          · simp at accepted
        · simp at accepted
      · simp at accepted

/-- Proof helper: the approval an operation reads is under the release's application policy. -/
theorem approval_policy (h : Hash) (c : Codec) (r : PublishedRelease) (o : FoldObservation)
    (action : Change) (approval : TokenId) (found : approvalFor h c r o action = some approval) :
    approval.policy = r.applicationPolicy := by
  cases action with
  | terminate _ key =>
    simp only [approvalFor, pure, Option.some.injEq] at found
    rw [← found]; rfl
  | register _ key index deposit =>
    cases hold : holdingAt o index with
    | none => simp [approvalFor, hold] at found
    | some output =>
      cases hd : output.datum <;> simp [approvalFor, hold, hd, registrationApproval] at found <;> rw [← found]

/-- Proof helper: every operation of an accepted ordered batch succeeded at some trie. -/
theorem batch_each (h : Hash) (c : Codec) (r : PublishedRelease) (o : FoldObservation)
    (actions : List Change) (trie next : Trie)
    (accepted : actions.foldlM (fun trie action => change .none h c r trie action o) trie = .ok next) :
    ∀ action ∈ actions, ∃ middle after, change .none h c r middle action o = .ok after := by
  induction actions generalizing trie with
  | nil => intro action member; simp at member
  | cons first rest ih =>
    simp only [List.foldlM_cons, bind, Except.bind] at accepted
    cases step : change .none h c r trie first o with
    | error why => simp [step] at accepted
    | ok middle =>
      simp only [step] at accepted
      intro action member
      rcases List.mem_cons.mp member with rfl | later
      · exact ⟨trie, middle, step⟩
      · exact ih middle accepted action later

/-- Proof helper: an accepted fold exposes the genuine spent state, its root datum and its
single spend. -/
theorem fold_before (h : Hash) (c : Codec) (t : TrieCommit) (r : PublishedRelease)
    (o : FoldObservation) (accepted : fold .none h c t r o = true) :
    recognizeState .none h c (withApplication r o.before.application) o.before.seed o.before.application
      o.before.state = true ∧
    o.before.state.datum = .root (t o.before.trie) ∧
    o.spentOutputs.contains o.before.state = true := by
  have full := accepted
  simp only [fold, applyGuard_none, Bool.and_eq_true] at full
  have guard := full.1.1.1.1.1.1.1.1.1.1.2
  refine ⟨guard.1.1.1, ?_, guard.2⟩
  have datum := guard.1.1.2
  revert datum
  cases o.before.state.datum <;> simp [BEq.beq, instBEqOutputDatum.beq]

/-- Proof helper: an accepted fold spends no input at the state script but the one it opened. -/
theorem fold_spends_only (h : Hash) (c : Codec) (t : TrieCommit) (r : PublishedRelease)
    (o : FoldObservation) (accepted : fold .none h c t r o = true) :
    ∀ input ∈ o.spentOutputs, input.credential = r.statePolicy → input = o.before.state := by
  have full := accepted
  simp only [fold, applyGuard_none, Bool.and_eq_true] at full
  have guard := full.1.1.1.1.1.1.1.1.1.2
  intro input member credential
  have each := List.all_eq_true.mp guard input member
  simp only [Bool.or_eq_true, bne_iff_ne, ne_eq, beq_iff_eq] at each
  rcases each with different | same
  · exact absurd credential different
  · exact output_eq _ _ same

end SingularApplicationHeld.Proofs
