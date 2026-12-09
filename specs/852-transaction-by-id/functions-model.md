# Functions

Session field (Singular.Registry.LedgerProvider):

- transaction :: TxId -> m (Either ReadFailure (Evidenced w ChainTransaction))
  Argument: the exact transaction id. Effect: one provider read under the
  acquired session.
