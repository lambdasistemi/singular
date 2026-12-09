import SingularApplicationHeld.Assets

/-! The application-held Singular model beside the current one, to be removed
with it in #743. The state script is generic: its hash is a release constant. The state
token's name is the hash of the seed and the application (`State { seed, application }`),
so a registry's identity commits to its application, and a locator token under the same
script records the opening. The application as a state datum field was considered and not
chosen: every fold would carry it and active tokens would not commit to it. -/

namespace SingularApplicationHeld
open Singular Lean

/-- Published identities stay distinct. `statePolicy` is the constant hash of
the one generic state script, the same for every registry and application.
`applicationPolicy` and `applicationCredential` are the identities of one
application, derived off chain by applying the application program to the state
script hash (`releaseFrom`). Readers and the application use them directly; the
state script reads the application its own datum names. -/
structure PublishedRelease where
  applicationPolicy : Nat
  applicationCredential : Nat
  stateProgram : Nat
  statePolicy : Nat
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- Abstract application of a parameterised program to its one parameter,
interpreted like `Hash` and `Codec`: nothing is assumed about it, and no
decision site calls it. It is used only to derive published identities. -/
abbrev ApplyProgram := Nat → Nat → Nat

/-- The unapplied programs of an application: its minting and spending scripts. -/
structure ApplicationPrograms where
  mint : Nat
  spend : Nat
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- The application is parameterised by the state script hash alone; the state
script is a release constant that takes no parameter. -/
def releaseFrom (apply : ApplyProgram) (stateProgram statePolicy : Nat)
    (programs : ApplicationPrograms) : PublishedRelease :=
  ⟨apply programs.mint statePolicy, apply programs.spend statePolicy, stateProgram, statePolicy⟩

/-- Inside the state script the application is the one the redeemer opens against the
spent state token's name, never a published constant. -/
def withApplication (release : PublishedRelease) (application : Nat) : PublishedRelease :=
  { release with applicationPolicy := application }

/-- Abstract full address; the staking reference is an identity, not chain bytes. -/
structure Address where
  paymentCredential : Nat
  stakingCredential : Option Nat
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

instance : LawfulBEq Address where
  eq_of_beq := by intro a b same; cases a; cases b; simp_all [reduceBEq]
  rfl := by intro a; cases a; simp [reduceBEq]

/-- complete operation/role preimages. -/
inductive Preimage where
  | state (seed : OutRef) (application : Nat)
  | active (registry : TokenId) (key : Key)
  | applicationConfiguration (registry : TokenId)
  | registrationApproval (registry : TokenId) (key : Key)
      (holdingAddress : Address) (initialDatum : Nat) (deposit : Nat)
  | terminationApproval (registry : TokenId) (key : Key)
  | locator (registry : TokenId)
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- no chain byte codec is selected. -/
abbrev Codec := Preimage → List Nat
/-- no cryptographic implementation is selected. -/
abbrev Hash := List Nat → Nat
/-- the root interpretation is explicit. -/
abbrev TrieCommit := Trie → Nat
/-- separate finite serialization premise. -/
def FiniteEncoding (code : Codec) (domain : List Preimage) : Prop :=
  ∀ a ∈ domain, ∀ b ∈ domain, code a = code b → a = b
/-- separate finite collision premise. -/
def FiniteCollisionFree (hash : Hash) (code : Codec) (domain : List Preimage) : Prop :=
  ∀ a ∈ domain, ∀ b ∈ domain, hash (code a) = hash (code b) → code a = code b

/-- The state identity binds the public seed and the application it is opened with. -/
def stateAsset (hash : Hash) (code : Codec) (release : PublishedRelease)
    (seed : OutRef) (application : Nat) : TokenId :=
  ⟨release.statePolicy, hash (code (.state seed application))⟩
/-- The locator is named from the complete registry identity, under the same script. -/
def locatorAsset (hash : Hash) (code : Codec) (registry : TokenId) : TokenId :=
  ⟨registry.policy, hash (code (.locator registry))⟩
