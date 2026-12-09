import SingularApplicationHeld.HistoryClaims
import SingularApplicationHeld.Statements

/-! The generic state script and the application its datum names. Each statement
is a property of the model's definitions; none assumes the application program or
any script hash. -/
set_option maxHeartbeats 2000000
set_option maxRecDepth 8192
namespace SingularApplicationHeld.StateApplicationStatements
open Singular Lean SingularApplicationHeld

local instance : LawfulBEq TokenId where
  eq_of_beq := Proofs.token_eq _ _
  rfl := by intro a; cases a; simp

local instance : LawfulBEq ApplicationParameters where
  eq_of_beq := by intro a b same; cases a; cases b; simp_all [reduceBEq]
  rfl := by intro a; cases a; simp [reduceBEq]

local instance : LawfulBEq OutputDatum where
  eq_of_beq := by intro a b same; cases a <;> cases b <;> simp_all [reduceBEq]
  rfl := by intro a; cases a <;> simp [reduceBEq]

local instance : LawfulBEq OutRef where
  eq_of_beq := by intro a b same; cases a; cases b; simp_all [BEq.beq, instBEqOutRef.beq]
  rfl := by intro a; cases a; simp [BEq.beq, instBEqOutRef.beq]

/-- Proof helper: an accepted operation exposes the approval it consumes and burns. -/
theorem change_approval (h : Hash) (c : Codec) (r : PublishedRelease)
    (trie next : Trie) (action : Change) (o : FoldObservation)
    (accepted : change .none h c r trie action o = .ok next) :
    ∃ input approval,
      o.spentOutputs.find? (fun output => output.reference == action.reference) = some input ∧
      approvalFor h c r o action = some approval ∧
      input.assets.filter (fun entry => entry.1.policy == r.applicationPolicy && entry.2 > 0) = [(approval, 1)] ∧
      SingularApplicationHeld.Assets.mintQty o.assets approval = -1 := by
  rw [Proofs.change_eq] at accepted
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

/-- Every approval an accepted fold consumes and burns is under the application
policy its spent state's datum names, and each operation's input carries exactly it. -/
theorem fold_approvals_under_named_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    ∀ action ∈ o.changes, ∃ input approval,
      o.spentOutputs.find? (fun output => output.reference == action.reference) = some input ∧
      approval.policy = stateApplication o.before.state ∧
      input.assets.filter (fun entry => entry.1.policy == stateApplication o.before.state && entry.2 > 0) =
        [(approval, 1)] ∧
      SingularApplicationHeld.Assets.mintQty o.assets approval = -1 := by
  intro action member
  obtain ⟨result, _⟩ := Proofs.fold_result h c t release o accepted
  obtain ⟨middle, after, step⟩ := batch_each h c (withApplication release o.before.application) o
    o.changes o.before.trie o.after.trie result action member
  obtain ⟨input, approval, found, approved, filtered, burned⟩ := change_approval h c _ middle after action o step
  exact ⟨input, approval, found, approval_policy h c _ o action approval approved, filtered, burned⟩

/-- A fold in which an operation's input carries no approval under the named
application is refused, whatever other policy that input carries. -/
theorem fold_refuses_foreign_approval (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation) (action : Change) (input : ObservedOutput)
    (member : action ∈ o.changes)
    (found : o.spentOutputs.find? (fun output => output.reference == action.reference) = some input)
    (foreign : ∀ entry ∈ input.assets, entry.1.policy = stateApplication o.before.state → entry.2 = 0) :
    fold .none h c t release o = false := by
  cases accepted : fold .none h c t release o with
  | false => rfl
  | true =>
    obtain ⟨input', approval, found', _, filtered, _⟩ :=
      fold_approvals_under_named_application h c t release o accepted action member
    have same : input' = input := Option.some.inj (found'.symm.trans found)
    subst input'
    have present : (approval, 1) ∈ input.assets.filter
        (fun entry => entry.1.policy == stateApplication o.before.state && entry.2 > 0) := by
      rw [filtered]; simp
    obtain ⟨inAssets, test⟩ := List.mem_filter.mp present
    simp only [Bool.and_eq_true, beq_iff_eq, decide_eq_true_eq] at test
    have zero := foreign _ inAssets test.1
    omega

