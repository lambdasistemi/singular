import SingularApplicationHeld.StateApplicationProofs
import SingularApplicationHeld.HistoryClaims
import SingularApplicationHeld.Statements

/-! The generic state script, the application its token name commits and the locator that
records the opening. Each statement is a property of the model's definitions; none assumes
the application program or any script hash. -/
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

local instance : LawfulBEq OutRef where
  eq_of_beq := by intro a b same; cases a; cases b; simp_all [BEq.beq, instBEqOutRef.beq]
  rfl := by intro a; cases a; simp [BEq.beq, instBEqOutRef.beq]

local instance : LawfulBEq ObservedOutput where
  eq_of_beq := Proofs.output_eq _ _
  rfl := fun {a} => Proofs.public_output_refl a

local instance : LawfulBEq OutputDatum where
  eq_of_beq := by intro a b same; cases a <;> cases b <;> simp_all [reduceBEq]
  rfl := by intro a; cases a <;> simp [reduceBEq]

/-- Every approval an accepted fold consumes and burns is under the application opened by
its redeemer, and each operation's input carries exactly it. -/
theorem fold_approvals_under_opened_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    ∀ action ∈ o.changes, ∃ input approval,
      o.spentOutputs.find? (fun output => output.reference == action.reference) = some input ∧
      approval.policy = o.before.application ∧
      input.assets.filter (fun entry => entry.1.policy == o.before.application && entry.2 > 0) =
        [(approval, 1)] ∧
      SingularApplicationHeld.Assets.mintQty o.assets approval = -1 := by
  intro action member
  obtain ⟨result, _⟩ := Proofs.fold_result h c t release o accepted
  obtain ⟨middle, after, step⟩ := Proofs.batch_each h c (withApplication release o.before.application) o
    o.changes o.before.trie o.after.trie result action member
  obtain ⟨input, approval, found, approved, filtered, burned⟩ := Proofs.change_approval h c _ middle after action o step
  exact ⟨input, approval, found, Proofs.approval_policy h c _ o action approval approved, filtered, burned⟩

/-- A fold in which an operation's input carries no approval under the opened application
is refused, whatever other policy that input carries. -/
theorem fold_refuses_foreign_approval (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation) (action : Change) (input : ObservedOutput)
    (member : action ∈ o.changes)
    (found : o.spentOutputs.find? (fun output => output.reference == action.reference) = some input)
    (foreign : ∀ entry ∈ input.assets, entry.1.policy = o.before.application → entry.2 = 0) :
    fold .none h c t release o = false := by
  cases accepted : fold .none h c t release o with
  | false => rfl
  | true =>
    obtain ⟨input', approval, found', _, filtered, _⟩ :=
      fold_approvals_under_opened_application h c t release o accepted action member
    have same : input' = input := Option.some.inj (found'.symm.trans found)
    subst input'
    have present : (approval, 1) ∈ input.assets.filter
        (fun entry => entry.1.policy == o.before.application && entry.2 > 0) := by
      rw [filtered]; simp
    obtain ⟨inAssets, test⟩ := List.mem_filter.mp present
    simp only [Bool.and_eq_true, beq_iff_eq, decide_eq_true_eq] at test
    have zero := foreign _ inAssets test.1
    omega

/-- Pairing is under the opened application: every spent input holding a positive asset of
it is the input of one operation. -/
theorem fold_pairing_under_opened_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    ∀ input ∈ o.spentOutputs,
      (∃ entry ∈ input.assets, entry.1.policy = o.before.application ∧ entry.2 > 0) →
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

