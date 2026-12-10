import SingularApplicationHeld.ReaderProofs
import SingularApplicationHeld.HistoryClaims

/-! Reader guarantees over observed evidence. -/
namespace SingularApplicationHeld.ReaderStatements
open Singular SingularApplicationHeld

set_option maxHeartbeats 2000000
set_option maxRecDepth 8192

local instance : LawfulBEq TokenId where
  eq_of_beq := Proofs.token_eq _ _
  rfl := by intro a; cases a; simp

local instance : LawfulBEq ApplicationParameters where
  eq_of_beq := by intro a b same; cases a; cases b; simp_all [reduceBEq]
  rfl := by intro a; cases a; simp [reduceBEq]

local instance : LawfulBEq OutRef where
  eq_of_beq := by intro a b same; cases a; cases b; simp_all [BEq.beq, instBEqOutRef.beq]
  rfl := by intro a; cases a; simp [BEq.beq, instBEqOutRef.beq]

local instance : LawfulBEq OutputDatum where
  eq_of_beq := by intro a b same; cases a <;> cases b <;> simp_all [reduceBEq]
  rfl := by intro a; cases a <;> simp [reduceBEq]

/-- Recognition by a known registry identity is the existing state recognition. -/
theorem state_recognition (h : Hash) (c : Codec) (release : PublishedRelease)
    (seed : OutRef) (application : Nat) (output : ObservedOutput) :
    recognizeReaderState release (stateAsset h c release seed application) output =
      recognizeState .none h c release seed application output := by
  apply Bool.eq_iff_iff.mpr
  rcases output with ⟨reference, credential, value, datum, assets, stakingCredential⟩
  cases assets with
  | nil => simp [recognizeReaderState, recognizeState, Proofs.applyGuard_none]
  | cons entry rest =>
    rcases entry with ⟨⟨policy, name⟩, amount⟩
    cases rest <;> simp [recognizeReaderState, recognizeState, Proofs.applyGuard_none,
      stateAsset, Bool.and_eq_true, and_assoc]
    all_goals intros <;> rfl

/-- Exact evidence permitting the live branch; no registry read is an input to it. -/
theorem live_inversion (h : Hash) (c : Codec) (t : TrieCommit) (decode : DecodeApplication)
    (request : ReaderRequest) (observed : ReaderObservation) (output : ObservedOutput) :
    readKey h c t decode request observed = .live output ↔
    ∃ release control payload,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [output] ∧
      quantity output (activeAsset h c request.registry request.key) = 1 ∧
      output.credential = release.applicationCredential ∧ output.credential ≠ request.registry.policy ∧
      terminationShape .none h c release output request.registry request.key = false ∧
      decoded decode output = some (.live control payload) ∧
      control.registry = request.registry ∧ control.key = request.key ∧
      control.activeAsset = activeAsset h c request.registry request.key ∧
      control.deposit ≤ output.lovelace := by
  rw [readKey, Proofs.refine_live]
  constructor
  · rintro ⟨active, release, control, payload, published, pending, decoding, registry, key, asset, deposit⟩
    obtain ⟨other, network, otherPublished, policy, outputs, one, custody, notState⟩ :=
      (Proofs.neutral_active h c t request observed output).mp active
    have same : other = release := Option.some.inj (otherPublished.symm.trans published)
    subst same
    exact ⟨other, control, payload, network, published, policy, outputs, one, custody, notState, pending,
      decoding, registry, key, asset, deposit⟩
  · rintro ⟨release, control, payload, network, published, policy, outputs, one, custody, notState, pending,
      decoding, registry, key, asset, deposit⟩
    exact ⟨(Proofs.neutral_active h c t request observed output).mpr
      ⟨release, network, published, policy, outputs, one, custody, notState⟩,
      release, control, payload, published, pending, decoding, registry, key, asset, deposit⟩

