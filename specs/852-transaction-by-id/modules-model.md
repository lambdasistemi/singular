# Modules

- Singular.Registry.LedgerProvider (local-services): owns the session contract.
  Gains the `transaction` read, the `ChainTransaction` record (data-model.md)
  and the `MissingTransaction` refusal. No new dependency.
- Singular.Provider.Koios.Provider: implements the read over the existing
  Koios client transaction-bytes call; depends on the client, never the
  reverse.
- Singular.Registry.Private.Facade: implements the read from the facade's own
  chain record.
- Singular.Registry.ProviderTrace: wraps the read under the name `transaction`.
- Test implementers (raw-chain fixture, stub sessions, confirmation probe, e2e
  replay spec): carry the field; the raw-chain fixture answers it.
