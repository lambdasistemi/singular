# The Koios client

A provider author building the Koios instance of the ledger provider wants
one Koios client that the recorded answers in continuous integration and
the live public service both go through, so that a test that passes on a
recording says something about the live service. A user on a busy public
endpoint wants every command to finish or to stop with a named reason,
never to continue on half an answer presented as a whole one. This page
shows how the client is put together, what each call returns, how pages
are read, why a call stops, and what the recorded evidence does and does
not establish.

## The story this serves

As a provider author, I import a Koios client that knows nothing of
registries or of the ledger-provider interface, and I choose its transport:
recorded answers for the test suite, or the live HTTP service. Both hand
the client the same raw answers — status, headers and body — so the same
code pages and decodes both, and a fixture and a live answer cannot be
read two different ways.

As a user with a Koios account, I give the client my bearer token in a
file. After surrounding white space is stripped, it must contain at least
32 ASCII characters: letters, digits and `-._~+/`, with optional `=`
padding at the end, and at least one character outside `0123456789abcdefABCDEF`.
An all-hexadecimal token could occur in a fixture's SHA-256 metadata even
after its echoed copies were removed, so it is refused too.
A short or empty token, a substring of the redaction
marker `<token>`, or a token containing other characters is refused as
`TokenFileInvalid` before any request, including the recorder's schema
request. The refusal explains the restriction without printing the token.
For an accepted token, the client replaces echoed copies in returned
answers, failures and recorded fixtures; the command line names only its
file, and the failure text printed to logs carries no echoed credential.

As a user on a busy endpoint, I see a call either answer or stop with one
named reason: unreachable, timed out, rate limited, server failing,
refused by the server, an incomplete page, an unknown fact, or an answer
that does not decode at a named position. An address with no outputs is
an empty answer, not a failure.

## The modules

The client is the `koios-ledger-provider` package: its typed calls, wire
decoders, provider, recorded transport, HTTP transport and fixture recorder.
It depends on the `singular-ledger-provider` interface package and on Hackage
and CHaP only, never on the registry library or the command line. The
registry library has no network dependency; the command line and the
executables depend on both packages and build the provider where they start.
The recorded Koios answers live in the backend package and the specs that
read them run in its own suite.

```mermaid
flowchart TD
  Wire["Wire: one request per call, one decoder per answer"]
  Client["Client: typed calls, pages, named failures"]
  Recorded["Recorded transport: answers from fixtures"]
  Http["HTTP transport: token, timeout, retries"]
  Recorder["Recorder and probe: reads only"]
  Koios[("Koios service")]
  Fixtures[("Fixture directory")]
  Client -->|requests and decoders| Wire
  Client -->|one raw request| Recorded
  Client -->|one raw request| Http
  Recorded -->|reads| Fixtures
  Http -->|HTTPS| Koios
  Recorder -->|typed calls| Client
  Recorder -->|writes every raw answer| Fixtures
```

- <a href="https://github.com/lambdasistemi/singular/blob/main/offchain/koios-ledger-provider/src/Singular/Provider/Koios/Wire.hs">Singular.Provider.Koios.Wire</a>
  describes one request per Koios call and decodes each answer into Conway
  ledger types. It performs no request.
- <a href="https://github.com/lambdasistemi/singular/blob/main/offchain/koios-ledger-provider/src/Singular/Provider/Koios/Client.hs">Singular.Provider.Koios.Client</a>
  defines the transport — one request in, one raw answer and its attempt
  count out — and builds every typed call on it: it pages, classifies the
  status and decodes, once, for every transport.
- <a href="https://github.com/lambdasistemi/singular/blob/main/offchain/koios-ledger-provider/src/Singular/Provider/Koios/Recorded.hs">Singular.Provider.Koios.Recorded</a>
  answers from a fixture directory. A request with no fixture is named as
  not recorded.