/-- The application's configuration token for one registry, under the application's policy. -/
def configurationToken (hash : Hash) (code : Codec) (application : Nat) (registry : TokenId) : TokenId :=
  ⟨application, hash (code (.applicationConfiguration registry))⟩
/-- A policy identity fits the 28 bytes of a script hash. The model's identities are
numbers, so the predicate is the numeric bound: the byte length itself is an encoding
fact the model abstracts. -/
def wellFormedPolicy (policy : Nat) : Bool := decide (policy < 2 ^ 224)
/-- complete registry and active role. -/
def activeAsset (hash : Hash) (code : Codec) (registry : TokenId) (key : Key) : TokenId :=
  ⟨registry.policy, hash (code (.active registry key))⟩
/-- exact approved registration payload. -/
def registrationApproval (hash : Hash) (code : Codec) (release : PublishedRelease)
    (registry : TokenId) (key : Key) (address : Address) (datum deposit : Nat) : TokenId :=
  ⟨release.applicationPolicy, hash (code (.registrationApproval registry key address datum deposit))⟩
/-- exact approved termination identity. -/
def terminationApproval (hash : Hash) (code : Codec) (release : PublishedRelease)
    (registry : TokenId) (key : Key) : TokenId :=
  ⟨release.applicationPolicy, hash (code (.terminationApproval registry key))⟩
/-- immutable per-registry parameters. -/
structure ApplicationParameters where
  registrationCost : Nat
  minimumTip : Nat
  processTime : Nat
  retractTime : Nat
  bookingWidth : Nat
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- same-output datum category observation. -/
inductive OutputDatum where
  | root (commitment : Nat)
  | locator (seed : OutRef) (application : Nat)
  | application (data : Nat)
  | configuration (parameters : ApplicationParameters)
  | empty
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- quantities/datums belong to this output. -/
structure ObservedOutput where
  reference : OutRef
  credential : Nat
  lovelace : Nat
  datum : OutputDatum
  assets : List (TokenId × Nat)
  stakingCredential : Option Nat := none
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- The approval commits both observed address components. Custody checks use `credential`. -/
@[simp] def ObservedOutput.address (output : ObservedOutput) : Address :=
  ⟨output.credential, output.stakingCredential⟩

/-- complete positive-quantity census. -/
def quantity (output : ObservedOutput) (asset : TokenId) : Nat :=
  ((output.assets.filter fun entry => entry.1 == asset).map (·.2)).sum
/-- The registry's seed and application are the locator's public record, not a hash
inversion; the state datum holds the root only. -/
structure PublicRegistry where
  identity : TokenId
  seed : OutRef
  application : Nat
  state : ObservedOutput
  trie : Trie
  deriving Repr, BEq, DecidableEq, ToJson, FromJson

/-- one action and its physical input reference. -/
inductive Change where
  | register (requestReference : OutRef) (key : Key) (holdingIndex : Nat) (approvedDeposit : Nat)
  | terminate (requestReference : OutRef) (key : Key)
  deriving Repr, BEq, DecidableEq, ToJson, FromJson
/-- action provenance is explicit. -/
def Change.reference : Change → OutRef
  | .register ref _ _ _ | .terminate ref _ => ref
/-- logical keys are not hashed asset names. -/
def Change.key : Change → Key
  | .register _ key _ _ | .terminate _ key => key

/-- no ledger evaluator or UTxO updater. -/
structure FoldObservation where
  before : PublicRegistry
  after : PublicRegistry
  assets : SingularApplicationHeld.Assets.TxView
  spentOutputs : List ObservedOutput
  outputs : List ObservedOutput
  changes : List Change
  signers : List Nat
  interval : Interval
  fee : Nat
  donation : Nat
  deriving BEq, DecidableEq, ToJson, FromJson

