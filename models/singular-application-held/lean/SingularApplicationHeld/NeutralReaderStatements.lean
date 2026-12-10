import SingularApplicationHeld.ReaderStatements

/-! Neutral custody guarantees and the application refinement boundary. -/
namespace SingularApplicationHeld.NeutralReaderStatements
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

/-- Exactly the evidence for an active custody answer, without a decoder. -/
theorem active_inversion (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation) (output : ObservedOutput) :
    readNeutralKey h c t request observed = .active output ↔
    ∃ release,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [output] ∧
      quantity output (activeAsset h c request.registry request.key) = 1 ∧
      output.credential = release.applicationCredential ∧ output.credential ≠ request.registry.policy := by
  exact Proofs.neutral_active h c t request observed output

/-- Reachable supply makes the custody answer an active leaf of this key. -/
theorem active_sound (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (world : CandidateWorld) (registry : PublicRegistry)
    (network : Nat) (key : Key) (observed : ReaderObservation) (output : ObservedOutput)
    (_history : HistoryPremises h c t release world registry key)
    (_evidence : ReaderEvidenceCorrespondence h c world registry key observed)
    (_release : observed.release = some release)
    (_answer : readNeutralKey h c t ⟨network, registry.identity, key⟩ observed = .active output) :
    trieGet registry.trie key = .known .active ∧ output ∈ world.unspent ∧
    output.credential = release.applicationCredential ∧ output.credential ≠ registry.identity.policy ∧
    quantity output (activeAsset h c registry.identity key) = 1 := by
  obtain ⟨published, networkSeen, publishedSeen, policy, outputs, one, custody, notState⟩ :=
    (active_inversion h c t ⟨network, registry.identity, key⟩ observed output).mp _answer
  have same : published = release := Option.some.inj (publishedSeen.symm.trans _release)
  subst published
  have complete := _evidence.1 [output] outputs
  have filtered : output ∈ world.unspent.filter
      (fun candidate => quantity candidate (activeAsset h c registry.identity key) > 0) := by
    rw [← complete]
    simp
  have member := (List.mem_filter.mp filtered).1
  have positive : 0 < liveActiveCount h c registry.identity key world.unspent := by
    apply Nat.sum_pos_iff_exists_pos.mpr
    exact ⟨1, List.mem_map.mpr ⟨output, member, one⟩, by decide⟩
  have supply := HistoryStatements.supply_in_step h c t release world registry key _history
  have active : trieGet registry.trie key = .known .active := by
    by_cases present : trieGet registry.trie key = .known .active
    · exact present
    · simp only [SupplyAt, present, ↓reduceIte] at supply
      omega
  exact ⟨active, member, custody, notState, one⟩

/-- Terminal needs the verified registry, its recognised state and the key's terminal trie lookup. -/
theorem terminal_inversion (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation) (state : ReaderState) :
    readNeutralKey h c t request observed = .terminal state ↔
    ∃ release,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [] ∧
      RegistryOpened h c release request observed ∧
      observed.state = .complete [state.output] ∧ observed.trie = .complete state.trie ∧
      recognizeReaderState release request.registry state.output = true ∧
      state.output.datum = .root (t state.trie) ∧
      trieGet state.trie request.key = .known .terminal := by
  exact Proofs.neutral_terminal h c t request observed state

/-- Unknown is a lookup in the verified registry's recognised state, never an empty asset answer. -/
theorem never_registered_inversion (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (state : ReaderState) :
    readNeutralKey h c t request observed = .neverRegistered state ↔
    ∃ release,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [] ∧
      RegistryOpened h c release request observed ∧
      observed.state = .complete [state.output] ∧ observed.trie = .complete state.trie ∧
      recognizeReaderState release request.registry state.output = true ∧
      state.output.datum = .root (t state.trie) ∧
      trieGet state.trie request.key = .unknown := by
  exact Proofs.neutral_never_registered h c t request observed state

theorem terminal_sound (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (world : CandidateWorld) (registry : PublicRegistry)
    (network : Nat) (key : Key) (observed : ReaderObservation) (state : ReaderState)
    (_history : HistoryPremises h c t release world registry key)
    (_evidence : ReaderEvidenceCorrespondence h c world registry key observed)
    (_answer : readNeutralKey h c t ⟨network, registry.identity, key⟩ observed = .terminal state) :
    state.output = registry.state ∧ state.trie = registry.trie ∧
    trieGet registry.trie key = .known .terminal ∧
    ∃ locator ∈ world.unspent, ∃ configuration ∈ world.unspent,
      configuration.reference.tx = locator.reference.tx := by
  apply ReaderStatements.terminal_sound h c t (fun _ => none) release world registry network key observed state
    _history _evidence
  simp [readKey, _answer, refineReaderAnswer]

theorem never_registered_sound (h : Hash) (c : Codec) (t : TrieCommit)
    (release : PublishedRelease) (world : CandidateWorld) (registry : PublicRegistry)
    (network : Nat) (key : Key) (observed : ReaderObservation) (state : ReaderState)
    (_history : HistoryPremises h c t release world registry key)
    (_evidence : ReaderEvidenceCorrespondence h c world registry key observed)
    (_answer : readNeutralKey h c t ⟨network, registry.identity, key⟩ observed = .neverRegistered state) :
    state.output = registry.state ∧ state.trie = registry.trie ∧ trieGet registry.trie key = .unknown ∧
    ∃ locator ∈ world.unspent, ∃ configuration ∈ world.unspent,
      configuration.reference.tx = locator.reference.tx := by
  apply ReaderStatements.never_registered_sound h c t (fun _ => none) release world registry network key observed state
    _history _evidence
  simp [readKey, _answer, refineReaderAnswer]

/-- Missing, failed or incomplete observations never supply either negative conclusion;
an absence needs the locator, the configuration, the state and the trie, each complete. -/
theorem no_absence_from_missing_evidence (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (_missing : observed.network = .missing ∨
      (∀ magic, observed.network ≠ .complete magic) ∨
      (∀ outputs, observed.activeOutputs ≠ .complete outputs) ∨
      (((∀ output, observed.locator ≠ .complete [output]) ∨
        (∀ output, observed.configuration ≠ .complete [output]) ∨
        (∀ output, observed.state ≠ .complete [output]) ∨
        (∀ trie, observed.trie ≠ .complete trie)) ∧ observed.activeOutputs = .complete [])) :
    (readNeutralKey h c t request observed).isAbsence = false := by
  cases answer : readNeutralKey h c t request observed with
  | active output => rfl
  | unavailable read reason => rfl
  | refused reason => rfl
  | terminal state =>
    obtain ⟨release, networkSeen, published, policy, outputs, ⟨locator, configuration, seed, locatorSeen, _, _, _,
      configurationSeen, _, _⟩, stateSeen, trieSeen, recognised, root, leaf⟩ :=
      (terminal_inversion h c t request observed state).mp answer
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
      (never_registered_inversion h c t request observed state).mp answer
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
    (request : ReaderRequest) (observed : ReaderObservation)
    (reason : ReaderUnavailable) (_failure : observed.network.unavailableReason = some reason) :
    readNeutralKey h c t request observed = .unavailable .network reason := by
  cases answer : observed.network <;> simp_all [readNeutralKey, ReaderRead.unavailableReason]

/-- A failed active-token lookup is unavailable, not a negative lookup. -/
theorem active_outputs_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy)
    (_failure : observed.activeOutputs.unavailableReason = some reason) :
    readNeutralKey h c t request observed = .unavailable .activeOutputs reason := by
  cases answer : observed.activeOutputs <;> simp_all [readNeutralKey, ReaderRead.unavailableReason]

/-- A failed locator lookup is unavailable, named after an empty active answer. -/
theorem locator_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_failure : observed.locator.unavailableReason = some reason) :
    readNeutralKey h c t request observed = .unavailable .locator reason := by
  cases answer : observed.locator <;> simp_all [readNeutralKey, ReaderRead.unavailableReason]

/-- A complete answer with no locator output is unavailable, never an absence. -/
theorem locator_not_found (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete []) :
    readNeutralKey h c t request observed = .unavailable .locator .locatorNotFound := by
  simp_all [readNeutralKey]

/-- More than one locator output is unavailable: the registry cannot be verified. -/
theorem locator_ambiguous (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (first second : ObservedOutput) (rest : List ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete (first :: second :: rest)) :
    readNeutralKey h c t request observed = .unavailable .locator .locatorAmbiguous := by
  simp_all [readNeutralKey]

/-- A locator output at the wrong address, with a stake credential, extra assets or another
datum category is unavailable. -/
theorem locator_not_recognized (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_unrecognised : recognizeReaderLocator h c release request.registry locator = false) :
    readNeutralKey h c t request observed = .unavailable .locator .locatorNotRecognized := by
  simp_all [readNeutralKey]

/-- A locator naming another application than the published one is refused, whatever the
rest of the evidence says. -/
theorem locator_foreign_application (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef) (application : Nat)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, application))
    (_foreign : application ≠ release.applicationPolicy) :
    readNeutralKey h c t request observed =
      .refused (.locatorForeignApplication application release.applicationPolicy) := by
  simp_all [readNeutralKey]

/-- A locator whose recorded seed and application do not hash to the requested registry's
state name is refused. -/
theorem locator_opening_mismatch (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_mismatch : stateAsset h c release seed release.applicationPolicy ≠ request.registry) :
    readNeutralKey h c t request observed = .refused (.locatorOpeningMismatch request.registry) := by
  simp_all [readNeutralKey]

/-- A failed configuration lookup is unavailable, named after a verified locator. -/
theorem configuration_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_failure : observed.configuration.unavailableReason = some reason) :
    readNeutralKey h c t request observed = .unavailable .configuration reason := by
  cases answer : observed.configuration <;> simp_all [readNeutralKey, ReaderRead.unavailableReason]

