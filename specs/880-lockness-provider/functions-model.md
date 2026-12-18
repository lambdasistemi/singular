# Functions model

Issue: https://github.com/lambdasistemi/singular/issues/880

Only new or changed signatures. Names are binding; argument names are explicit.

## Adapter package

- `locknessLedgerProvider :: (configured :: Network) -> (loadSource :: IO (Either ReadFailure TimeSource)) -> (provider :: Lockness.Seam.Provider.Provider) -> (submitter :: Lockness.Submit.Submitter) -> LedgerProvider NoWitness IO`
  — every acquisition and read through `provider`, every submission through `submitter`; a request for another network
  than `configured` is refused before anything is asked; `loadSource` is the pinned network time each session reads.
- `locknessLedgerProviderObserved :: (observe :: SessionId -> Operation -> IO ()) -> (configured :: Network) -> (loadSource :: IO (Either ReadFailure TimeSource)) -> (provider :: Provider) -> (submitter :: Submitter) -> LedgerProvider NoWitness IO`
  — the same, with every operation asked of `provider` reported as it ends, under the identity of the session that
  asked it (the measured read work).
- `tokenPath :: (provider :: Provider) -> (network :: Network) -> (asset :: Asset) -> (checkpoints :: [TxIn]) -> IO (Either HistoryFailure TokenPath)`
  — the unique-token walk from the live output, each step's outputs resolved; exported for the replay comparison and its
  tests.

## Construction

- `withLocknessKoios :: (settings :: ProviderSettings) -> (use :: LedgerProvider NoWitness IO -> IO a) -> IO (Either Text a)`
  — builds the haskell-lockness Koios provider and submitter from the settings; the only Koios entry point. It lives in
  `Singular.Registry.LocknessKoios` in the sublibrary `singular-registry:koios-http`.
- `withLocknessKoiosObserved :: (report :: ServiceEvent -> IO ()) -> (settings :: ProviderSettings) -> (use :: LedgerProvider NoWitness IO -> IO a) -> IO (Either Text a)`
  — the same, with every session's opening, network time, operations and closing reported.

## Session (changed field)

- `tokenPath :: (asset :: Asset) -> (checkpoints :: [TxIn]) -> m (Either HistoryFailure TokenPath)` replaces
  `history :: Asset -> HistoryRange -> m (Either HistoryFailure (HistoryStream m))`.

## Replay

- `publicHistory :: Session w m -> RegistryIdentity -> m (Either TrieFailure (Map TxIn (TxOut ConwayEra), [ConwayTx]))`
  keeps its signature; it reads through `tokenPath` with no checkpoints.
