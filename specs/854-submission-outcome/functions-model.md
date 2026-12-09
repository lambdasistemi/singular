# Functions model for issue 854

Only changed signatures; names are indicative and the commit owner may choose others in Singular's vocabulary.

| Function | Change |
|---|---|
| `Singular.Provider.Koios.Client.submitTx :: Koios m -> SignedTx -> m (Either ClientFailure SubmitOutcome)` | unchanged signature; may now return the outcome "refused after an unanswered attempt" |
| `Singular.Registry.LedgerProvider` `submitTx` field | unchanged signature; may now return the uncertain result |
| the session's submission report | takes the submitted id and the result; an accepted result naming another id is reported as not known |