/-- The token on the fold's own input is named from the redeemer's seed and application:
an accepted fold has exactly that one state token on its spent state output. -/
theorem fold_opens_state_name (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    o.before.state.assets = [(stateAsset h c release o.before.seed o.before.application, 1)] ∧
    o.before.identity = stateAsset h c release o.before.seed o.before.application ∧
    o.before.application = (withApplication release o.before.application).applicationPolicy := by
  obtain ⟨recognised, _, _⟩ := Proofs.fold_before h c t release o accepted
  exact ⟨Proofs.recognized_assets h c _ _ _ _ recognised, (Proofs.fold_identity h c t release o accepted).1, rfl⟩

/-- A fold whose redeemer's seed and application do not hash to the token on its own spent
state input is refused. -/
theorem fold_refuses_unopened_state (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (unopened : o.before.state.assets ≠ [(stateAsset h c release o.before.seed o.before.application, 1)]) :
    fold .none h c t release o = false := by
  cases accepted : fold .none h c t release o with
  | false => rfl
  | true => exact absurd (fold_opens_state_name h c t release o accepted).1 unopened

/-- An accepted fold's state-script mint is only active tokens of its own registry. -/
theorem fold_mint_only_active (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    o.before.identity.policy = release.statePolicy ∧
    ∀ asset : TokenId, asset.policy = release.statePolicy →
      SingularApplicationHeld.Assets.mintQty o.assets asset ≠ 0 →
      ∃ action ∈ o.changes, asset = activeAsset h c o.before.identity action.key := by
  have identity := (Proofs.fold_identity h c t release o accepted).1
  have policy : o.before.identity.policy = release.statePolicy := by rw [identity]; rfl
  refine ⟨policy, ?_⟩
  intro asset own nonzero
  have full := accepted
  simp only [fold, Proofs.applyGuard_none, Bool.and_eq_true] at full
  have delta := Proofs.delta_at o.assets o.before.identity.policy (expectedDelta h c o) full.1.2 asset
    (by rw [policy]; exact own)
  by_cases present : asset ∈ (expectedDelta h c o).map (·.1)
  · obtain ⟨entry, entryMember, same⟩ := List.mem_map.mp present
    obtain ⟨action, actionMember, rfl⟩ := List.mem_map.mp entryMember
    exact ⟨action, actionMember, same.symm⟩
  · exact absurd (by simpa [Proofs.filter_absent _ _ present] using delta) nonzero

/-- State, locator and active names never coincide, for any seeds, applications, registries
and keys whose preimages are in a domain where serialization and hashing are collision free:
the model's one assumption on the codec and the hash. -/
theorem names_separated (h : Hash) (c : Codec) (domain : List Preimage)
    (encoding : FiniteEncoding c domain) (collision : FiniteCollisionFree h c domain)
    (release : PublishedRelease) (seed : OutRef) (application : Nat) (registry other : TokenId) (key : Key)
    (state : Preimage.state seed application ∈ domain) (locator : Preimage.locator registry ∈ domain)
    (active : Preimage.active other key ∈ domain) :
    (stateAsset h c release seed application).name ≠ (locatorAsset h c registry).name ∧
    (stateAsset h c release seed application).name ≠ (activeAsset h c other key).name ∧
    (locatorAsset h c registry).name ≠ (activeAsset h c other key).name := by
  refine ⟨?_, ?_, ?_⟩
  · intro same
    cases encoding _ state _ locator (collision _ state _ locator same)
  · intro same
    cases encoding _ state _ active (collision _ state _ active same)
  · intro same
    cases encoding _ locator _ active (collision _ locator _ active same)

/-- Genesis accepted: the seed is spent once; the application is well formed and is not the
state script; exactly one output holds the state token, with the empty root, and exactly one
holds the locator, with the spent seed and the application. -/
theorem genesis_writes_state_and_locator (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (application : Nat)
    (view : SingularApplicationHeld.Assets.TxView) (outputs : List ObservedOutput)
    (accepted : genesis .none h c t release seed application view outputs = true) :
    view.spent.count seed = 1 ∧ view.invoked.contains release.statePolicy = true ∧
    wellFormedPolicy application = true ∧ application ≠ release.statePolicy ∧
    (outputs.filter fun output => quantity output (stateAsset h c release seed application) > 0).length = 1 ∧
    (∀ output ∈ outputs, quantity output (stateAsset h c release seed application) > 0 →
      recognizeState .none h c release seed application output = true ∧ output.datum = .root (t [])) ∧
    (outputs.filter fun output =>
      quantity output (locatorAsset h c (stateAsset h c release seed application)) > 0).length = 1 ∧
    (∀ output ∈ outputs, quantity output (locatorAsset h c (stateAsset h c release seed application)) > 0 →
      locatorShape release (locatorAsset h c (stateAsset h c release seed application)) output = true ∧
      output.datum = .locator seed application) := by
  simp only [genesis, Proofs.applyGuard_none, Bool.and_eq_true] at accepted
  obtain ⟨⟨⟨⟨⟨⟨⟨⟨⟨seedSpent, invoked⟩, formed⟩, distinct⟩, _⟩, stateOutput⟩, empty⟩, locatorOutput⟩, locatorDatum⟩, _⟩ :=
    accepted
  refine ⟨by simpa using seedSpent, invoked, formed, by simpa using distinct, by simpa using stateOutput.1, ?_,
    by simpa using locatorOutput.1, ?_⟩
  · intro output member positive
    have candidate : output ∈ outputs.filter
        (fun output => quantity output (stateAsset h c release seed application) > 0) :=
      List.mem_filter.mpr ⟨member, by simpa using positive⟩
    exact ⟨List.all_eq_true.mp stateOutput.2 output candidate,
      by simpa using List.all_eq_true.mp empty output candidate⟩
  · intro output member positive
    have candidate : output ∈ outputs.filter
        (fun output => quantity output (locatorAsset h c (stateAsset h c release seed application)) > 0) :=
      List.mem_filter.mpr ⟨member, by simpa using positive⟩
    exact ⟨List.all_eq_true.mp locatorOutput.2 output candidate,
      by simpa using List.all_eq_true.mp locatorDatum output candidate⟩

/-- Genesis mints the application's configuration token for this registry exactly once. -/
theorem genesis_mints_configuration (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (application : Nat)
    (view : SingularApplicationHeld.Assets.TxView) (outputs : List ObservedOutput)
    (accepted : genesis .none h c t release seed application view outputs = true) :
    SingularApplicationHeld.Assets.mintQty view
      (configurationToken h c application (stateAsset h c release seed application)) = 1 := by
  simp only [genesis, Proofs.applyGuard_none, Bool.and_eq_true] at accepted
  simpa using accepted.2

/-- Genesis without the application's configuration token minted exactly once is refused. -/
theorem genesis_refuses_without_configuration (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (application : Nat)
    (view : SingularApplicationHeld.Assets.TxView) (outputs : List ObservedOutput)
    (unminted : SingularApplicationHeld.Assets.mintQty view
      (configurationToken h c application (stateAsset h c release seed application)) ≠ 1) :
    genesis .none h c t release seed application view outputs = false := by
  cases accepted : genesis .none h c t release seed application view outputs with
  | false => rfl
  | true => exact absurd (genesis_mints_configuration h c t release seed application view outputs accepted) unminted

/-- An accepted genesis mints under the state script exactly the state token and the
locator, one each: no other registry's token, no active token and no second genesis rides in
the same transaction. -/
theorem genesis_mints_only_state_and_locator (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (application : Nat)
    (view : SingularApplicationHeld.Assets.TxView) (outputs : List ObservedOutput)
    (accepted : genesis .none h c t release seed application view outputs = true) :
    ∀ asset : TokenId, asset.policy = release.statePolicy →
      SingularApplicationHeld.Assets.mintQty view asset =
        (if stateAsset h c release seed application == asset then 1 else 0) +
        (if locatorAsset h c (stateAsset h c release seed application) == asset then 1 else 0) := by
  intro asset own
  simp only [genesis, Proofs.applyGuard_none, Bool.and_eq_true] at accepted
  have delta := Proofs.delta_at view release.statePolicy
    [(stateAsset h c release seed application, 1),
     (locatorAsset h c (stateAsset h c release seed application), 1)]
    accepted.1.1.1.1.1.2 asset own
  rw [delta]
  simp only [List.filter_cons, List.filter_nil]
  cases first : (stateAsset h c release seed application == asset) <;>
    cases second : (locatorAsset h c (stateAsset h c release seed application) == asset) <;> simp

/-- A genesis that also mints any other state-script token is refused. -/
theorem genesis_refuses_extra_mint (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (application : Nat)
    (view : SingularApplicationHeld.Assets.TxView) (outputs : List ObservedOutput) (extra : TokenId)
    (own : extra.policy = release.statePolicy)
    (other : extra ≠ stateAsset h c release seed application)
    (another : extra ≠ locatorAsset h c (stateAsset h c release seed application))
    (minted : SingularApplicationHeld.Assets.mintQty view extra ≠ 0) :
    genesis .none h c t release seed application view outputs = false := by
  cases accepted : genesis .none h c t release seed application view outputs with
  | false => rfl
  | true =>
    have law := genesis_mints_only_state_and_locator h c t release seed application view outputs accepted extra own
    have first : (stateAsset h c release seed application == extra) = false := by simpa using Ne.symm other
    have second : (locatorAsset h c (stateAsset h c release seed application) == extra) = false := by
      simpa using Ne.symm another
    simp [first, second] at law
    exact absurd law minted

/-- A genesis naming the state script itself as application is refused. -/
theorem genesis_refuses_state_policy_as_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef)
    (view : SingularApplicationHeld.Assets.TxView) (outputs : List ObservedOutput) :
    genesis .none h c t release seed release.statePolicy view outputs = false := by
  cases accepted : genesis .none h c t release seed release.statePolicy view outputs with
  | false => rfl
  | true =>
    exact absurd rfl (genesis_writes_state_and_locator h c t release seed release.statePolicy view outputs accepted).2.2.2.1

/-- A genesis naming an application whose identity is not a 28-byte policy is refused. -/
theorem genesis_refuses_malformed_application (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (application : Nat)
    (view : SingularApplicationHeld.Assets.TxView) (outputs : List ObservedOutput)
    (malformed : wellFormedPolicy application = false) :
    genesis .none h c t release seed application view outputs = false := by
  cases accepted : genesis .none h c t release seed application view outputs with
  | false => rfl
  | true =>
    have formed := (genesis_writes_state_and_locator h c t release seed application view outputs accepted).2.2.1
    rw [malformed] at formed
    exact absurd formed (by simp)

/-- The state script's spend accepts only the input that holds the opened state token at its
own output reference with a state datum. Any other input at the state script, a locator
included, is refused even beside an otherwise valid fold. -/
theorem fold_spends_only_opened_state (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    o.before.state ∈ o.spentOutputs ∧
    o.before.state.assets = [(stateAsset h c release o.before.seed o.before.application, 1)] ∧
    (∃ root, o.before.state.datum = .root root) ∧
    ∀ input ∈ o.spentOutputs, input.credential = release.statePolicy → input = o.before.state := by
  obtain ⟨recognised, datum, contains⟩ := Proofs.fold_before h c t release o accepted
  exact ⟨by simpa using contains, Proofs.recognized_assets h c _ _ _ _ recognised, ⟨_, datum⟩,
    Proofs.fold_spends_only h c t release o accepted⟩

/-- A fold carrying any state-script input other than the opened state output is refused. -/
theorem fold_refuses_other_state_input (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation) (extra : ObservedOutput)
    (member : extra ∈ o.spentOutputs) (atState : extra.credential = release.statePolicy)
    (other : extra ≠ o.before.state) :
    fold .none h c t release o = false := by
  cases accepted : fold .none h c t release o with
  | false => rfl
  | true => exact absurd (Proofs.fold_spends_only h c t release o accepted extra member atState) other

/-- A locator input is refused at spend, also when the same transaction carries an
otherwise valid fold. -/
theorem fold_refuses_locator_input (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation) (extra : ObservedOutput)
    (seed : OutRef) (application : Nat)
    (member : extra ∈ o.spentOutputs) (atState : extra.credential = release.statePolicy)
    (locator : extra.datum = .locator seed application) :
    fold .none h c t release o = false := by
  cases accepted : fold .none h c t release o with
  | false => rfl
  | true =>
    obtain ⟨_, _, ⟨root, datum⟩, only⟩ := fold_spends_only_opened_state h c t release o accepted
    have same := only extra member atState
    rw [same, datum] at locator
    cases locator

/-- An accepted fold continues the state at the same full address, with no stake credential,
and the continuing datum holds the root only. -/
theorem fold_continues_at_same_address (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (o : FoldObservation)
    (accepted : fold .none h c t release o = true) :
    o.after.state.address = o.before.state.address ∧ o.after.state.stakingCredential = none ∧
    o.after.state.datum = .root (t o.after.trie) := by
  obtain ⟨recognised, _, _⟩ := Proofs.fold_before h c t release o accepted
  have full := accepted
  simp only [fold, Proofs.applyGuard_none, Bool.and_eq_true] at full
  have address : o.after.state.address = o.before.state.address := by simpa using full.1.1.1.2
  have bare : o.before.state.stakingCredential = none := by
    simp only [recognizeState, Proofs.applyGuard_none, Bool.and_eq_true] at recognised
    simpa using recognised.2
  refine ⟨address, ?_, (Proofs.fold_result h c t release o accepted).2⟩
  have same := congrArg Address.stakingCredential address
  simpa [bare] using same

/-- In every reachable history each registry has an accepted genesis that wrote its
application, minted the application's configuration token for it exactly once, and created
its locator and a configuration output in one transaction. -/
theorem application_fixed_for_life (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (world : CandidateWorld) (reachable : CandidateReachable h c t release world) :
    ∀ registry ∈ world.registries, ∃ seed view outputs,
      (⟨seed, registry.application, view, outputs⟩ : GenesisRecord) ∈ world.genesisLog ∧
      genesis .none h c t release seed registry.application view outputs = true ∧
      registry.identity = stateAsset h c release seed registry.application ∧ registry.seed = seed ∧
      SingularApplicationHeld.Assets.mintQty view
        (configurationToken h c registry.application registry.identity) = 1 ∧
      ∃ locator ∈ outputs, ∃ configuration ∈ outputs,
        locator.datum = .locator seed registry.application ∧
        quantity configuration (configurationToken h c registry.application registry.identity) > 0 ∧
        configuration.reference.tx = locator.reference.tx := by
  intro registry member
  obtain ⟨seed, view, outputs, logged, accepted, identity, seedEq, locator, locatorMember, configuration,
    configurationMember, _, datum, positive, sameTransaction, _⟩ :=
    Proofs.registry_story h c t release world reachable registry member
  refine ⟨seed, view, outputs, logged, accepted, identity, seedEq, ?_, locator, locatorMember, configuration,
    configurationMember, datum, positive, sameTransaction⟩
  have mint := Proofs.genesis_configuration_mint h c t release seed registry.application view outputs accepted
  rw [identity]
  exact mint

/-- The locator output the genesis transaction of the history created for a registry, at the
output reference that transaction gave it, is unspent in every later world of the history,
whatever kind of transaction came between: the genesis is the record in the world's genesis log,
not a free witness, and the locator is its own output, still at the state script with its opening. -/
theorem locator_never_spent (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (world : CandidateWorld) (reachable : CandidateReachable h c t release world) :
    ∀ registry ∈ world.registries, ∃ seed view outputs,
      (⟨seed, registry.application, view, outputs⟩ : GenesisRecord) ∈ world.genesisLog ∧
      genesis .none h c t release seed registry.application view outputs = true ∧
      ∃ locator ∈ outputs,
        locatorShape release (locatorAsset h c registry.identity) locator = true ∧
        locator.datum = .locator seed registry.application ∧
        locator ∈ world.unspent := by
  intro registry member
  obtain ⟨seed, view, outputs, logged, accepted, _, _, locator, locatorMember, _, _, shape, datum, _, _, alive, _⟩ :=
    Proofs.registry_story h c t release world reachable registry member
  exact ⟨seed, view, outputs, logged, accepted, locator, locatorMember, shape, datum, alive⟩

/-- Every output of the transaction identity of a registry's genesis locator that is unspent in a
reachable world is an output of that genesis: no later transaction creates an output under an
earlier transaction's identity, so a moved configuration never poses as part of the genesis. -/
theorem genesis_transaction_closed (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (world : CandidateWorld) (reachable : CandidateReachable h c t release world) :
    ∀ registry ∈ world.registries, ∃ seed view outputs,
      (⟨seed, registry.application, view, outputs⟩ : GenesisRecord) ∈ world.genesisLog ∧
      genesis .none h c t release seed registry.application view outputs = true ∧
      ∃ locator ∈ outputs, ∀ o ∈ world.unspent, o.reference.tx = locator.reference.tx → o ∈ outputs := by
  intro registry member
  obtain ⟨seed, view, outputs, logged, accepted, _, _, locator, locatorMember, _, _, _, _, _, _, _, closed⟩ :=
    Proofs.registry_story h c t release world reachable registry member
  exact ⟨seed, view, outputs, logged, accepted, locator, locatorMember, closed⟩

/-- A fold of a reachable world uses the application its registry's genesis committed: that
genesis, which minted the application's configuration token for the registry, wrote exactly the
application the fold's redeemer opens, and the continuing registry keeps it. -/
theorem fold_under_genesis_application (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (before : CandidateWorld) (reachable : CandidateReachable h c t release before)
    (o : FoldObservation) (present : o.before ∈ before.registries)
    (accepted : fold .none h c t release o = true) :
    (∃ seed view outputs,
      (⟨seed, o.before.application, view, outputs⟩ : GenesisRecord) ∈ before.genesisLog ∧
      genesis .none h c t release seed o.before.application view outputs = true ∧
      o.before.identity = stateAsset h c release seed o.before.application ∧
      SingularApplicationHeld.Assets.mintQty view
        (configurationToken h c o.before.application o.before.identity) = 1) ∧
    o.after.application = o.before.application := by
  obtain ⟨seed, view, outputs, logged, accepted', identity, _, mint, _⟩ :=
    application_fixed_for_life h c t release before reachable o.before present
  exact ⟨⟨seed, view, outputs, logged, accepted', identity, mint⟩, (Proofs.fold_identity h c t release o accepted).2.2.2⟩

/-- An active token's name determines its registry, and through it the registry's seed and
application, under the collision-free finite codec and hash of the history's domain. -/
theorem active_name_commits_application (h : Hash) (c : Codec) (t : TrieCommit) (release : PublishedRelease)
    (world : CandidateWorld) (reachable : CandidateReachable h c t release world)
    (a b : PublicRegistry) (aMember : a ∈ world.registries) (bMember : b ∈ world.registries)
    (x y : Key)
    (encoding : FiniteEncoding c (world.domain ++ [.active a.identity x, .active b.identity y]))
    (collision : FiniteCollisionFree h c (world.domain ++ [.active a.identity x, .active b.identity y]))
    (same : activeAsset h c a.identity x = activeAsset h c b.identity y) :
    a.identity = b.identity ∧ x = y ∧ a.seed = b.seed ∧ a.application = b.application := by
  obtain ⟨aIdentity, aState, _⟩ := HistoryProofs.registry_identity h c t release world reachable a aMember
  obtain ⟨bIdentity, bState, _⟩ := HistoryProofs.registry_identity h c t release world reachable b bMember
  have activeA : Preimage.active a.identity x ∈ world.domain ++ [.active a.identity x, .active b.identity y] := by simp
  have activeB : Preimage.active b.identity y ∈ world.domain ++ [.active a.identity x, .active b.identity y] := by simp
  have injective := HistoryProofs.active_injective h c _ encoding collision a.identity b.identity x y activeA activeB same
  have openingA : Preimage.state a.seed a.application ∈ world.domain ++ [.active a.identity x, .active b.identity y] :=
    List.mem_append_left _ aState
  have openingB : Preimage.state b.seed b.application ∈ world.domain ++ [.active a.identity x, .active b.identity y] :=
    List.mem_append_left _ bState
  have names : (stateAsset h c release a.seed a.application).name = (stateAsset h c release b.seed b.application).name := by
    rw [← aIdentity, ← bIdentity, injective.1]
  have opened := encoding _ openingA _ openingB (collision _ openingA _ openingB names)
  injection opened with seedEq appEq
  exact ⟨injective.1, injective.2, seedEq, appEq⟩

/-- No decision of the state script reads the published application: replacing both
published application identities leaves the fold, the genesis and the recognition unchanged. -/
theorem state_script_ignores_published_application (m : Mutation) (h : Hash) (c : Codec)
    (t : TrieCommit) (release : PublishedRelease) (applicationPolicy applicationCredential : Nat) :
    (∀ o, fold m h c t { release with applicationPolicy, applicationCredential } o = fold m h c t release o) ∧
    (∀ seed application view outputs,
      genesis m h c t { release with applicationPolicy, applicationCredential } seed application view outputs =
      genesis m h c t release seed application view outputs) ∧
    (∀ seed application output,
      recognizeState m h c { release with applicationPolicy, applicationCredential } seed application output =
      recognizeState m h c release seed application output) :=
  ⟨fun _ => rfl, fun _ _ _ _ => rfl, fun _ _ _ => rfl⟩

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

end SingularApplicationHeld.StateApplicationStatements