- The HTTP transport, `Singular.Provider.Koios.Http`
  (<a href="https://github.com/lambdasistemi/singular/blob/main/offchain/koios-ledger-provider/src/Singular/Provider/Koios/Http.hs">source</a>),
  sends requests to a base URL with an optional bearer token, a timeout on
  every attempt and bounded retries.
- The recorder and probe, `Singular.Provider.Koios.Recorder`
  (<a href="https://github.com/lambdasistemi/singular/blob/main/offchain/koios-ledger-provider/src/Singular/Provider/Koios/Recorder.hs">source</a>),
  run read requests named on the command line and either print their
  decoded facts or write every raw answer as a fixture.

The modules of the Koios backend package are documented here by their source,
because the generated reference covers the main library only.

## What each call returns

| Call | Answer | When the fact is absent |
| --- | --- | --- |
| tip | slot, block hash, block height, epoch | unknown tip |
| address_utxos, asset_utxos | each output reference with its complete Conway output: address, value with every policy and asset name, inline datum bytes or datum hash, reference script | an empty list: an honest empty answer |
| asset_txs | every transaction that included the asset, with its block height and epoch | an empty list |
| tx_info | the spent, referenced and created outputs of each named transaction, and whether it is valid | unknown transaction |
| tx_cbor | each named transaction's bytes, decoded as a Conway transaction whose id must be the one named, and its own validity flag | unknown transaction |
| epoch_params, cli_protocol_params | the Conway protocol parameters, cost models included | unknown epoch |
| submittx | the accepted transaction id, or the server's refusal text | — |
| tx_status | each named transaction's confirmations | not yet seen |
| account_info | registered or not registered, only when Koios says so | unknown registration |

Submission through `submitTx` takes the existing `SignedTx` type, whose
hidden constructor is reached through `signTx` with a payment signing key.
The client serializes that signed transaction as Conway CBOR, preserving
its body and witnesses. It accepts no unsigned transaction or raw byte
string through this call. The type establishes that a payment-key witness
was added; the ledger still decides whether the transaction is valid.

Koios reports a datum hash for an output that carries an inline datum too;
the inline datum wins. A reference script must hash to the script hash
Koios names. A transaction that failed its scripts is returned with its
validity false, never dropped. The order of `asset_txs` makes pages
stable; it is not the order in which the asset was passed on, because
Koios gives no position within a block and a transaction that included an
asset need not have spent it.

## How pages are read

The listing calls are read page by page, each page asking for an exact row
total, in a stable order: output reference for the output listings, block
height then transaction id for the asset history.

```mermaid
sequenceDiagram
  participant C as Client
  participant T as Transport
  participant K as Koios
  C->>T: page at offset 0, limit L, exact count
  T->>K: GET or POST with offset, limit and order
  K-->>T: rows 0 to L-1 of total N
  T-->>C: raw answer and attempts
  C->>C: rows at most L, range matches the offset, total is N
  C->>T: page at offset L
  T->>K: next page
  K-->>T: the last rows of total N
  T-->>C: raw answer and attempts
  C->>C: rows read equal N: the whole answer
```

The client stops when the rows read reach the total, or at the first page
shorter than the limit, and then requires the rows read to equal the
total. Each of these refuses the whole call as an incomplete page, and
never returns a shorter answer as a whole one: a body cut off or not one
JSON document, a page with more rows than the limit, a range that does not
name the rows at the offset asked for, an answer with no exact total, a
total that changes between pages, fewer rows than the total, and more
pages than the configured ceiling. The public preprod service answers an
exact total on every listing call when asked for one.

## How unpaged answers are read

The calls that do not page — tip, genesis, epoch_params,
cli_protocol_params, tx_info, tx_cbor, tx_status, account_info, utxo_info
and asset_info — never return a shorter answer as a whole one either. Each of
these refuses the call as an incomplete page: a status of 206, partial
content; a range that does not start at the first row or does not name the
rows the body holds; a total that the range states and the rows do not
match; a range that cannot be read; and more rows than one page, or than the
1000 Koios answers in one request. An answer with no range, or a range with no
total, is a whole answer; the public preprod service sends a range from the
first row with no total, or `*/*` for no rows, on every unpaged call.