/-- Pairing is under the named application: every spent input holding a positive
asset of the application the spent state names is the input of one operation. -/
theorem fold_pairing_under_named_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    ∀ input ∈ o.spentOutputs,
      (∃ entry ∈ input.assets, entry.1.policy = stateApplication o.before.state ∧ entry.2 > 0) →
      input.reference ∈ o.changes.map Change.reference := by
  intro input member ⟨entry, entryMember, policy, positive⟩
  simp only [fold, Proofs.applyGuard_none, Bool.and_eq_true] at accepted
  have pairing := accepted.1.1.1.1.1.1.2
  simp only [exactPairing, Bool.and_eq_true, List.all_eq_true, List.mem_filter] at pairing
  have present := pairing.2 input ⟨member, by
    simp only [List.any_eq_true, Bool.and_eq_true, beq_iff_eq, decide_eq_true_eq, withApplication]
    exact ⟨entry, entryMember, policy, positive⟩⟩
  obtain ⟨action, actionMember, same⟩ : ∃ a, a ∈ o.changes ∧ a.reference = input.reference := by
    simpa using present
  exact List.mem_map.mpr ⟨action, actionMember, same⟩

/-- A fold whose continuing state names another application is refused. -/
theorem fold_refuses_changed_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (changed : stateApplication o.after.state ≠ stateApplication o.before.state) :
    fold .none h c t release o = false := by
  cases accepted : fold .none h c t release o with
  | false => rfl
  | true =>
    simp only [fold, Proofs.applyGuard_none, Bool.and_eq_true] at accepted
    exact False.elim (changed (by simpa using accepted.1.1.1.1.1.1.1.1.1.1.1))

/-- An accepted fold keeps the application and the root-only continuation shape. -/
theorem fold_keeps_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    stateApplication o.after.state = stateApplication o.before.state ∧
    o.after.state.datum = .root (t o.after.trie) (stateApplication o.before.state) := by
  obtain ⟨_, root⟩ := Proofs.fold_result h c t release o accepted
  have kept : stateApplication o.after.state = stateApplication o.before.state := by
    simp only [fold, Proofs.applyGuard_none, Bool.and_eq_true] at accepted
    simpa using accepted.1.1.1.1.1.1.1.1.1.1.1
  exact ⟨kept, by rw [root]; exact congrArg _ kept⟩

/-- A policy mints in a transaction exactly when the ledger runs it and a nonzero quantity is minted or burned. -/
theorem mints_policy_iff (tx : SingularApplicationHeld.Assets.TxView) (policy : Nat) :
    mintsPolicy tx policy = true ↔
      tx.invoked.contains policy = true ∧ ∃ entry ∈ tx.mint, entry.1.policy = policy ∧ entry.2 ≠ 0 := by
  simp [mintsPolicy, Bool.and_eq_true, List.any_eq_true]

/-- Genesis accepted: each output holding the new state token carries an empty root,
and the application it names mints in the same transaction. -/
theorem genesis_binds_minting_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (view : SingularApplicationHeld.Assets.TxView)
    (outputs : List ObservedOutput)
    (accepted : genesis .none h c t release seed view outputs = true) :
    ∀ output ∈ outputs, quantity output (stateAsset h c release seed) > 0 →
      output.datum = .root (t []) (stateApplication output) ∧
      mintsPolicy view (stateApplication output) = true := by
  simp only [genesis, Proofs.applyGuard_none, Bool.and_eq_true] at accepted
  intro output member positive
  have candidate : output ∈ outputs.filter (fun output => quantity output (stateAsset h c release seed) > 0) :=
    List.mem_filter.mpr ⟨member, by simpa using positive⟩
  have empty := List.all_eq_true.mp accepted.1.2 output candidate
  have minting := List.all_eq_true.mp accepted.2 output candidate
  exact ⟨by simpa using empty, minting⟩

/-- Genesis naming an application that does not mint in the same transaction is refused. -/
theorem genesis_refuses_unminted_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (view : SingularApplicationHeld.Assets.TxView)
    (outputs : List ObservedOutput) (output : ObservedOutput) (member : output ∈ outputs)
    (positive : quantity output (stateAsset h c release seed) > 0)
    (unminted : mintsPolicy view (stateApplication output) = false) :
    genesis .none h c t release seed view outputs = false := by
  cases accepted : genesis .none h c t release seed view outputs with
  | false => rfl
  | true =>
    have bound := genesis_binds_minting_application h c t release seed view outputs accepted output member positive
    simp [bound.2] at unminted

