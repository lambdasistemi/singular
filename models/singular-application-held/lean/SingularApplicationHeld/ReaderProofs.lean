import SingularApplicationHeld.Reader
import SingularApplicationHeld.HistoryClaims

/-! Proof helpers for the reader statements: the neutral inversions, then the application
refinement of each neutral answer, so that no proof splits both at once. -/
set_option maxHeartbeats 2000000
set_option maxRecDepth 8192
namespace SingularApplicationHeld.Proofs
open Singular SingularApplicationHeld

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

/-- Proof helper: the neutral active answer. -/
theorem neutral_active (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation) (output : ObservedOutput) :
    readNeutralKey h c t request observed = .active output ↔
    ∃ release,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [output] ∧
      quantity output (activeAsset h c request.registry request.key) = 1 ∧
      output.credential = release.applicationCredential ∧ output.credential ≠ request.registry.policy := by
  constructor
  · intro answer
    simp only [readNeutralKey, bind, pure, Id.run] at answer
    repeat' (split at answer)
    all_goals (try (simp at answer; done))
    all_goals (have hs := NeutralReaderAnswer.active.inj answer
               subst hs
               simp_all)
    all_goals (try (intro same; simp_all))
  · rintro ⟨release, network, published, policy, outputs, one, custody, notState⟩
    have distinct : release.applicationCredential ≠ release.statePolicy := by simpa [custody, policy] using notState
    simp [readNeutralKey, network, published, policy, outputs, one, custody, distinct]

/-- Proof helper: the neutral terminal answer. -/
theorem neutral_terminal (h : Hash) (c : Codec) (t : TrieCommit)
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
  constructor
  · intro answer
    simp only [readNeutralKey, bind, pure, Id.run] at answer
    repeat' (split at answer)
    all_goals (try (simp at answer; done))
    all_goals (have hs := NeutralReaderAnswer.terminal.inj answer
               subst hs
               simp_all [RegistryOpened])
  · rintro ⟨release, network, published, policy, outputs, ⟨locator, configuration, seed, locatorSeen, locatorShape,
      opening, opened, configurationSeen, configurationShape, sameTransaction⟩, seen, trie, recognised, root, leaf⟩
    simp [readNeutralKey, network, published, policy, outputs, locatorSeen, locatorShape,
      opening, opened, configurationSeen, configurationShape, sameTransaction, seen, trie, recognised, root, leaf]

/-- Proof helper: the neutral never registered answer. -/
theorem neutral_never_registered (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation) (state : ReaderState) :
    readNeutralKey h c t request observed = .neverRegistered state ↔
    ∃ release,
      observed.network = .complete request.network ∧ observed.release = some release ∧
      request.registry.policy = release.statePolicy ∧ observed.activeOutputs = .complete [] ∧
      RegistryOpened h c release request observed ∧
      observed.state = .complete [state.output] ∧ observed.trie = .complete state.trie ∧
      recognizeReaderState release request.registry state.output = true ∧
      state.output.datum = .root (t state.trie) ∧
      trieGet state.trie request.key = .unknown := by
  constructor
  · intro answer
    simp only [readNeutralKey, bind, pure, Id.run] at answer
    repeat' (split at answer)
    all_goals (try (simp at answer; done))
    all_goals (have hs := NeutralReaderAnswer.neverRegistered.inj answer
               subst hs
               simp_all [RegistryOpened])
  · rintro ⟨release, network, published, policy, outputs, ⟨locator, configuration, seed, locatorSeen, locatorShape,
      opening, opened, configurationSeen, configurationShape, sameTransaction⟩, seen, trie, recognised, root, leaf⟩
    simp [readNeutralKey, network, published, policy, outputs, locatorSeen, locatorShape,
      opening, opened, configurationSeen, configurationShape, sameTransaction, seen, trie, recognised, root, leaf]

/-- Proof helper: refinement keeps a terminal answer and creates none. -/
theorem refine_terminal (h : Hash) (c : Codec) (decode : DecodeApplication) (request : ReaderRequest)
    (published : Option PublishedRelease) (a : NeutralReaderAnswer) (state : ReaderState) :
    refineReaderAnswer h c decode request published a = .terminal state ↔ a = .terminal state := by
  cases a with
  | active output =>
    simp only [refineReaderAnswer, bind, pure, Id.run]
    constructor
    · intro answer
      repeat' (split at answer)
      all_goals (simp at answer)
    · intro eq; cases eq
  | _ => simp [refineReaderAnswer]

/-- Proof helper: refinement keeps a never registered answer and creates none. -/
theorem refine_never_registered (h : Hash) (c : Codec) (decode : DecodeApplication) (request : ReaderRequest)
    (published : Option PublishedRelease) (a : NeutralReaderAnswer) (state : ReaderState) :
    refineReaderAnswer h c decode request published a = .neverRegistered state ↔ a = .neverRegistered state := by
  cases a with
  | active output =>
    simp only [refineReaderAnswer, bind, pure, Id.run]
    constructor
    · intro answer
      repeat' (split at answer)
      all_goals (simp at answer)
    · intro eq; cases eq
  | _ => simp [refineReaderAnswer]

/-- Proof helper: a live answer is a neutral active answer with a decoded live control. -/
theorem refine_live (h : Hash) (c : Codec) (decode : DecodeApplication) (request : ReaderRequest)
    (published : Option PublishedRelease) (a : NeutralReaderAnswer) (output : ObservedOutput) :
    refineReaderAnswer h c decode request published a = .live output ↔
    a = .active output ∧ ∃ release control payload, published = some release ∧
      terminationShape .none h c release output request.registry request.key = false ∧
      decoded decode output = some (.live control payload) ∧
      control.registry = request.registry ∧ control.key = request.key ∧
      control.activeAsset = activeAsset h c request.registry request.key ∧
      control.deposit ≤ output.lovelace := by
  cases a with
  | active o =>
    simp only [refineReaderAnswer, bind, pure, Id.run]
    constructor
    · intro answer
      repeat' (split at answer)
      all_goals (try (simp at answer; done))
      all_goals (have hs := ReaderAnswer.live.inj answer
                 subst hs
                 simp_all [and_assoc])
    · rintro ⟨eq, release, control, payload, published, pending, decoding, registry, key, asset, deposit⟩
      cases eq
      simp [published, pending, decoding, registry, key, asset, deposit]
  | _ => simp [refineReaderAnswer]

/-- Proof helper: a pending answer is a neutral active answer that is a termination request. -/
theorem refine_pending (h : Hash) (c : Codec) (decode : DecodeApplication) (request : ReaderRequest)
    (published : Option PublishedRelease) (a : NeutralReaderAnswer) (output : ObservedOutput) :
    refineReaderAnswer h c decode request published a = .pendingTermination output ↔
    a = .active output ∧ ∃ release, published = some release ∧
      terminationShape .none h c release output request.registry request.key = true := by
  cases a with
  | active o =>
    simp only [refineReaderAnswer, bind, pure, Id.run]
    constructor
    · intro answer
      repeat' (split at answer)
      all_goals (try (simp at answer; done))
      all_goals (have hs := ReaderAnswer.pendingTermination.inj answer
                 subst hs
                 simp_all)
    · rintro ⟨eq, release, published, pending⟩
      cases eq
      simp [published, pending]
  | _ => simp [refineReaderAnswer]

end SingularApplicationHeld.Proofs
