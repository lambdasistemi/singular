# Functions

Session field (Singular.Registry.LedgerProvider):

- transactions :: NonEmpty TxId -> m (Either HistoryFailure (NonEmpty TransactionLookup))
  Argument: the asked ids, in order, duplicates allowed. Result: one lookup per
  asked position in the asked order, or one named refusal for the whole read.
  Effect: one haskell-lockness transaction read under the acquired session.
