import SingularApplicationHeld.History

/-! The reader classifies observations. It does not perform a transaction.
An empty complete asset answer and a missing answer are different evidence.
The trie library's proofs are assumed sound. -/
namespace SingularApplicationHeld
open Singular Lean

/-- A complete answer is distinguished from every unavailable observation. -/
inductive ReaderRead (α : Type) where
  | missing
  | failed (reason : String)
  | incomplete (reason : String)
  | complete (value : α)
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

inductive ReaderReadName where
  | network | activeOutputs | locator | configuration | state | trie
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

inductive ReaderUnavailable where
  | missing | failed (reason : String) | incomplete (reason : String)
  | locatorNotFound | locatorAmbiguous | locatorNotRecognized
  | configurationNotFound | configurationAmbiguous | configurationNotRecognized
  | stateNotFound | stateAmbiguous | stateNotRecognized | trieRootMismatch
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- The read's exact unavailable reason, without manufacturing an answer. -/
def ReaderRead.unavailableReason : ReaderRead α → Option ReaderUnavailable
  | .missing => some .missing
  | .failed reason => some (.failed reason)
  | .incomplete reason => some (.incomplete reason)
  | .complete _ => none

inductive ReaderRefusal where
  | wrongNetwork (requested served : Nat)
  | unknownStatePolicy (policy : Nat)
  | foreignStatePolicy (requested published : Nat)
  | locatorForeignApplication (named published : Nat)
  | locatorOpeningMismatch (registry : TokenId)
  | configurationOtherTransaction (locator configuration : Nat)
  | tokenOutsideApplicationCustody (reference : OutRef) (credential : Nat)
  | conflictingEvidence
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- Trie content belongs to the supplied state root, not to an unrelated leaf. -/
structure ReaderState where
  output : ObservedOutput
  trie : Trie
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

structure ReaderRequest where
  network : Nat
  registry : TokenId
  key : Key
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- Complete asset answers list every current output holding the asked token: the active
token of the request, the registry's locator, the application's configuration token and
the registry's state token. An active answer needs only the holding; an absence needs the
locator, the configuration, the state and the trie. -/
structure ReaderObservation where
  network : ReaderRead Nat
  release : Option PublishedRelease
  activeOutputs : ReaderRead (List ObservedOutput)
  locator : ReaderRead (List ObservedOutput)
  configuration : ReaderRead (List ObservedOutput)
  state : ReaderRead (List ObservedOutput)
  trie : ReaderRead Trie
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

inductive ReaderAnswer where
  | live (output : ObservedOutput)
  | pendingTermination (output : ObservedOutput)
  | terminal (state : ReaderState)
  | neverRegistered (state : ReaderState)
  | unavailable (read : ReaderReadName) (reason : ReaderUnavailable)
  | refused (reason : ReaderRefusal)
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

def ReaderAnswer.isAbsence : ReaderAnswer → Bool
  | .terminal _ | .neverRegistered _ => true
  | _ => false

/-- State recognition from the already known complete registry asset identity.
It requires the same credential, no stake credential, single asset, unit quantity and root
datum as recognizeState. No inversion of the state token name to a seed is needed. -/
def recognizeReaderState (release : PublishedRelease) (registry : TokenId)
    (output : ObservedOutput) : Bool :=
  output.credential == release.statePolicy && registry.policy == release.statePolicy &&
  output.assets == [(registry, 1)] &&
  (match output.datum with | .root _ => true | _ => false) &&
  output.stakingCredential == none

/-- The locator output of a registry: the state script's address, no stake credential,
only the locator token, and a locator datum. -/
def recognizeReaderLocator (h : Hash) (c : Codec) (release : PublishedRelease) (registry : TokenId)
    (output : ObservedOutput) : Bool :=
  output.credential == release.statePolicy && output.stakingCredential == none &&
  output.assets == [(locatorAsset h c registry, 1)] &&
  (match output.datum with | .locator _ _ => true | _ => false)

/-- The configuration output of a registry under the published application: the address that
is the application's own policy hash, no stake credential, only the configuration token, and a configuration datum. -/
def recognizeReaderConfiguration (h : Hash) (c : Codec) (release : PublishedRelease) (registry : TokenId)
    (output : ObservedOutput) : Bool :=
  output.credential == release.applicationPolicy && output.stakingCredential == none &&
  output.assets == [(configurationToken h c release.applicationPolicy registry, 1)] &&
  (match output.datum with | .configuration _ => true | _ => false)

