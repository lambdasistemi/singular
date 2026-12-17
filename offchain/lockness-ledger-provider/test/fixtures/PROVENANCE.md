# Recorded Koios answers

`exchanges/preprod` is a copy of `test/fixtures/koios/preprod` of
lambdasistemi/haskell-lockness at `e53b1be890f8d980b26065ea82b6a697a9ee9dc5`
(licence Apache-2.0 on both sides). Its `README.md` says how each file was
recorded from the Koios preprod service and what `expected/` is derived from.
The tests serve these answers over a local HTTP server to haskell-lockness's
Koios backend; nothing reaches Koios. `expected.sh` differs from the source
only in layout, formatted as this repository formats shell.
