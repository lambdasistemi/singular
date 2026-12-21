# Functions model

Only new or changed signatures; names are the commit owner's to choose within these shapes.

- the producer ids of a run: `(transactions :: [ConwayTx]) -> [TxId]` — pure; the referenced ids not produced
  inside the run, deduplicated, in a deterministic order.
- `bundleOfRun`: gains `(producers :: [Producer])` and records them as `Just producers`.
- the producer read: `(session) -> (ids :: [TxId]) -> IO (Either <named failure> [Producer])` — through the session's
  `transactions` read; a `NotHeldByArchive` entry is the named failure with that id.
