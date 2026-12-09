import SingularApplicationHeld.HistoryClaims
import SingularApplicationHeld.Statements

/-! Proof helpers for the statements about the state datum's application. -/
set_option maxHeartbeats 2000000
set_option maxRecDepth 8192
namespace SingularApplicationHeld.Proofs
open Singular Lean SingularApplicationHeld

local instance : LawfulBEq TokenId where
  eq_of_beq := token_eq _ _
  rfl := by intro a; cases a; simp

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

end SingularApplicationHeld.Proofs