/-- Pending is the application's exact termination request, including its active token. -/
theorem pending_termination_inversion (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (output : ObservedOutput) :
    readKey h c t decode request observed = .pendingTermination output ↔
    ∃ release,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [output] ∧
      quantity output (activeAsset h c request.registry request.key) = 1 ∧
      output.credential = release.applicationCredential ∧ output.credential ≠ request.registry.policy ∧
      terminationShape .none h c release output request.registry request.key = true := by
  rw [readKey, Proofs.refine_pending]
  constructor
  · rintro ⟨active, release, published, pending⟩
    obtain ⟨other, network, otherPublished, policy, outputs, one, custody, notState⟩ :=
      (Proofs.neutral_active h c t request observed output).mp active
    have same : other = release := Option.some.inj (otherPublished.symm.trans published)
    subst same
    exact ⟨other, network, published, policy, outputs, one, custody, notState, pending⟩
  · rintro ⟨release, network, published, policy, outputs, one, custody, notState, pending⟩
    exact ⟨(Proofs.neutral_active h c t request observed output).mpr
      ⟨release, network, published, policy, outputs, one, custody, notState⟩, release, published, pending⟩

/-- Terminal needs the verified registry, its recognised state and the key's terminal trie lookup. -/
theorem terminal_inversion (h : Hash) (c : Codec) (t : TrieCommit) (decode : DecodeApplication)
    (request : ReaderRequest) (observed : ReaderObservation) (state : ReaderState) :
    readKey h c t decode request observed = .terminal state ↔
    ∃ release,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [] ∧
      RegistryOpened h c release request observed ∧
      observed.state = .complete [state.output] ∧ observed.trie = .complete state.trie ∧
      recognizeReaderState release request.registry state.output = true ∧
      state.output.datum = .root (t state.trie) ∧
      trieGet state.trie request.key = .known .terminal := by
  rw [readKey, Proofs.refine_terminal]
  exact Proofs.neutral_terminal h c t request observed state

/-- Unknown is a lookup in the verified registry's recognised state, never an empty asset answer. -/
theorem never_registered_inversion (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (state : ReaderState) :
    readKey h c t decode request observed = .neverRegistered state ↔
    ∃ release,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [] ∧
      RegistryOpened h c release request observed ∧
      observed.state = .complete [state.output] ∧ observed.trie = .complete state.trie ∧
      recognizeReaderState release request.registry state.output = true ∧
      state.output.datum = .root (t state.trie) ∧
      trieGet state.trie request.key = .unknown := by
  rw [readKey, Proofs.refine_never_registered]
  exact Proofs.neutral_never_registered h c t request observed state

private theorem token_implies_active (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (world : CandidateWorld) (registry : PublicRegistry)
    (key : Key) (observed : ReaderObservation) (output : ObservedOutput)
    (history : HistoryPremises h c t release world registry key)
    (evidence : ReaderEvidenceCorrespondence h c world registry key observed)
    (outputs : observed.activeOutputs = .complete [output])
    (one : quantity output (activeAsset h c registry.identity key) = 1) :
    trieGet registry.trie key = .known .active ∧ output ∈ world.unspent := by
  have complete := evidence.1 [output] outputs
  have filtered : output ∈ world.unspent.filter
      (fun candidate => quantity candidate (activeAsset h c registry.identity key) > 0) := by
    rw [← complete]
    simp
  have member := (List.mem_filter.mp filtered).1
  have positive : 0 < liveActiveCount h c registry.identity key world.unspent := by
    apply Nat.sum_pos_iff_exists_pos.mpr
    exact ⟨1, List.mem_map.mpr ⟨output, member, one⟩, by decide⟩
  have supply := HistoryStatements.supply_in_step h c t release world registry key history
  have active : trieGet registry.trie key = .known .active := by
    by_cases present : trieGet registry.trie key = .known .active
    · exact present
    · simp only [SupplyAt, present, ↓reduceIte] at supply
      omega
  exact ⟨active, member⟩

/-- In every reachable world a live answer has an active leaf and genuine custody. -/
theorem live_sound (h : Hash) (c : Codec) (t : TrieCommit) (decode : DecodeApplication)
    (release : PublishedRelease) (world : CandidateWorld) (registry : PublicRegistry)
    (network : Nat) (key : Key) (observed : ReaderObservation) (output : ObservedOutput)
    (_history : HistoryPremises h c t release world registry key)
    (_evidence : ReaderEvidenceCorrespondence h c world registry key observed)
    (_release : observed.release = some release)
    (_answer : readKey h c t decode ⟨network, registry.identity, key⟩ observed = .live output) :
    trieGet registry.trie key = .known .active ∧ output ∈ world.unspent ∧
    output.credential = release.applicationCredential ∧
    quantity output (activeAsset h c registry.identity key) = 1 ∧
    ∃ control payload, decoded decode output = some (.live control payload) ∧
      control.registry = registry.identity ∧ control.key = key ∧
      control.activeAsset = activeAsset h c registry.identity key ∧
      control.deposit ≤ output.lovelace := by
  obtain ⟨actual, control, payload, networkSeen, published, policy, outputs, one,
    custody, notState, pending, decoding, registryBinding, keyBinding, assetBinding, deposit⟩ :=
      (live_inversion h c t decode ⟨network, registry.identity, key⟩ observed output).mp _answer
  have same : actual = release := Option.some.inj (published.symm.trans _release)
  subst actual
  have result := token_implies_active h c t release world registry key observed output _history _evidence outputs one
  exact ⟨result.1, result.2, custody, one, control, payload, decoding,
    registryBinding, keyBinding, assetBinding, deposit⟩

/-- Booking does not turn the leaf terminal; its token stays in this key's request. -/
theorem pending_termination_sound (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (release : PublishedRelease) (world : CandidateWorld)
    (registry : PublicRegistry) (network : Nat) (key : Key) (observed : ReaderObservation)
    (output : ObservedOutput)
    (_history : HistoryPremises h c t release world registry key)
    (_evidence : ReaderEvidenceCorrespondence h c world registry key observed)
    (_release : observed.release = some release)
    (_answer : readKey h c t decode ⟨network, registry.identity, key⟩ observed = .pendingTermination output) :
    trieGet registry.trie key = .known .active ∧ output ∈ world.unspent ∧
    terminationShape .none h c release output registry.identity key = true := by
  obtain ⟨actual, networkSeen, published, policy, outputs, one, custody, notState, pending⟩ :=
    (pending_termination_inversion h c t decode ⟨network, registry.identity, key⟩ observed output).mp _answer
  have same : actual = release := Option.some.inj (published.symm.trans _release)
  subst actual
  have result := token_implies_active h c t release world registry key observed output _history _evidence outputs one
  exact ⟨result.1, result.2, pending⟩

/-- State and lookup correspondence bind the returned terminal leaf to the reachable world. -/
theorem terminal_sound (h : Hash) (c : Codec) (t : TrieCommit) (decode : DecodeApplication)
    (release : PublishedRelease) (world : CandidateWorld) (registry : PublicRegistry)
    (network : Nat) (key : Key) (observed : ReaderObservation) (state : ReaderState)
    (_history : HistoryPremises h c t release world registry key)
    (_evidence : ReaderEvidenceCorrespondence h c world registry key observed)
    (_answer : readKey h c t decode ⟨network, registry.identity, key⟩ observed = .terminal state) :
    state.output = registry.state ∧ state.trie = registry.trie ∧
    trieGet registry.trie key = .known .terminal ∧
    ∃ locator ∈ world.unspent, ∃ configuration ∈ world.unspent,
      configuration.reference.tx = locator.reference.tx := by
  obtain ⟨actual, networkSeen, published, policy, outputs, ⟨locator, configuration, seed, locatorSeen, _, _, _,
    configurationSeen, _, sameTransaction⟩, stateSeen, trieSeen, recognised, root, leaf⟩ :=
    (terminal_inversion h c t decode ⟨network, registry.identity, key⟩ observed state).mp _answer
  have stateEqual := _evidence.2.1 state.output stateSeen
  have trieEqual := _evidence.2.2.1 state.trie trieSeen
  exact ⟨stateEqual, trieEqual, by simpa [trieEqual] using leaf,
    locator, by
      have census := _evidence.2.2.2.1 [locator] locatorSeen
      have mem : locator ∈ world.unspent.filter
          (fun output => quantity output (locatorAsset h c registry.identity) > 0) := by rw [← census]; simp
      exact (List.mem_filter.mp mem).1,
    configuration, by
      have census := _evidence.2.2.2.2 [configuration] configurationSeen
      have mem : configuration ∈ world.unspent.filter (fun output =>
          quantity output (configurationToken h c registry.application registry.identity) > 0) := by
        rw [← census]; simp
      exact (List.mem_filter.mp mem).1,
    sameTransaction⟩

/-- A never-registered conclusion means this key is unknown in the reachable trie. -/
theorem never_registered_sound (h : Hash) (c : Codec) (t : TrieCommit) (decode : DecodeApplication)
    (release : PublishedRelease) (world : CandidateWorld) (registry : PublicRegistry)
    (network : Nat) (key : Key) (observed : ReaderObservation) (state : ReaderState)
    (_history : HistoryPremises h c t release world registry key)
    (_evidence : ReaderEvidenceCorrespondence h c world registry key observed)
    (_answer : readKey h c t decode ⟨network, registry.identity, key⟩ observed = .neverRegistered state) :
    state.output = registry.state ∧ state.trie = registry.trie ∧ trieGet registry.trie key = .unknown ∧
    ∃ locator ∈ world.unspent, ∃ configuration ∈ world.unspent,
      configuration.reference.tx = locator.reference.tx := by
  obtain ⟨actual, networkSeen, published, policy, outputs, ⟨locator, configuration, seed, locatorSeen, _, _, _,
    configurationSeen, _, sameTransaction⟩, stateSeen, trieSeen, recognised, root, leaf⟩ :=
    (never_registered_inversion h c t decode ⟨network, registry.identity, key⟩ observed state).mp _answer
  have stateEqual := _evidence.2.1 state.output stateSeen
  have trieEqual := _evidence.2.2.1 state.trie trieSeen
  exact ⟨stateEqual, trieEqual, by simpa [trieEqual] using leaf,
    locator, by
      have census := _evidence.2.2.2.1 [locator] locatorSeen
      have mem : locator ∈ world.unspent.filter
          (fun output => quantity output (locatorAsset h c registry.identity) > 0) := by rw [← census]; simp
      exact (List.mem_filter.mp mem).1,
    configuration, by
      have census := _evidence.2.2.2.2 [configuration] configurationSeen
      have mem : configuration ∈ world.unspent.filter (fun output =>
          quantity output (configurationToken h c registry.application registry.identity) > 0) := by
        rw [← census]; simp
      exact (List.mem_filter.mp mem).1,
    sameTransaction⟩

/-- Missing, failed or incomplete observations never supply either negative conclusion;
an absence needs the locator, the configuration, the state and the trie, each complete. -/
theorem no_absence_from_missing_evidence (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (_missing : observed.network = .missing ∨
      (∀ magic, observed.network ≠ .complete magic) ∨
      (∀ outputs, observed.activeOutputs ≠ .complete outputs) ∨
      (((∀ output, observed.locator ≠ .complete [output]) ∨
        (∀ output, observed.configuration ≠ .complete [output]) ∨
        (∀ output, observed.state ≠ .complete [output]) ∨
        (∀ trie, observed.trie ≠ .complete trie)) ∧ observed.activeOutputs = .complete [])) :
    (readKey h c t decode request observed).isAbsence = false := by
  cases answer : readKey h c t decode request observed with
  | live output => rfl
  | pendingTermination output => rfl
  | unavailable read reason => rfl
  | refused reason => rfl
  | terminal state =>
    obtain ⟨release, networkSeen, published, policy, outputs, ⟨locator, configuration, seed, locatorSeen, _, _, _,
      configurationSeen, _, _⟩, stateSeen, trieSeen, recognised, root, leaf⟩ :=
      (terminal_inversion h c t decode request observed state).mp answer
    rcases _missing with missing | noNetwork | noOutputs | ⟨noLocator | noConfiguration | noState | noTrie, empty⟩
    · simp_all
    · exact False.elim (noNetwork request.network networkSeen)
    · exact False.elim (noOutputs [] outputs)
    · exact False.elim (noLocator locator locatorSeen)
    · exact False.elim (noConfiguration configuration configurationSeen)
    · exact False.elim (noState state.output stateSeen)
    · exact False.elim (noTrie state.trie trieSeen)
  | neverRegistered state =>
    obtain ⟨release, networkSeen, published, policy, outputs, ⟨locator, configuration, seed, locatorSeen, _, _, _,
      configurationSeen, _, _⟩, stateSeen, trieSeen, recognised, root, leaf⟩ :=
      (never_registered_inversion h c t decode request observed state).mp answer
    rcases _missing with missing | noNetwork | noOutputs | ⟨noLocator | noConfiguration | noState | noTrie, empty⟩
    · simp_all
    · exact False.elim (noNetwork request.network networkSeen)
    · exact False.elim (noOutputs [] outputs)
    · exact False.elim (noLocator locator locatorSeen)
    · exact False.elim (noConfiguration configuration configurationSeen)
    · exact False.elim (noState state.output stateSeen)
    · exact False.elim (noTrie state.trie trieSeen)

/-- Failed, missing and incomplete network answers retain their read name and reason. -/
theorem network_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (reason : ReaderUnavailable) (_failure : observed.network.unavailableReason = some reason) :
    readKey h c t decode request observed = .unavailable .network reason := by
  cases answer : observed.network <;> simp_all [readKey, readNeutralKey, refineReaderAnswer, ReaderRead.unavailableReason]

/-- A failed active-token lookup is unavailable, not a negative lookup. -/
theorem active_outputs_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy)
    (_failure : observed.activeOutputs.unavailableReason = some reason) :
    readKey h c t decode request observed = .unavailable .activeOutputs reason := by
  cases answer : observed.activeOutputs <;> simp_all [readKey, readNeutralKey, refineReaderAnswer, ReaderRead.unavailableReason]

/-- A failed locator lookup is unavailable, named after an empty active answer. -/
theorem locator_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_failure : observed.locator.unavailableReason = some reason) :
    readKey h c t decode request observed = .unavailable .locator reason := by
  cases answer : observed.locator <;> simp_all [readKey, readNeutralKey, refineReaderAnswer, ReaderRead.unavailableReason]

/-- A complete answer with no locator output is unavailable, never an absence. -/
theorem locator_not_found (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete []) :
    readKey h c t decode request observed = .unavailable .locator .locatorNotFound := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- More than one locator output is unavailable: the registry cannot be verified. -/
theorem locator_ambiguous (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (first second : ObservedOutput) (rest : List ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete (first :: second :: rest)) :
    readKey h c t decode request observed = .unavailable .locator .locatorAmbiguous := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A locator output at the wrong address, with a stake credential, extra assets or another
datum category is unavailable. -/
theorem locator_not_recognized (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_unrecognised : recognizeReaderLocator h c release request.registry locator = false) :
    readKey h c t decode request observed = .unavailable .locator .locatorNotRecognized := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A locator naming another application than the published one is refused, whatever the
rest of the evidence says. -/
theorem locator_foreign_application (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef) (application : Nat)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, application))
    (_foreign : application ≠ release.applicationPolicy) :
    readKey h c t decode request observed =
      .refused (.locatorForeignApplication application release.applicationPolicy) := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A locator whose recorded seed and application do not hash to the requested registry's
state name is refused. -/
theorem locator_opening_mismatch (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_mismatch : stateAsset h c release seed release.applicationPolicy ≠ request.registry) :
    readKey h c t decode request observed = .refused (.locatorOpeningMismatch request.registry) := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A failed configuration lookup is unavailable, named after a verified locator. -/
theorem configuration_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_failure : observed.configuration.unavailableReason = some reason) :
    readKey h c t decode request observed = .unavailable .configuration reason := by
  cases answer : observed.configuration <;> simp_all [readKey, readNeutralKey, refineReaderAnswer, ReaderRead.unavailableReason]

/-- A complete answer with no configuration output is unavailable, never an absence. -/
theorem configuration_not_found (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_configuration : observed.configuration = .complete []) :
    readKey h c t decode request observed = .unavailable .configuration .configurationNotFound := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- More than one configuration output is unavailable: the registry cannot be verified. -/
theorem configuration_ambiguous (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef)
    (first second : ObservedOutput) (rest : List ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_configuration : observed.configuration = .complete (first :: second :: rest)) :
    readKey h c t decode request observed = .unavailable .configuration .configurationAmbiguous := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A configuration output at the wrong address, with a stake credential, extra assets or
another datum category is unavailable. -/
theorem configuration_not_recognized (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator configuration : ObservedOutput) (seed : OutRef)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_configuration : observed.configuration = .complete [configuration])
    (_unrecognised : recognizeReaderConfiguration h c release request.registry configuration = false) :
    readKey h c t decode request observed = .unavailable .configuration .configurationNotRecognized := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A configuration created in another transaction than the locator is refused. -/
