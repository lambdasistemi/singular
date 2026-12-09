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


/-- Proof helper: equal images of distinct list positions force equal elements in a duplicate-free image. -/
theorem map_nodup_inj {α β : Type} (f : α → β) (l : List α) (nodup : (l.map f).Nodup) :
    ∀ x ∈ l, ∀ y ∈ l, f x = f y → x = y := by
  induction l with
  | nil => intro x hx; simp at hx
  | cons a rest ih =>
    simp only [List.map_cons, List.nodup_cons, List.mem_map] at nodup
    intro x hx y hy same
    rcases List.mem_cons.mp hx with rfl | hx' <;> rcases List.mem_cons.mp hy with rfl | hy'
    · rfl
    · exact absurd ⟨y, hy', same.symm⟩ nodup.1
    · exact absurd ⟨x, hx', same⟩ nodup.1
    · exact ih nodup.2 x hx' y hy' same

/-- Proof helper: an unspent output that no input of the transaction is stays unspent. -/
theorem unspent_persists (before after : CandidateWorld) (view : SingularApplicationHeld.Assets.TxView)
    (inputs outputs : List ObservedOutput) (fee donation : Nat)
    (ledger : LedgerObservationCorrespondence before after view inputs outputs fee donation)
    (output : ObservedOutput) (member : output ∈ before.unspent)
    (untouched : ∀ input ∈ inputs, input ≠ output) : output ∈ after.unspent := by
  rw [ledger.nextUnspent]
  apply List.mem_append_left
  apply List.mem_filter.mpr
  refine ⟨member, ?_⟩
  have notSpent : output.reference ∉ view.spent := by
    intro spent
    rw [ledger.spending] at spent
    obtain ⟨input, inputMember, same⟩ := List.mem_map.mp spent
    have present := ledger.inputsPresent input inputMember
    have equal : input = output := map_nodup_inj (·.reference) before.unspent ledger.completeBefore
      input present output member same
    exact untouched input inputMember equal
  simpa using notSpent