/-- No decision of the state script reads the published application: replacing both
published application identities leaves the fold, the genesis and the recognition unchanged. -/
theorem state_script_ignores_published_application (m : Mutation) (h : Hash) (c : Codec)
    (t : TrieCommit) (release : PublishedRelease) (applicationPolicy applicationCredential : Nat) :
    (∀ o, fold m h c t { release with applicationPolicy, applicationCredential } o = fold m h c t release o) ∧
    (∀ seed view outputs, genesis m h c t { release with applicationPolicy, applicationCredential } seed view outputs =
      genesis m h c t release seed view outputs) ∧
    (∀ seed output, recognizeState m h c { release with applicationPolicy, applicationCredential } seed output =
      recognizeState m h c release seed output) :=
  ⟨fun _ => rfl, fun _ _ _ => rfl, fun _ _ => rfl⟩

/-- The state script is a release constant: changing the application program leaves
its policy unchanged. -/
theorem state_policy_ignores_application_program (apply : ApplyProgram) (stateProgram statePolicy : Nat)
    (first second : ApplicationPrograms) :
    (releaseFrom apply stateProgram statePolicy first).statePolicy =
      (releaseFrom apply stateProgram statePolicy second).statePolicy := rfl

/-- The application's identities are the program applied to the state hash and nothing else. -/
theorem application_determined_by_state_hash (apply : ApplyProgram) (stateProgram statePolicy : Nat)
    (programs : ApplicationPrograms) :
    (releaseFrom apply stateProgram statePolicy programs).applicationPolicy = apply programs.mint statePolicy ∧
    (releaseFrom apply stateProgram statePolicy programs).applicationCredential = apply programs.spend statePolicy :=
  ⟨rfl, rfl⟩

/-- In every reachable history each registry carries the application an accepted genesis
wrote for its token, and that application minted in the genesis transaction. -/
theorem application_fixed_for_life (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (world : CandidateWorld) (reachable : CandidateReachable h c t release world) :
    ∀ registry ∈ world.registries, ∃ seed view outputs output,
      genesis .none h c t release seed view outputs = true ∧ output ∈ outputs ∧
      quantity output (stateAsset h c release seed) > 0 ∧
      registry.identity = stateAsset h c release seed ∧
      stateApplication output = registry.application ∧
      mintsPolicy view registry.application = true := by
  induction reachable with
  | initial => simp
  | genesis reachable seed view inputs outputs registry fee donation ledger accepted identity seedBinding
      statePresent recognized emptyTrie newRegistry registries domain ih =>
    intro candidate member
    rw [registries] at member
    rcases List.mem_append.mp member with old | added
    · exact ih candidate old
    · have same : candidate = registry := by simpa using added
      subst candidate
      have assets := Proofs.recognized_assets h c release seed registry.state recognized
      have positive : quantity registry.state (stateAsset h c release seed) > 0 := by
        simp [quantity, assets]
      have bound := genesis_binds_minting_application h c t release seed view outputs accepted
        registry.state statePresent positive
      have minting := List.all_eq_true.mp
        (by simpa only [genesis, Proofs.applyGuard_none, Bool.and_eq_true] using accepted : _ ∧ _).2 registry.state
        (List.mem_filter.mpr ⟨statePresent, by simpa using positive⟩)
      exact ⟨seed, view, outputs, registry.state, accepted, statePresent, positive, identity, rfl, minting⟩
  | fold reachable o ledger present accepted registries domain ih =>
    intro candidate member
    rw [registries] at member
    obtain ⟨previous, previousMember, same⟩ := List.mem_map.mp member
    have conditions := accepted
    simp only [fold, Proofs.applyGuard_none, Bool.and_eq_true] at conditions
    have afterIdentity := Proofs.token_eq _ _ conditions.1.1.1.1.1.1.1.1.1.1.2.1.2
    have kept := (fold_keeps_application h c t release o accepted).1
    by_cases hit : previous.identity == o.before.identity
    · simp only [hit, ↓reduceIte] at same
      subst candidate
      obtain ⟨seed, view, outputs, output, genesisAccepted, member, positive, identity, named, minting⟩ :=
        ih o.before present
      exact ⟨seed, view, outputs, output, genesisAccepted, member, positive,
        by rw [afterIdentity, identity], named.trans kept.symm, by simpa [PublicRegistry.application, kept] using minting⟩
    · simp only [hit, Bool.false_eq_true, ↓reduceIte] at same
      subst candidate
      exact ih previous previousMember
  | neutral reachable view inputs outputs fee donation ledger noOwnMint stateUntouched registries domain ih =>
    simpa [registries] using ih

end SingularApplicationHeld.StateApplicationStatements