theorem configuration_other_transaction (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator configuration : ObservedOutput) (seed : OutRef)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_configuration : observed.configuration = .complete [configuration])
    (_configurationShape : recognizeReaderConfiguration h c release request.registry configuration = true)
    (_other : configuration.reference.tx ≠ locator.reference.tx) :
    readKey h c t decode request observed =
      .refused (.configurationOtherTransaction locator.reference.tx configuration.reference.tx) := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- The state read's failure remains named after a verified registry. -/
theorem state_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_failure : observed.state.unavailableReason = some reason) :
    readKey h c t decode request observed = .unavailable .state reason := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  cases answer : observed.state <;> simp_all [readKey, readNeutralKey, refineReaderAnswer, ReaderRead.unavailableReason]

/-- A complete empty state answer is unavailable, not an unknown key. -/
theorem state_not_found (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete []) :
    readKey h c t decode request observed = .unavailable .state .stateNotFound := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- More than one state output is unavailable: the registry's root cannot be read. -/
theorem state_ambiguous (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (first second : ObservedOutput) (rest : List ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete (first :: second :: rest)) :
    readKey h c t decode request observed = .unavailable .state .stateAmbiguous := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- Extra assets, a stake credential, a non-root datum or any other failed state recognition
cannot supply a conclusion; the exact answer is a named unavailable state read. -/
theorem state_not_recognized (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete [output])
    (_unrecognised : recognizeReaderState release request.registry output = false) :
    readKey h c t decode request observed = .unavailable .state .stateNotRecognized := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A recognised state cannot turn a failed trie read into an absence. -/
theorem trie_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete [output])
    (_recognised : recognizeReaderState release request.registry output = true)
    (_failure : observed.trie.unavailableReason = some reason) :
    readKey h c t decode request observed = .unavailable .trie reason := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  cases answer : observed.trie <;> simp_all [readKey, readNeutralKey, refineReaderAnswer, ReaderRead.unavailableReason]