/-- A complete answer with no configuration output is unavailable, never an absence. -/
theorem configuration_not_found (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_configuration : observed.configuration = .complete []) :
    readNeutralKey h c t request observed = .unavailable .configuration .configurationNotFound := by
  simp_all [readNeutralKey]

/-- More than one configuration output is unavailable: the registry cannot be verified. -/
theorem configuration_ambiguous (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator : ObservedOutput) (seed : OutRef)
    (first second : ObservedOutput) (rest : List ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_configuration : observed.configuration = .complete (first :: second :: rest)) :
    readNeutralKey h c t request observed = .unavailable .configuration .configurationAmbiguous := by
  simp_all [readNeutralKey]

/-- A configuration output at the wrong address, with a stake credential, extra assets or
another datum category is unavailable. -/
theorem configuration_not_recognized (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (locator configuration : ObservedOutput) (seed : OutRef)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_locator : observed.locator = .complete [locator])
    (_recognised : recognizeReaderLocator h c release request.registry locator = true)
    (_opening : locatorOpening locator = some (seed, release.applicationPolicy))
    (_opened : stateAsset h c release seed release.applicationPolicy = request.registry)
    (_configuration : observed.configuration = .complete [configuration])
    (_unrecognised : recognizeReaderConfiguration h c release request.registry configuration = false) :
    readNeutralKey h c t request observed = .unavailable .configuration .configurationNotRecognized := by
  simp_all [readNeutralKey]