/-- The opening a locator records: its seed and application. -/
def locatorOpening (output : ObservedOutput) : Option (OutRef × Nat) :=
  match output.datum with | .locator seed application => some (seed, application) | _ => none

/-- Singular's neutral conclusion, before application interpretation. -/
inductive NeutralReaderAnswer where
  | active (output : ObservedOutput)
  | terminal (state : ReaderState)
  | neverRegistered (state : ReaderState)
  | unavailable (read : ReaderReadName) (reason : ReaderUnavailable)
  | refused (reason : ReaderRefusal)
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

def NeutralReaderAnswer.isAbsence : NeutralReaderAnswer → Bool
  | .terminal _ | .neverRegistered _ => true
  | _ => false

/-- Application-neutral evidence classification. An active answer establishes genuine
unit-token custody from the holding alone; an absence needs the registry verified: the
locator's opening hashes to the state name under the published application, the
configuration comes from the locator's transaction, and the state holds the root. -/
def readNeutralKey (h : Hash) (c : Codec) (t : TrieCommit)
    (request : ReaderRequest) (observed : ReaderObservation) : NeutralReaderAnswer := Id.run do
  match observed.network with
    | .missing => return .unavailable .network .missing
    | .failed why => return .unavailable .network (.failed why)
    | .incomplete why => return .unavailable .network (.incomplete why)
    | .complete served =>
      if served != request.network then
        return .refused (.wrongNetwork request.network served)
      let some release := observed.release
        | return .refused (.unknownStatePolicy request.registry.policy)
      if request.registry.policy != release.statePolicy then
        return .refused (.foreignStatePolicy request.registry.policy release.statePolicy)
      match observed.activeOutputs with
        | .missing => return .unavailable .activeOutputs .missing
        | .failed why => return .unavailable .activeOutputs (.failed why)
        | .incomplete why => return .unavailable .activeOutputs (.incomplete why)
        | .complete outputs =>
          match outputs with
          | [output] =>
            if quantity output (activeAsset h c request.registry request.key) != 1 then
              return .refused .conflictingEvidence
            if output.credential != release.applicationCredential || output.credential == request.registry.policy then
              return .refused (.tokenOutsideApplicationCustody output.reference output.credential)
            return .active output
          | [] =>
            match observed.locator with
            | .missing => return .unavailable .locator .missing
            | .failed why => return .unavailable .locator (.failed why)
            | .incomplete why => return .unavailable .locator (.incomplete why)
            | .complete [] => return .unavailable .locator .locatorNotFound
            | .complete (_ :: _ :: _) => return .unavailable .locator .locatorAmbiguous
            | .complete [locator] =>
              if !recognizeReaderLocator h c release request.registry locator then
                return .unavailable .locator .locatorNotRecognized
              let some (seed, application) := locatorOpening locator
                | return .unavailable .locator .locatorNotRecognized
              if application != release.applicationPolicy then
                return .refused (.locatorForeignApplication application release.applicationPolicy)
              if stateAsset h c release seed application != request.registry then
                return .refused (.locatorOpeningMismatch request.registry)
              match observed.configuration with
              | .missing => return .unavailable .configuration .missing
              | .failed why => return .unavailable .configuration (.failed why)
              | .incomplete why => return .unavailable .configuration (.incomplete why)
              | .complete [] => return .unavailable .configuration .configurationNotFound
              | .complete (_ :: _ :: _) => return .unavailable .configuration .configurationAmbiguous
              | .complete [configuration] =>
                if !recognizeReaderConfiguration h c release request.registry configuration then
                  return .unavailable .configuration .configurationNotRecognized
                if configuration.reference.tx != locator.reference.tx then
                  return .refused (.configurationOtherTransaction locator.reference.tx configuration.reference.tx)
                match observed.state with
                | .missing => return .unavailable .state .missing
                | .failed why => return .unavailable .state (.failed why)
                | .incomplete why => return .unavailable .state (.incomplete why)
                | .complete [] => return .unavailable .state .stateNotFound
                | .complete (_ :: _ :: _) => return .unavailable .state .stateAmbiguous
                | .complete [output] =>
                  if !recognizeReaderState release request.registry output then
                    return .unavailable .state .stateNotRecognized
                  match observed.trie with
                  | .missing => return .unavailable .trie .missing
                  | .failed why => return .unavailable .trie (.failed why)
                  | .incomplete why => return .unavailable .trie (.incomplete why)
                  | .complete trie =>
                    if output.datum != .root (t trie) then
                      return .unavailable .trie .trieRootMismatch
                    let state : ReaderState := ⟨output, trie⟩
                    match trieGet trie request.key with
                    | .unknown => return .neverRegistered state
                    | .known .terminal => return .terminal state
                    | _ => return .refused .conflictingEvidence
          | _ => return .refused .conflictingEvidence