A call over a list of references (tx_info, tx_cbor, tx_status, utxo_info)
sends them in requests of at most one page of references and never more than
the 1000 rows Koios answers in one request, one after another, and puts the
rows together in the order of the requests, so no request is large enough for
the service to cut its answer at its row cap; a refusal of any request refuses
the call. The answers of tx_info, tx_cbor and tx_status are in the order asked.
The rows of utxo_info are as the service answered them, and each is identified
by its output reference, not by its position.

## Why a call stops

| Failure | Raised when | Retried first |
| --- | --- | --- |
| unreachable | connection, name or TLS failure | yes |
| timed out | no complete answer within the attempt timeout | yes |
| rate limited | 429 past the attempt bound, or a requested wait beyond the ceiling | yes, waiting as asked |
| server failing | 5xx past the attempt bound | yes |
| refused by the server | any other 4xx, a rejected token included | no |
| incomplete page | one of the page or unpaged-answer refusals above | a body cut off on the connection only |
| unknown fact | a requested transaction, registration, epoch or tip absent from the answer | no |
| undecodable | an answer that does not decode, with the JSON path that failed | no |
| token file unreadable | the token file is missing or unreadable; no request is made | no |
| token file invalid | fewer than 32 characters, a redaction-marker substring, all hexadecimal characters, or characters outside the accepted bearer alphabet and trailing padding; no request is made | no |
| not recorded | the recorded transport holds no answer for the request | no |

Every failure names the call, the attempts the transport made and the
evidence. Retries live in the HTTP transport, so a recorded replay never
sleeps. A submission is retried only when no answer arrived — unreachable
or timed out — because resending the same signed bytes cannot apply them
twice; a 400 at submission is the server's refusal of that transaction and
is returned as its text when it answers the first attempt. A 400 that
answers a later attempt follows an attempt that got no answer, so it
cannot exclude that the first attempt landed: it is returned with its
text and the number of attempts as a refusal after an unanswered
attempt, and the provider reports the outcome as not known.
An accepted answer that names another transaction than the one submitted is
also reported as not known, by the provider, so no caller reads it as
acceptance of the transaction it sent.

The HTTP transport's bounds are configuration values. Their defaults are a
20 second timeout per attempt, five attempts, delays doubling from a
quarter second up to eight seconds with jitter, a rate-limit wait honoured
up to 30 seconds, and 60 seconds for a whole request, retries included.
That ceiling bounds the elapsed time: no retry starts past it, and each
attempt's timeout is cut to what remains of it.

## Recorded answers and the recorder

`singular-koios probe` runs read requests against a Koios URL and prints
the decoded facts of each, or the named failure. `singular-koios record`
runs the same requests and writes every raw answer they take, page by
page, as one fixture file holding the request, the Koios schema revision,
the time and the SHA-256 of the body. Its requests name read calls only;
submission is not one of them, and the recording transport refuses one
without sending it. The token file is read before anything is sent, the
schema document included, and the schema document is fetched under the
same timeout and retry bounds as every call. Request headers are not
recorded; answer headers are, and the live transport replaces the token
in header names, header values, bodies and exception text before returning
an exchange. It recognises literal characters and JSON escapes, including
mixed Unicode escapes and escaped slashes, even in an incomplete JSON
body. Bytes outside each match are preserved. A server that echoes an
accepted token back therefore cannot put that copy into a fixture, a
failure or its printed log text. An answer the
client refuses for its content — an absent fact, an answer that does not
decode — is recorded all the same, and recording goes on: the tests judge
it. A directory or file that cannot be written is a named refusal.

The schema revision is the `info.version` of the `koiosapi.yaml` document
Koios serves at the origin of the base URL. Loading a fixture directory
refuses a fixture whose body does not match its hash, fixtures recorded
under different schema revisions, two fixtures for one request, and an
empty directory.