/-- atomic production decision sites. -/
inductive Guard where
  | stateCredential | statePolicy | stateName | stateQuantity | stateDatum | stateBare | stateEnterprise
  | genesisSeed | genesisInvocation | genesisApplicationFormed | genesisApplicationDistinct
  | genesisMint | genesisOutput | genesisEmpty | genesisLocatorOutput | genesisLocatorDatum
  | genesisConfiguration
  | changeReference | changeApprovalShape | changeApproval | changeApprovalBurn | changeLeaf
  | registrationPlacement | registrationMint | registrationDeposit
  | terminationHeld | terminationBurn
  | foldIdentity | foldBefore | foldSpendsOnlyState | foldNonempty | foldDistinct
  | foldPairing | foldTrie | foldContinuation | foldAddress | foldValue
  | foldWholePolicy | foldNoNewConsumed
  deriving Repr, BEq, DecidableEq, ToJson, FromJson
/-- a selector changes one decision site. -/
inductive Mutation where
  | none | flip (guard : Guard)
  deriving Repr, BEq, DecidableEq, ToJson, FromJson
/-- isolated selector interpretation. -/
def applyGuard (mutation : Mutation) (site : Guard) (condition : Bool) : Bool :=
  if mutation == .flip site then !condition else condition

/-- ADA plus exactly the one state asset. -/
def bareState (output : ObservedOutput) (asset : TokenId) : Bool :=
  quantity output asset == 1 && output.assets.all (fun entry => entry.1 == asset)

/-- genuine active assets cannot pass by policy alone. -/
def recognizeState (mutation : Mutation) (hash : Hash) (code : Codec)
    (release : PublishedRelease) (seed : OutRef) (application : Nat) (output : ObservedOutput) : Bool :=
  let asset := stateAsset hash code release seed application
  let entry := output.assets.head?.getD (asset, 0)
  applyGuard mutation .stateCredential (output.credential == release.statePolicy) &&
  applyGuard mutation .statePolicy (entry.1.policy == asset.policy) &&
  applyGuard mutation .stateName (entry.1.name == asset.name) &&
  applyGuard mutation .stateQuantity (entry.2 == 1) &&
  applyGuard mutation .stateDatum (match output.datum with | .root _ => true | _ => false) &&
  applyGuard mutation .stateBare (output.assets.length == 1) &&
  applyGuard mutation .stateEnterprise (output.stakingCredential == none)

/-- compare signed sums over complete own-policy support. -/
def policyDelta (tx : SingularApplicationHeld.Assets.TxView) (policy : Nat) (expected : List (TokenId × Int)) : Bool :=
  let support := (tx.mint ++ expected).map (·.1)
  support.all fun asset => asset.policy != policy ||
    SingularApplicationHeld.Assets.mintQty tx asset == ((expected.filter fun entry => entry.1 == asset).map (·.2)).sum

/-- The locator output holds only its token, at the state script, with no stake credential. -/
def locatorShape (release : PublishedRelease) (locator : TokenId) (output : ObservedOutput) : Bool :=
  output.credential == release.statePolicy && output.stakingCredential == none && bareState output locator

/-- A registry comes only from a once-spent seed and an application it is opened with: the
whole state-script mint is the state token and the locator, each alone in its own output, and
the application's configuration token for this registry is minted once. -/
def genesis (mutation : Mutation) (hash : Hash) (code : Codec) (commit : TrieCommit)
    (release : PublishedRelease) (seed : OutRef) (application : Nat)
    (tx : SingularApplicationHeld.Assets.TxView) (outputs : List ObservedOutput) : Bool :=
  let asset := stateAsset hash code release seed application
  let locator := locatorAsset hash code asset
  let configuration := configurationToken hash code application asset
  let candidates := outputs.filter fun output => quantity output asset > 0
  let locators := outputs.filter fun output => quantity output locator > 0
  applyGuard mutation .genesisSeed (tx.spent.count seed == 1) &&
  applyGuard mutation .genesisInvocation (tx.invoked.contains release.statePolicy) &&
  applyGuard mutation .genesisApplicationFormed (wellFormedPolicy application) &&
  applyGuard mutation .genesisApplicationDistinct (application != release.statePolicy) &&
  applyGuard mutation .genesisMint (policyDelta tx release.statePolicy [(asset, 1), (locator, 1)]) &&
  applyGuard mutation .genesisOutput (candidates.length == 1 && candidates.all (fun output =>
    recognizeState .none hash code release seed application output)) &&
  applyGuard mutation .genesisEmpty (candidates.all fun output => output.datum == .root (commit [])) &&
  applyGuard mutation .genesisLocatorOutput (locators.length == 1 && locators.all (locatorShape release locator)) &&
  applyGuard mutation .genesisLocatorDatum (locators.all fun output => output.datum == .locator seed application) &&
  applyGuard mutation .genesisConfiguration (SingularApplicationHeld.Assets.mintQty tx configuration == 1)

