# Data

ArchivedTransaction
- archivedId :: TxId — the asked id; the decoded transaction's id equals it.
- archivedCbor :: ByteString — the complete transaction bytes.
- archivedTx :: ConwayTx — those bytes decoded.
- archivedScriptValid :: Bool — the validity flag the bytes carry.

TransactionLookup — one per asked position
- HeldByArchive ArchivedTransaction
- NotHeldByArchive TxId — the provider's archive does not hold this id; never a
  proof that the transaction does not exist.

Refusals reuse HistoryFailure: read refusals (including the reader's wrong
entry count and wrong body, and a released session) as HistoryReadFailure;
undecodable bytes or a decoded id that differs from the asked id as
HistoryMaterialMismatch with the asked id.