The preprod set under `offchain/koios-ledger-provider/test/fixtures/koios/preprod/` is recorded
by `just koios-fixtures` from `https://preprod.koios.rest/api/v1` (another
base URL through `KOIOS_URL`) with read
calls only. The tests replay it through the recorded transport and through
the HTTP transport pointed at a loopback server serving the same answers,
and both must decode identically. A loopback server in the test suite also
produces rate limiting, slow answers, cut-off and missing pages, server
errors, refused tokens and refused submissions on demand, and the tests
count the attempts it receives.

## What the evidence establishes, and what it does not

Each recorded output is compared with the output at the same index of its
producing transaction, decoded by the ledger from that transaction's
recorded bytes, and the set of output references is compared with the
producer's — the raw recorded rows for a listing, the transaction's own
inputs, reference inputs and outputs for `tx_info` — so a decoder that
changes, drops or adds an output fails. The protocol parameters decoded
from `epoch_params` must equal the ledger's own reading of the node-form
parameters Koios serves for the same epoch.

The recorded set is one day's snapshot of public preprod and covers the
shapes it holds: key and script addresses, ada-only and multi-asset
values, inline datums, datum hashes and Plutus V3 reference scripts.
Plutus V1 or V2 reference scripts, Byron addresses and pointer addresses
are not in it. Koios gives no bytes for a native (timelock) reference
script, only a summary of it, so an output holding one cannot be decoded
exactly: the client refuses it by name, as the recorded preprod answer in
the set shows. A caller that reads such outputs cannot use this client
for them. No transaction that failed its scripts was found
on preprod, so a recorded transaction with its validity flag cleared
stands in for one; its id hashes the body alone and is unchanged. The live
preprod service does not send the `valid_contract` field its published
schema lists for `tx_cbor` and `tx_info`; validity comes from the
transaction's own bytes and from the per-script flags Koios does send. A
body cut off on the connection is retried and named in code, but the
loopback server cannot produce one, so only the client's mapping of it is
tested.

The token checks generate accepted bearer credentials containing text
from the redaction marker, header names and JSON literals, alongside
arbitrary characters from the full accepted alphabet. Coverage checks
require each adversarial family, padding, slashes and credentials that
can also name HTTP headers to occur. A loopback server echoes each
credential literally and through Unicode escapes; the checks inspect
status, header names, header values, body bytes, failure and probe
renderings, and the actual fixture files with their JSON encoding.
Generated all-hexadecimal credentials are refused too. Refused credentials
must produce zero server requests, both for the
transport and for the recorder. The fixed credentials remain examples.
These generated cases are local evidence over sampled inputs, not a
formal proof over all credentials or evidence of public-service behavior.

## Decisions

| Chosen | Over | Why |
| --- | --- | --- |
| Ask for an exact total and require the rows read to equal it | Stopping at the first short page alone | Without the total, a missing middle page answered as short or empty is indistinguishable from the end. |
| Classify the status once, in the client | Classifying in each transport | Recorded and live answers then fail the same way for the same status. |
| A separate failure for an unrecorded request | Reporting it as unreachable | A missing fixture is never read as a network fault. |
| Check `epoch_params` against the ledger's reading of `cli_protocol_params` | Typed expected parameters | The expected side comes from an independent producer, not from the test's author. |
| Record one producing transaction per `tx_cbor` request | One request for every producer | Koios limits a public request body to one kilobyte. |
| At least 32 characters in the ASCII bearer alphabet, with trailing padding and a non-hexadecimal character | Any nonempty file text | Real bearer credentials are long; the restriction prevents collisions with the marker and fixture hashes, and excludes JSON syntax, escapes and HTTP control characters from the credential itself. JSON literal text such as `null` can still occur within an accepted credential. |
| Match literal and JSON-escaped token characters before returning each exchange | Literal replacement alone, or parsing only valid JSON | Echoes through Unicode escapes and incomplete bodies must be cleared without changing unrelated bytes. |