/-- A configuration created in another transaction than the locator is refused. -/
theorem configuration_other_transaction (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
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
    readNeutralKey h c t request observed =
      .refused (.configurationOtherTransaction locator.reference.tx configuration.reference.tx) := by
  simp_all [readNeutralKey]

/-- The state read's failure remains named after a verified registry. -/
theorem state_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_failure : observed.state.unavailableReason = some reason) :
    readNeutralKey h c t request observed = .unavailable .state reason := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  cases answer : observed.state <;> simp_all [readNeutralKey, ReaderRead.unavailableReason]

/-- A complete empty state answer is unavailable, not an unknown key. -/
theorem state_not_found (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete []) :
    readNeutralKey h c t request observed = .unavailable .state .stateNotFound := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  simp_all [readNeutralKey]

/-- More than one state output is unavailable: the registry's root cannot be read. -/
theorem state_ambiguous (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (first second : ObservedOutput) (rest : List ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete (first :: second :: rest)) :
    readNeutralKey h c t request observed = .unavailable .state .stateAmbiguous := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  simp_all [readNeutralKey]

/-- Extra assets, a stake credential, a non-root datum or any other failed state recognition
cannot supply a conclusion; the exact answer is a named unavailable state read. -/
theorem state_not_recognized (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete [output])
    (_unrecognised : recognizeReaderState release request.registry output = false) :
    readNeutralKey h c t request observed = .unavailable .state .stateNotRecognized := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  simp_all [readNeutralKey]

/-- A recognised state cannot turn a failed trie read into an absence. -/
theorem trie_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput) (reason : ReaderUnavailable)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete [output])
    (_recognised : recognizeReaderState release request.registry output = true)
    (_failure : observed.trie.unavailableReason = some reason) :
    readNeutralKey h c t request observed = .unavailable .trie reason := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  cases answer : observed.trie <;> simp_all [readNeutralKey, ReaderRead.unavailableReason]

