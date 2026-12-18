# Modules

- Singular.Registry.LedgerProvider (singular-ledger-provider): owns the session
  contract. Gains the `transactions` field and the two types of data-model.md.
  No new dependency.
- Singular.Provider.Lockness (lockness-ledger-provider): implements the field
  over the haskell-lockness reader. Depends on the interface and the
  haskell-lockness main library only; no backend dependency.
- Singular.Provider.Lockness.Walk: its existing material decoding becomes shared
  with the new read (exported or moved within the package); behaviour of the
  token-path read unchanged.
- ProviderTrace, ChainedView, SessionEvidence (singular-ledger-provider): carry
  the field; the trace names it `transactions`.
- Test constructions (stubs, fixtures, probe, open-datum worlds): carry the
  field.