/-- The application interprets only an active custody result. Every neutral
refusal, unavailable read and state-backed conclusion is retained exactly. -/
def refineReaderAnswer (h : Hash) (c : Codec) (decode : DecodeApplication)
    (request : ReaderRequest) (published : Option PublishedRelease) :
    NeutralReaderAnswer → ReaderAnswer
  | .active output => Id.run do
    let some release := published
      | return .refused (.unknownStatePolicy request.registry.policy)
    if terminationShape .none h c release output request.registry request.key then
      return .pendingTermination output
    match decoded decode output with
    | some (.live control _) =>
      if control.registry == request.registry && control.key == request.key &&
          control.activeAsset == activeAsset h c request.registry request.key &&
          control.deposit ≤ output.lovelace then
        return .live output
      return .refused .conflictingEvidence
    | _ => return .refused .conflictingEvidence
  | .terminal state => .terminal state
  | .neverRegistered state => .neverRegistered state
  | .unavailable read reason => .unavailable read reason
  | .refused reason => .refused reason

/-- The application reader refines the neutral reader; it makes no further
provider observation and never reclassifies a neutral refusal as a conclusion. -/
def readKey (h : Hash) (c : Codec) (t : TrieCommit) (decode : DecodeApplication)
    (request : ReaderRequest) (observed : ReaderObservation) : ReaderAnswer :=
  refineReaderAnswer h c decode request observed.release (readNeutralKey h c t request observed)

/-- Provider observation correspondence, separate from the executable reader.
Successful answers are complete observations of the same reachable world.
No conclusion, leaf status or application-custody fact is assumed. -/
def ReaderEvidenceCorrespondence (h : Hash) (c : Codec) (world : CandidateWorld)
    (registry : PublicRegistry) (key : Key) (observed : ReaderObservation) : Prop :=
  (∀ outputs, observed.activeOutputs = .complete outputs →
    outputs = world.unspent.filter (fun output => quantity output (activeAsset h c registry.identity key) > 0)) ∧
  (∀ output, observed.state = .complete [output] → output = registry.state) ∧
  (∀ trie, observed.trie = .complete trie → trie = registry.trie) ∧
  (∀ outputs, observed.locator = .complete outputs →
    outputs = world.unspent.filter (fun output => quantity output (locatorAsset h c registry.identity) > 0)) ∧
  (∀ outputs, observed.configuration = .complete outputs →
    outputs = world.unspent.filter (fun output =>
      quantity output (configurationToken h c registry.application registry.identity) > 0))

/-- The registry's locator and configuration are verified for the published release: one
recognised locator whose opening, the seed and the published application, hashes to the
requested registry's name, and one recognised configuration created in the locator's
transaction. -/
def RegistryOpened (h : Hash) (c : Codec) (release : PublishedRelease) (request : ReaderRequest)
    (observed : ReaderObservation) : Prop :=
  ∃ locator configuration seed,
    observed.locator = .complete [locator] ∧
    recognizeReaderLocator h c release request.registry locator = true ∧
    locatorOpening locator = some (seed, release.applicationPolicy) ∧
    stateAsset h c release seed release.applicationPolicy = request.registry ∧
    observed.configuration = .complete [configuration] ∧
    recognizeReaderConfiguration h c release request.registry configuration = true ∧
    configuration.reference.tx = locator.reference.tx

end SingularApplicationHeld
