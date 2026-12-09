# Data

ChainTransaction
- chainTransactionId :: TxId — equals the asked id and the hash of the body.
- chainTransactionCbor :: ByteString — the complete transaction bytes served.
- chainTransactionTx :: ConwayTx — those bytes decoded.
- chainTransactionValid :: Bool — the backend's script-validity flag.

ReadFailure gains
- MissingTransaction TxId — the provider does not know this id.

A body that hashes to another id or bytes that do not decode are refused by a
named failure (existing constructor or a new one, the commit owner's choice,
recorded in the receipt); never returned.
