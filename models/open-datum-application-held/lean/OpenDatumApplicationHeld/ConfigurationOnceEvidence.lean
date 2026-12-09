import OpenDatumApplicationHeld.RefundLifecycleStatements
import OpenDatumApplicationHeld.MoneyFixtures

/-! The application-held open-datum model beside the current one.
Certificates that the statement of one configuration record is not vacuous: the
creation of the model's fixtures is accepted and holds its antecedent, and the
same creation with a second record is refused. -/

set_option maxRecDepth 8192
set_option maxHeartbeats 4000000
namespace OpenDatumApplicationHeld.RefundLifecycle.Evidence
open Singular Lean SingularApplicationHeld OpenDatumApplicationHeld OpenDatumApplicationHeld.Fixtures
open OpenDatumApplicationHeld.Money.Fixtures

def twoRecords : ApplicationObservation :=
  let outputs := match createObservation.outputs with
    | [state, locator, record] => [state, locator, record, record]
    | other => other
  { createObservation with
    outputs := outputs
    actions := [.configurationCreate seed 2, .configurationCreate seed 3]
    assets := { createObservation.assets with
      outputs := outputs.map (fun output => ⟨output.assets⟩)
      mint := [(registryId, 1), (locatorAsset hash code registryId, 1),
        (configurationAsset hash code release registryId, 2)] } }

theorem configuration_created_once_antecedent :
    RefundApplication.applicationStep .none hash code decode release createObservation = true ∧
      ApplicationAction.configurationCreate seed 2 ∈ createObservation.actions :=
  ⟨by decide, List.Mem.head _⟩

theorem configuration_created_once_positive :
    configurationCreations hash code release registryId createObservation.actions = 1 ∧
      SingularApplicationHeld.Assets.mintQty createObservation.assets
        (configurationAsset hash code release registryId) = 1 := by
  decide

theorem configuration_created_once_mutant :
    RefundApplication.applicationStep .none hash code decode release twoRecords = false := by
  decide

/-- The same creation with its configuration record at another address than the application's
own policy hash, which is how the model's release names its address, is refused. -/
def elsewhereObservation : ApplicationObservation :=
  { createObservation with
    outputs := createObservation.outputs.map fun output =>
      if configurationRecord output then { output with credential := release.applicationPolicy + 1 } else output }

theorem creation_at_policy_address :
    release.applicationCredential = release.applicationPolicy ∧
    RefundApplication.applicationStep .none hash code decode release elsewhereObservation = false := by
  refine ⟨rfl, by decide⟩

/-- Certificates that the creation's state binding is not vacuous: the model's creation
is accepted with the state token under the parameter, and each of the binding decision
sites refuses when flipped. -/
theorem creation_binding_antecedent :
    RefundApplication.applicationStep .none hash code decode release createObservation = true ∧
      openedRegistry hash code release seed = registryId ∧
      SingularApplicationHeld.Assets.mintQty createObservation.assets registryId = 1 := by
  refine ⟨by decide, rfl, by decide⟩

theorem creation_binding_sites_refuse_when_flipped :
    RefundApplication.applicationStep (.flip .configurationSeed) hash code decode release createObservation = false ∧
    RefundApplication.applicationStep (.flip .configurationStateMint) hash code decode release createObservation = false ∧
    RefundApplication.applicationStep (.flip .configurationMint) hash code decode release createObservation = false ∧
    RefundApplication.applicationStep (.flip .configurationUnspendable) hash code decode release createObservation = false := by
  refine ⟨by decide, by decide, by decide, by decide⟩

end OpenDatumApplicationHeld.RefundLifecycle.Evidence