/-- read the actual committed holding output. -/
def holdingAt (observation : FoldObservation) (index : Nat) : Option ObservedOutput :=
  observation.outputs[index]?
/-- registration payload comes from its proposed actual output. -/
def approvalFor (hash : Hash) (code : Codec) (release : PublishedRelease)
    (observation : FoldObservation) (change : Change) : Option TokenId := do
  match change with
  | .register _ key index deposit =>
    let output ← holdingAt observation index
    let .application datum := output.datum | none
    return registrationApproval hash code release observation.before.identity key output.address datum deposit
  | .terminate _ key =>
    return terminationApproval hash code release observation.before.identity key

/-- actual whole-policy delta derived from operations. -/
def expectedDelta (hash : Hash) (code : Codec) (observation : FoldObservation) : List (TokenId × Int) :=
  observation.changes.map fun change =>
    (activeAsset hash code observation.before.identity change.key,
      match change with | .register .. => 1 | .terminate .. => -1)

/-- each registration has its own carrier. -/
def separateHolding (observation : FoldObservation) (reference : OutRef) (index : Nat) : Bool :=
  observation.changes.all fun action => match action with
    | .register other _ otherIndex _ => other == reference || otherIndex != index
    | .terminate .. => true
/-- the carrier contains one new token in total. -/
def oneNewToken (hash : Hash) (code : Codec) (observation : FoldObservation)
    (output : ObservedOutput) : Bool :=
  ((observation.changes.filterMap fun action => match action with
    | .register _ key _ _ => some (activeAsset hash code observation.before.identity key)
    | .terminate .. => none).map (quantity output)).sum == 1

/-- one exact approval/input, trie step and active movement. -/
def change (mutation : Mutation) (hash : Hash) (code : Codec) (release : PublishedRelease)
    (trie : Trie) (action : Change) (observation : FoldObservation) : Except String Trie := do
  let some input := observation.spentOutputs.find? (fun output => output.reference == action.reference)
    | throw "missing-request-input"
  let some approval := approvalFor hash code release observation action | throw "missing-approval-preimage"
  let active := activeAsset hash code observation.before.identity action.key
  unless applyGuard mutation .changeReference
      (observation.assets.spent.count action.reference == 1 &&
       (observation.spentOutputs.filter fun output => output.reference == action.reference).length == 1)
    do throw "request-reference"
  let supplied := input.assets.filter fun entry => entry.1.policy == release.applicationPolicy && entry.2 > 0
  let actual := supplied.head?.getD (approval, 0)
  unless applyGuard mutation .changeApprovalShape (supplied.length == 1 && actual.2 == 1)
    do throw "approval-shape"
  unless applyGuard mutation .changeApproval (actual.1 == approval) do throw "operation-approval"
  unless applyGuard mutation .changeApprovalBurn (SingularApplicationHeld.Assets.mintQty observation.assets actual.1 == -1)
    do throw "approval-burn"
  match action with
  | .register _ key index deposit =>
    unless applyGuard mutation .changeLeaf (trieGet trie key == .unknown) do throw "key-not-unknown"
    let some output := holdingAt observation index | throw "missing-new-holding"
    unless applyGuard mutation .registrationPlacement
        (quantity output active == 1 &&
         (observation.outputs.map fun output => quantity output active).sum == 1 &&
         separateHolding observation action.reference index && oneNewToken hash code observation output)
      do throw "active-placement"
    unless applyGuard mutation .registrationMint (SingularApplicationHeld.Assets.mintQty observation.assets active == 1)
      do throw "active-mint"
    unless applyGuard mutation .registrationDeposit (deposit ≤ output.lovelace)
      do throw "holding-deposit-short"
    return trieSet trie key (.known .active)
  | .terminate _ key =>
    unless applyGuard mutation .changeLeaf (trieGet trie key == .known .active) do throw "key-not-active"
    unless applyGuard mutation .terminationHeld (quantity input active == 1) do throw "held-active"
    unless applyGuard mutation .terminationBurn (SingularApplicationHeld.Assets.mintQty observation.assets active == -1)
      do throw "active-burn"
    return trieSet trie key (.known .terminal)

