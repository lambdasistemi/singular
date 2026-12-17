# Recorded preprod exchanges

Each file under `preprod/` is one recorded answer of the public preprod
Koios service: the request (call, method, path, query and body), the
status, headers and body of the answer, the time it was recorded, the
service's schema revision and the SHA-256 of the body.

They were recorded read-only from `https://preprod.koios.rest/api/v1` on
several days, so together they are not one snapshot of the chain. The
registry's and the applications' tests serve them over loopback to the
shipped provider (`Singular.Testing.FakeService`).

The program that recorded them was removed with the Koios client it
belonged to. They are kept as they are and cannot be recorded again with
this repository.

Twenty-four `tx_cbor` recordings were added on 17 December 2026, one request
each, read-only and without a token, by
`specs/880-lockness-provider/evidence/record_tx_cbor.py`: the transactions that
produced the outputs the recorded candidate address lists. They are the only
recordings this repository can make again; the script refuses an answer whose
transaction body hash differs from the id asked for.