/-- Proof helper: an accepted fold spends no locator. -/
theorem fold_untouches_locator (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (o : FoldObservation) (accepted : fold .none h c t release o = true)
    (locator : ObservedOutput) (atState : locator.credential = release.statePolicy)
    (isLocator : ∃ seed application, locator.datum = .locator seed application) :
    ∀ input ∈ o.spentOutputs, input ≠ locator := by
  intro input member same
  rw [← same] at atState isLocator
  have equal := fold_spends_only h c t release o accepted input member atState
  obtain ⟨_, datum, _⟩ := fold_before h c t release o accepted
  obtain ⟨seed, application, located⟩ := isLocator
  rw [equal, datum] at located
  cases located

/-- Proof helper: an accepted genesis writes a locator output carrying its opening. -/
theorem genesis_locator_output (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (seed : OutRef) (application : Nat) (view : SingularApplicationHeld.Assets.TxView)
    (outputs : List ObservedOutput)
    (accepted : genesis .none h c t release seed application view outputs = true) :
    ∃ locator ∈ outputs,
      locatorShape release (locatorAsset h c (stateAsset h c release seed application)) locator = true ∧
      locator.datum = .locator seed application := by
  simp only [genesis, applyGuard_none, Bool.and_eq_true] at accepted
  obtain ⟨⟨⟨⟨⟨⟨⟨⟨⟨_, _⟩, _⟩, _⟩, _⟩, _⟩, _⟩, locatorOutput⟩, locatorDatum⟩, _⟩ := accepted
  have length : (outputs.filter
      (fun output => decide (0 < quantity output (locatorAsset h c (stateAsset h c release seed application))))).length = 1 := by
    simpa using locatorOutput.1
  obtain ⟨locator, hl⟩ := List.length_eq_one_iff.mp length
  have mem : locator ∈ outputs.filter
      (fun output => decide (0 < quantity output (locatorAsset h c (stateAsset h c release seed application)))) := by
    rw [hl]; simp
  exact ⟨locator, (List.mem_filter.mp mem).1, List.all_eq_true.mp locatorOutput.2 locator mem,
    beq_iff_eq.mp (List.all_eq_true.mp locatorDatum locator mem)⟩

/-- Proof helper: the configuration token a genesis mints once is named from its registry. -/
theorem genesis_configuration_mint (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (seed : OutRef) (application : Nat) (view : SingularApplicationHeld.Assets.TxView)
    (outputs : List ObservedOutput)
    (accepted : genesis .none h c t release seed application view outputs = true) :
    SingularApplicationHeld.Assets.mintQty view
      (configurationToken h c application (stateAsset h c release seed application)) = 1 := by
  simp only [genesis, applyGuard_none, Bool.and_eq_true] at accepted
  simpa using accepted.2

/-- Proof helper: one step keeps an unspent locator unspent and keeps its transaction identity
closed over the outputs the creating transaction made. -/
theorem story_step (before after : CandidateWorld) (view : SingularApplicationHeld.Assets.TxView)
    (inputs outputs : List ObservedOutput) (fee donation : Nat)
    (ledger : LedgerObservationCorrespondence before after view inputs outputs fee donation)
    (locator : ObservedOutput) (made : List ObservedOutput) (member : locator ∈ before.unspent)
    (closed : ∀ o ∈ before.unspent, o.reference.tx = locator.reference.tx → o ∈ made)
    (untouched : ∀ input ∈ inputs, input ≠ locator) :
    locator ∈ after.unspent ∧ ∀ o ∈ after.unspent, o.reference.tx = locator.reference.tx → o ∈ made := by
  refine ⟨unspent_persists before after view inputs outputs fee donation ledger locator member untouched, ?_⟩
  intro o ho same
  rw [ledger.nextUnspent] at ho
  rcases List.mem_append.mp ho with old | new
  · exact closed o (List.mem_filter.mp old).1 same
  · exact absurd same (ledger.freshTransaction o new locator.reference
      (List.mem_append_right _ (List.mem_map.mpr ⟨locator, member, rfl⟩)))

/-- Proof helper: every registry of a reachable world has its genesis, the configuration minted
there, the locator and a configuration output of one creating transaction, that very locator still
unspent, and no other output of that transaction identity anywhere in the world. -/
theorem registry_story (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (world : CandidateWorld) (reachable : CandidateReachable h c t release world) :
    ∀ registry ∈ world.registries, ∃ seed view outputs,
      (⟨seed, registry.application, view, outputs⟩ : GenesisRecord) ∈ world.genesisLog ∧
      genesis .none h c t release seed registry.application view outputs = true ∧
      registry.identity = stateAsset h c release seed registry.application ∧ registry.seed = seed ∧
      ∃ locator ∈ outputs, ∃ configuration ∈ outputs,
        locatorShape release (locatorAsset h c registry.identity) locator = true ∧
        locator.datum = .locator seed registry.application ∧
        quantity configuration (configurationToken h c registry.application registry.identity) > 0 ∧
        configuration.reference.tx = locator.reference.tx ∧
        locator ∈ world.unspent ∧
        ∀ o ∈ world.unspent, o.reference.tx = locator.reference.tx → o ∈ outputs := by
  induction reachable with
  | initial => simp
  | genesis reachable seed application view inputs outputs registry fee donation ledger accepted noStateInput
      identity seedBinding applicationBinding statePresent configurationPresent recognized emptyTrie
      newRegistry registries domain log ih =>
    rename_i before after
    intro candidate member
    rw [registries] at member
    rcases List.mem_append.mp member with old | added
    · obtain ⟨oldSeed, oldView, oldOutputs, oldLogged, oldAccepted, oldIdentity, oldSeedEq, locator, locatorMember,
        configuration, configurationMember, shape, datum, positive, sameTransaction, alive, closed⟩ := ih candidate old
      have atState : locator.credential = release.statePolicy := by
        simp only [locatorShape, Bool.and_eq_true, beq_iff_eq] at shape
        exact shape.1.1
      obtain ⟨persists, closedAfter⟩ := story_step before after view inputs outputs fee donation ledger locator
        oldOutputs alive closed (by
          intro input inputMember same
          have credential := noStateInput input inputMember
          rw [same] at credential
          exact credential atState)
      exact ⟨oldSeed, oldView, oldOutputs, by rw [log]; exact List.mem_append_left _ oldLogged, oldAccepted, oldIdentity, oldSeedEq, locator, locatorMember,
        configuration, configurationMember, shape, datum, positive, sameTransaction, persists, closedAfter⟩
    · have same : candidate = registry := by simpa using added
      subst candidate
      obtain ⟨locator, locatorMember, shape, datum⟩ :=
        genesis_locator_output h c t release seed application view outputs accepted
      obtain ⟨configuration, configurationMember, positive⟩ := configurationPresent
      have named : registry.identity = stateAsset h c release seed application := identity
      refine ⟨seed, view, outputs, by rw [log, applicationBinding]; exact List.mem_append_right _ (List.mem_singleton.mpr rfl),
        by rw [applicationBinding]; exact accepted,
        by rw [applicationBinding]; exact identity, seedBinding, locator, locatorMember,
        configuration, configurationMember, ?_, ?_, ?_, ?_, ?_, ?_⟩
      · rw [named]; exact shape
      · rw [applicationBinding]; exact datum
      · rw [applicationBinding]; exact positive
      · exact ledger.outputsOneTransaction configuration configurationMember locator locatorMember
      · rw [ledger.nextUnspent]; exact List.mem_append_right _ locatorMember
      · intro o ho sameTx
        rw [ledger.nextUnspent] at ho
        rcases List.mem_append.mp ho with old | new
        · exact absurd sameTx.symm (ledger.freshTransaction locator locatorMember o.reference
            (List.mem_append_right _ (List.mem_map.mpr ⟨o, (List.mem_filter.mp old).1, rfl⟩)))
        · exact new
  | fold reachable o ledger present accepted registries domain log ih =>
    rename_i before after
    intro candidate member
    rw [registries] at member
    obtain ⟨previous, previousMember, same⟩ := List.mem_map.mp member
    obtain ⟨_, afterIdentity, afterSeed, afterApplication⟩ := fold_identity h c t release o accepted
    by_cases hit : previous.identity == o.before.identity
    · simp only [hit, ↓reduceIte] at same
      subst candidate
      obtain ⟨oldSeed, oldView, oldOutputs, oldLogged, oldAccepted, oldIdentity, oldSeedEq, locator, locatorMember,
        configuration, configurationMember, shape, datum, positive, sameTransaction, alive, closed⟩ :=
        ih o.before present
      have atState : locator.credential = release.statePolicy := by
        simp only [locatorShape, Bool.and_eq_true, beq_iff_eq] at shape
        exact shape.1.1
      obtain ⟨persists, closedAfter⟩ := story_step before after o.assets o.spentOutputs o.outputs o.fee o.donation
        ledger locator oldOutputs alive closed
        (fold_untouches_locator h c t release o accepted locator atState ⟨_, _, datum⟩)
      rw [afterApplication, afterIdentity, afterSeed]
      exact ⟨oldSeed, oldView, oldOutputs, by rw [log]; exact oldLogged, oldAccepted, oldIdentity, oldSeedEq, locator, locatorMember,
        configuration, configurationMember, shape, datum, positive, sameTransaction, persists, closedAfter⟩
    · simp only [hit, Bool.false_eq_true, ↓reduceIte] at same
      subst candidate
      obtain ⟨oldSeed, oldView, oldOutputs, oldLogged, oldAccepted, oldIdentity, oldSeedEq, locator, locatorMember,
        configuration, configurationMember, shape, datum, positive, sameTransaction, alive, closed⟩ :=
        ih previous previousMember
      have atState : locator.credential = release.statePolicy := by
        simp only [locatorShape, Bool.and_eq_true, beq_iff_eq] at shape
        exact shape.1.1
      obtain ⟨persists, closedAfter⟩ := story_step before after o.assets o.spentOutputs o.outputs o.fee o.donation
        ledger locator oldOutputs alive closed
        (fold_untouches_locator h c t release o accepted locator atState ⟨_, _, datum⟩)
      exact ⟨oldSeed, oldView, oldOutputs, by rw [log]; exact oldLogged, oldAccepted, oldIdentity, oldSeedEq, locator, locatorMember,
        configuration, configurationMember, shape, datum, positive, sameTransaction, persists, closedAfter⟩
  | neutral reachable view inputs outputs fee donation ledger noOwnMint noStateInput stateUntouched registries domain log ih =>
    rename_i before after
    intro candidate member
    rw [registries] at member
    obtain ⟨oldSeed, oldView, oldOutputs, oldLogged, oldAccepted, oldIdentity, oldSeedEq, locator, locatorMember,
      configuration, configurationMember, shape, datum, positive, sameTransaction, alive, closed⟩ :=
      ih candidate member
    have atState : locator.credential = release.statePolicy := by
      simp only [locatorShape, Bool.and_eq_true, beq_iff_eq] at shape
      exact shape.1.1
    obtain ⟨persists, closedAfter⟩ := story_step before after view inputs outputs fee donation ledger locator
      oldOutputs alive closed (by
        intro input inputMember same
        have credential := noStateInput input inputMember
        rw [same] at credential
        exact credential atState)
    exact ⟨oldSeed, oldView, oldOutputs, by rw [log]; exact oldLogged, oldAccepted, oldIdentity, oldSeedEq, locator, locatorMember,
      configuration, configurationMember, shape, datum, positive, sameTransaction, persists, closedAfter⟩

end SingularApplicationHeld.Proofs
