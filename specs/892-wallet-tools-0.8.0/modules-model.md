# Modules model

- The staged-run end in `Singular.CLI.Session` owns assembling the bundle; it gains the responsibility of reading
  the producing transactions through the session it already holds (dependency: the session's `transactions` read in
  `Singular.Registry.LedgerProvider`; the `Producer` type of `Cardano.Wallet.Tools.Ledger.Bundle`).
- Selecting which transaction ids are producers is pure and belongs beside `bundleOfRun` (a sibling module if it
  grows beyond a function), depending only on the ledger transaction bodies.
- No new dependency direction: Singular depends on cardano-wallet-tools, never the reverse.
- See [data-model.md](data-model.md) and [functions-model.md](functions-model.md).
