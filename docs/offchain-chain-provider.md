# The chain provider

A user on a busy public endpoint wants every command to finish or to stop
with a named reason, never to continue on half an answer presented as a
whole one. A provider author wants one place where Singular meets a chain
service, so that another backend can be put there without touching a
command. This page shows where that place is, what reaches it and what a
failure says.

## The stories this serves

As a user, I give a command the address of a Koios service with
`--koios-url`, the network with `--network-magic` and, if I have one, a
file holding my bearer token with `--koios-token-file`. Every read and
every submission of the command goes to that service. A token file that
cannot be read, is empty or, once the whitespace around the token is trimmed
(so one trailing newline is accepted), holds a character that is not visible
ASCII is refused before any request, and the refusal never prints the token.

As a user of a busy endpoint, I see a read either answer or be refused. A
command publishes the kind of the refusal and none of the service's text.

As a provider author, I implement haskell-lockness's provider and
submitter, and Singular's adapter gives the registry library and the
commands the same sessions over them.

## Where the service is met

```mermaid
flowchart TD
  Commands["commands and registry library"]
  Interface["ledger provider interface: sessions and reads"]
  Adapter["lockness-ledger-provider: sessions over a provider and a submitter"]
  Construction["construction: URL, network magic, token file"]
  Backend["haskell-lockness Koios provider and submitter"]
  Service[("Koios service")]
  Commands --> Interface
  Adapter -->|implements| Interface
  Construction -->|builds| Backend
  Construction -->|hands it to| Adapter
  Backend -->|HTTPS| Service
```

- The interface is the `singular-ledger-provider` package. It names no
  backend.
- The adapter is the
  <a href="https://github.com/lambdasistemi/singular/tree/main/offchain/lockness-ledger-provider">`lockness-ledger-provider`</a>
  package. Its library depends on haskell-lockness's main library and on the
  interface only, with no backend dependency; its test suite also uses
  `haskell-lockness:koios` to serve recordings.
- The construction is
  <a href="https://github.com/lambdasistemi/singular/blob/main/offchain/koios-http/src/Singular/Registry/LocknessKoios.hs">`Singular.Registry.LocknessKoios`</a>,
  the one module that gives the service's settings to
  <a href="https://github.com/lambdasistemi/haskell-lockness">haskell-lockness</a>.
  How requests are made, paged and timed out is that project's.

## A stake address the service has never seen

The script-registration read answers "not registered" (`False`) for a stake
address the service has never seen. That is haskell-lockness's answer; the
removed client named it as a failure.

## What the recorded exchanges establish

The adapter's suite serves recorded answers over loopback to
haskell-lockness's Koios provider, and the registry's and the applications'
command tests do the same with the recordings under
`offchain/test/fixtures/exchanges/preprod`. Each file holds a request, the
service's schema revision, the time of recording and the SHA-256 of the
answer body. The registry's loader
(`Singular.Testing.Recorded.loadFixtureSet`) refuses a directory whose schema
revisions differ, an answer whose bytes no longer match their hash, an
unreadable file (naming it), two recordings of one request and an empty
directory; the adapter's own loader
reads the files without checking the revision or the hash. The recordings
were made read-only from the public preprod service at different times,
so they are not one snapshot of the chain, and they say nothing about what
the service answers today.