/-- The recognised state does not authenticate trie content with another root. -/
theorem trie_root_mismatch (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput) (trie : Trie)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete [output])
    (_recognised : recognizeReaderState release request.registry output = true)
    (_trie : observed.trie = .complete trie)
    (_mismatch : output.datum ≠ .root (t trie)) :
    readKey h c t decode request observed = .unavailable .trie .trieRootMismatch := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- Live and pending answers need no registry read: neither the locator, the configuration,
the state nor the trie is an input to them. -/
theorem holding_answer_ignores_registry_reads (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (locator configuration state : ReaderRead (List ObservedOutput)) (trie : ReaderRead Trie)
    (_holding : ∃ output, readKey h c t decode request observed = .live output ∨
      readKey h c t decode request observed = .pendingTermination output) :
    readKey h c t decode request {observed with locator, configuration, state, trie} =
      readKey h c t decode request observed := by
  obtain ⟨output, live | pending⟩ := _holding
  · rw [live]
    apply (live_inversion h c t decode request {observed with locator, configuration, state, trie} output).mpr
    exact (live_inversion h c t decode request observed output).mp live
  · rw [pending]
    apply (pending_termination_inversion h c t decode request {observed with locator, configuration, state, trie} output).mpr
    exact (pending_termination_inversion h c t decode request observed output).mp pending

/-- The network answer has precedence over every later observation. -/
theorem wrong_network_first (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (served : Nat) (_network : observed.network = .complete served)
    (_different : served ≠ request.network) :
    readKey h c t decode request observed = .refused (.wrongNetwork request.network served) := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- An unpublished policy is refused before looking for the active token. -/
theorem unknown_state_policy (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (_network : observed.network = .complete request.network) (_release : observed.release = none) :
    readKey h c t decode request observed = .refused (.unknownStatePolicy request.registry.policy) := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A release for another state policy cannot authorize a conclusion. -/
theorem foreign_state_policy (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (_network : observed.network = .complete request.network)
    (_release : observed.release = some release) (_foreign : request.registry.policy ≠ release.statePolicy) :
    readKey h c t decode request observed =
      .refused (.foreignStatePolicy request.registry.policy release.statePolicy) := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- Even a correctly named token at the state address is outside application custody. -/
theorem token_outside_custody (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [output])
    (_quantity : quantity output (activeAsset h c request.registry request.key) = 1)
    (_outside : output.credential ≠ release.applicationCredential ∨ output.credential = request.registry.policy) :
    readKey h c t decode request observed =
      .refused (.tokenOutsideApplicationCustody output.reference output.credential) := by
  rcases _outside with outside | atState
  · simp_all [readKey, readNeutralKey, refineReaderAnswer]
  · simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- More than one returned output is conflicting, regardless of datum or location. -/
theorem conflicting_outputs (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (outputs : List ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete outputs)
    (_multiple : 1 < outputs.length) :
    readKey h c t decode request observed = .refused .conflictingEvidence := by
  cases outputs with
  | nil => simp_all
  | cons first rest =>
    cases rest with
    | nil => simp_all
    | cons second rest => simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A non-unit quantity never becomes evidence of a key's status. -/
theorem conflicting_quantity (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [output])
    (_quantity : quantity output (activeAsset h c request.registry request.key) ≠ 1) :
    readKey h c t decode request observed = .refused .conflictingEvidence := by
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A unit token in custody with a datum that decodes as neither holding nor
termination request is conflicting evidence. -/
theorem undecodable_holding (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [output])
    (_quantity : quantity output (activeAsset h c request.registry request.key) = 1)
    (_custody : output.credential = release.applicationCredential ∧ output.credential ≠ request.registry.policy)
    (_notPending : terminationShape .none h c release output request.registry request.key = false)
    (_decode : decoded decode output = none) :
    readKey h c t decode request observed = .refused .conflictingEvidence := by
  rcases _custody with ⟨atApp, notState⟩
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- A pending registration datum is not a live holding of an existing token. -/
theorem registration_is_not_a_holding (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput) (data : RegistrationData)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [output])
    (_quantity : quantity output (activeAsset h c request.registry request.key) = 1)
    (_custody : output.credential = release.applicationCredential ∧ output.credential ≠ request.registry.policy)
    (_notPending : terminationShape .none h c release output request.registry request.key = false)
    (_decode : decoded decode output = some (.registration data)) :
    readKey h c t decode request observed = .refused .conflictingEvidence := by
  rcases _custody with ⟨atApp, notState⟩
  simp_all [readKey, readNeutralKey, refineReaderAnswer]

/-- Any wrong registry, key, active asset or uncovered deposit in a decoded live
control is conflicting evidence, even when the token itself is correct. -/
theorem invalid_live_control (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput) (control : ProtectedControl) (payload : Nat)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [output])
    (_quantity : quantity output (activeAsset h c request.registry request.key) = 1)
    (_custody : output.credential = release.applicationCredential ∧ output.credential ≠ request.registry.policy)
    (_notPending : terminationShape .none h c release output request.registry request.key = false)
    (_decode : decoded decode output = some (.live control payload))
    (_invalid : control.registry ≠ request.registry ∨ control.key ≠ request.key ∨
      control.activeAsset ≠ activeAsset h c request.registry request.key ∨ output.lovelace < control.deposit) :
    readKey h c t decode request observed = .refused .conflictingEvidence := by
  rcases _custody with ⟨atApp, notState⟩
  rcases _invalid with registry | key | asset | deposit
  · simp_all [readKey, readNeutralKey, refineReaderAnswer]
  · simp_all [readKey, readNeutralKey, refineReaderAnswer]
  · simp_all [readKey, readNeutralKey, refineReaderAnswer]
  · have uncovered : ¬control.deposit ≤ output.lovelace := by omega
    have distinct : release.applicationCredential ≠ release.statePolicy := by simpa [atApp, _policy] using notState
    simp [readKey, readNeutralKey, refineReaderAnswer, _network, _release, _policy, _outputs, _quantity, atApp, distinct,
      _notPending, _decode, uncovered]

/-- With no token, an active leaf is a conflict, not an absence. The same exact
answer covers the legacy known-absent leaf; only unknown and terminal conclude. -/
theorem known_nonterminal_leaf_without_token (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput) (trie : Trie) (leaf : State)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete [output])
    (_recognised : recognizeReaderState release request.registry output = true)
    (_trie : observed.trie = .complete trie) (_root : output.datum = .root (t trie))
    (_leaf : trieGet trie request.key = .known leaf) (_notTerminal : leaf ≠ .terminal) :
    readKey h c t decode request observed = .refused .conflictingEvidence := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  cases leaf <;> simp_all [readKey, readNeutralKey, refineReaderAnswer]

end SingularApplicationHeld.ReaderStatements
