# Functions model

| function | change |
|---|---|
| `LedgerProvider.submitTx :: Network -> SignedTx -> m <submission>` | result carries the data model's Submission |
| `Koios.Client.submitTx :: Koios m -> SignedTx -> m (Either ClientFailure <client submission>)` | carries requests sent, unanswered, returned id and redirect |
| `Koios.Http` transport exchange | `exchangeAttempts` counts requests sent; slice 2: submission request built with no redirect following |

No other public signature changes. Names are the commit owner's to choose.