/-- all supplied operations execute in order. -/
def changeBatch (mutation : Mutation) (hash : Hash) (code : Codec) (release : PublishedRelease)
    (observation : FoldObservation) : Except String Trie :=
  observation.changes.foldlM (fun trie action => change mutation hash code release trie action observation)
    observation.before.trie

/-- every input carrying an application asset pairs once. -/
def exactPairing (release : PublishedRelease) (observation : FoldObservation) : Bool :=
  let refs := observation.changes.map Change.reference
  let approvals := observation.spentOutputs.filter fun output =>
    output.assets.any fun entry => entry.1.policy == release.applicationPolicy && entry.2 > 0
  refs.length == approvals.length && approvals.all (fun output => refs.contains output.reference)

/-- the complete state-policy support is checked. -/
def wholePolicyDelta (hash : Hash) (code : Codec) (observation : FoldObservation) : Bool :=
  policyDelta observation.assets observation.before.identity.policy (expectedDelta hash code observation)

/-- routes no request money; committed holding deposit and state integrity stay checked. -/
def fold (mutation : Mutation) (hash : Hash) (code : Codec) (commit : TrieCommit)
    (published : PublishedRelease) (observation : FoldObservation) : Bool :=
  let before := observation.before
  let after := observation.after
  let release := withApplication published before.application
  let result := changeBatch mutation hash code release observation
  let newHoldings := observation.changes.filterMap fun action => match action with
    | .register _ _ index _ => holdingAt observation index
    | .terminate .. => none
  applyGuard mutation .foldIdentity
    (before.identity == stateAsset hash code release before.seed before.application &&
      after.identity == before.identity && after.seed == before.seed &&
      after.application == before.application) &&
  applyGuard mutation .foldBefore
    (recognizeState .none hash code release before.seed before.application before.state &&
     before.state.datum == .root (commit before.trie) &&
     observation.assets.spent.count before.state.reference == 1 &&
     observation.spentOutputs.contains before.state) &&
  applyGuard mutation .foldSpendsOnlyState
    (observation.spentOutputs.all fun input => input.credential != published.statePolicy || input == before.state) &&
  applyGuard mutation .foldNonempty (!observation.changes.isEmpty) &&
  applyGuard mutation .foldDistinct (decide (observation.changes.map Change.reference).Nodup) &&
  applyGuard mutation .foldPairing (exactPairing release observation) &&
  applyGuard mutation .foldTrie ((match result with | .ok trie => trie == after.trie | .error _ => false) &&
      after.state.datum == .root (commit after.trie)) &&
  applyGuard mutation .foldContinuation
    ((observation.outputs.filter fun output => quantity output before.identity > 0) == [after.state] &&
     bareState after.state before.identity) &&
  applyGuard mutation .foldAddress (after.state.address == before.state.address) &&
  applyGuard mutation .foldValue (before.state.lovelace ≤ after.state.lovelace) &&
  applyGuard mutation .foldWholePolicy (wholePolicyDelta hash code observation) &&
  applyGuard mutation .foldNoNewConsumed
    (newHoldings.all fun output => !observation.assets.spent.contains output.reference)

end SingularApplicationHeld
