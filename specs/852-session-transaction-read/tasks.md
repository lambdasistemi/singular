# Tasks for reading transactions by id

## Slice: session transaction read

- [x] transaction-read-contract: the session field and its two types in the provider interface, documented.
- [x] transaction-read-adapter: the lockness adapter answers through the reader's transaction read, decodes with the shared walk decoding, refuses malformed answers by name.
- [x] transaction-read-carriers: every wrapper and construction carries the field; the trace names it; session-sites census agrees.
- [x] transaction-read-unit-tests: held, not held, several ids with order and a duplicate, each malformed answer, released session.
- [x] transaction-read-devnet: the burned-token transaction read by id and an unknown id answered not held, in a hosted devnet lane.
- [x] transaction-read-docs: the chain-provider page names the read.