/-- The recognised state does not authenticate trie content with another root. -/
theorem trie_root_mismatch (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput) (trie : Trie)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete [output])
    (_recognised : recognizeReaderState release request.registry output = true)
    (_trie : observed.trie = .complete trie)
    (_mismatch : output.datum ≠ .root (t trie)) :
    readNeutralKey h c t request observed = .unavailable .trie .trieRootMismatch := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  simp_all [readNeutralKey]

/-- The network answer has precedence over every later observation. -/
theorem wrong_network_first (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (served : Nat) (_network : observed.network = .complete served)
    (_different : served ≠ request.network) :
    readNeutralKey h c t request observed = .refused (.wrongNetwork request.network served) := by
  simp_all [readNeutralKey]

/-- An unpublished policy is refused before looking for the active token. -/
theorem unknown_state_policy (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (_network : observed.network = .complete request.network) (_release : observed.release = none) :
    readNeutralKey h c t request observed = .refused (.unknownStatePolicy request.registry.policy) := by
  simp_all [readNeutralKey]

/-- A release for another state policy cannot authorize a conclusion. -/
theorem foreign_state_policy (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (_network : observed.network = .complete request.network)
    (_release : observed.release = some release) (_foreign : request.registry.policy ≠ release.statePolicy) :
    readNeutralKey h c t request observed =
      .refused (.foreignStatePolicy request.registry.policy release.statePolicy) := by
  simp_all [readNeutralKey]

/-- Even a correctly named token at the state address is outside application custody. -/
theorem token_outside_custody (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [output])
    (_quantity : quantity output (activeAsset h c request.registry request.key) = 1)
    (_outside : output.credential ≠ release.applicationCredential ∨ output.credential = request.registry.policy) :
    readNeutralKey h c t request observed =
      .refused (.tokenOutsideApplicationCustody output.reference output.credential) := by
  rcases _outside with outside | atState
  · simp_all [readNeutralKey]
  · simp_all [readNeutralKey]

/-- More than one returned output is conflicting, regardless of datum or location. -/
theorem conflicting_outputs (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (outputs : List ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete outputs)
    (_multiple : 1 < outputs.length) :
    readNeutralKey h c t request observed = .refused .conflictingEvidence := by
  cases outputs with
  | nil => simp_all
  | cons first rest =>
    cases rest with
    | nil => simp_all
    | cons second rest => simp_all [readNeutralKey]

/-- A non-unit quantity never becomes evidence of a key's status. -/
theorem conflicting_quantity (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [output])
    (_quantity : quantity output (activeAsset h c request.registry request.key) ≠ 1) :
    readNeutralKey h c t request observed = .refused .conflictingEvidence := by
  simp_all [readNeutralKey]

/-- With no token, an active leaf is a conflict, not an absence. The same exact
answer covers the legacy known-absent leaf; only unknown and terminal conclude. -/
theorem known_nonterminal_leaf_without_token (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (release : PublishedRelease) (output : ObservedOutput) (trie : Trie) (leaf : State)
    (_network : observed.network = .complete request.network) (_release : observed.release = some release)
    (_policy : request.registry.policy = release.statePolicy) (_outputs : observed.activeOutputs = .complete [])
    (_opened : RegistryOpened h c release request observed)
    (_state : observed.state = .complete [output])
    (_recognised : recognizeReaderState release request.registry output = true)
    (_trie : observed.trie = .complete trie) (_root : output.datum = .root (t trie))
    (_leaf : trieGet trie request.key = .known leaf) (_notTerminal : leaf ≠ .terminal) :
    readNeutralKey h c t request observed = .refused .conflictingEvidence := by
  obtain ⟨locator, configuration, seed, locatorSeen, recognised, opening, opened, configurationSeen,
    configurationShape, sameTransaction⟩ := _opened
  cases leaf <;> simp_all [readNeutralKey]


/-- An active custody result needs no registry read: neither the locator, the configuration,
the state nor the trie is an input to it. -/
theorem holding_answer_ignores_registry_reads (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation)
    (locator configuration state : ReaderRead (List ObservedOutput)) (trie : ReaderRead Trie)
    (_holding : ∃ output, readNeutralKey h c t request observed = .active output) :
    readNeutralKey h c t request {observed with locator, configuration, state, trie} =
      readNeutralKey h c t request observed := by
  obtain ⟨output, active⟩ := _holding
  rw [active]
  apply (active_inversion h c t request {observed with locator, configuration, state, trie} output).mpr
  exact (active_inversion h c t request observed output).mp active

/-- The two readers share the same observations; only active custody is refined. -/
theorem application_refines_neutral (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation) :
    readKey h c t decode request observed =
      refineReaderAnswer h c decode request observed.release (readNeutralKey h c t request observed) := by
  rfl

/-- The application keeps the neutral refusal result exactly. -/
theorem application_keeps_refusal (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (reason : ReaderRefusal) (_neutral : readNeutralKey h c t request observed = .refused reason) :
    readKey h c t decode request observed = .refused reason := by
  simp [readKey, _neutral, refineReaderAnswer]

/-- The application keeps the neutral unavailable result exactly. -/
theorem application_keeps_unavailable (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (read : ReaderReadName) (reason : ReaderUnavailable) (_neutral : readNeutralKey h c t request observed = .unavailable read reason) :
    readKey h c t decode request observed = .unavailable read reason := by
  simp [readKey, _neutral, refineReaderAnswer]

/-- The application keeps the neutral terminal result exactly. -/
theorem application_keeps_terminal (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (state : ReaderState) (_neutral : readNeutralKey h c t request observed = .terminal state) :
    readKey h c t decode request observed = .terminal state := by
  simp [readKey, _neutral, refineReaderAnswer]

/-- The application keeps the neutral never registered result exactly. -/
theorem application_keeps_never_registered (h : Hash) (c : Codec) (t : TrieCommit)
    (decode : DecodeApplication) (request : ReaderRequest) (observed : ReaderObservation)
    (state : ReaderState) (_neutral : readNeutralKey h c t request observed = .neverRegistered state) :
    readKey h c t decode request observed = .neverRegistered state := by
  simp [readKey, _neutral, refineReaderAnswer]

end SingularApplicationHeld.NeutralReaderStatements
