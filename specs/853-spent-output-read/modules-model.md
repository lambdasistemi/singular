# Modules model

- `Singular.Registry.LedgerProvider` (local-services): owns the new read's type and result
  (data-model.md) and the new named read failure. Depends on nothing new.
- `Singular.Provider.Koios.Provider` / `Client` / `Wire` (lib): the Koios implementation; Wire owns
  decoding of any new Koios fields; Client owns any new endpoint call.
- `Singular.Registry.Private.Facade` (private-facade): serves whatever Koios endpoint and fields the
  implementation reads, from its ledger and block archive.
- `Singular.Registry.ChainedView`: answers from staged transactions first, as a pure function of the
  staged list and the chain's answer (same discipline as `chainedAnswer`).
- `Singular.Registry.ProviderTrace`: traces the new call.
- Test sessions (StubSession, RawChainFixture, SessionServicesSpec, ConfirmationProbe, and their
  open-datum copies) gain the field; the contract suite's adapters implement it.
No other module changes responsibility.
