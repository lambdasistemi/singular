#!/usr/bin/env bash
# The verdict on a vault run: what the judge says, held against the clauses it
# must say. The list is here and not in the judge, so that a clause taken out,
# added or said twice, and a judge that stops half way, fail the run.
#
# usage: cli_recovery_vault_verdict.sh drop|lose DIRECTORY JUDGE
#        cli_recovery_vault_verdict.sh --list drop|lose
#
# Prints the judge's lines and two of its own, in the same shape. Exit 0 when
# all hold, 1 when one fails, 2 for a wrong command line.
set -u

expected() {
  local arrived_creating arrived_continuing second
  if [ "$1" = drop ]; then
    arrived_creating="during the creation: the first forwarded and the second dropped, nothing else"
    arrived_continuing="during continue: the second again and the third, forwarded, nothing else"
    second="what arrived the second time for the second is byte for byte what was dropped"
  else
    arrived_creating="during the creation: the first forwarded and the second's answer lost, nothing else"
    arrived_continuing="during continue: the third, forwarded, nothing else"
    second="the node showed the second, asked alone, before continue was run"
  fi
  cat <<EOF
each receipt and probe answer is exactly one JSON document
each kept exit status is one number
the node was asked without failing
the creation exits 15
and reports partial
the first run names three different transactions
its bundle lists the same three in the same order
and names one saved bundle
its saved file is the one the runner found, and is not empty
that file's BLAKE2b-256 is the bundle's hash
continue was given that bundle
its reason: the second's outcome is not known and nothing is sent again
it reports them sent, sent-unknown and not-sent, in that order
the journal holds a waiting line for each of the three, in order, under that bundle
the journal says landed for exactly the three, once each and in order
no line of the journal calls the bundle dead
and none rejects any of the three
the last waiting line is in the journal before the first landed line
every submission the forwarder received has a digest and a transaction id
three different transactions arrived under three different digests
$arrived_creating
$arrived_continuing
during continue run again: nothing
$second
continue exits 0
and succeeds, naming the same bundle and the same three in order
it found what had landed and sent the rest
continue run again exits 0
and succeeds, naming all three as found, the same and in order
the node holds all three first outputs, asked together, and spent none
each tip is a whole slot above zero and a full block hash
no tip is before a block its answer must hold
one chain: no slot has two block hashes, and no block hash two slots
each of the three is in a later block than the one before
EOF
  [ "$1" = drop ] || printf '%s\n' "the last tip is after the one before continue" \
    "the look before continue is before the third's block"
}

usage() {
  echo "usage: $0 drop|lose DIRECTORY JUDGE | $0 --list drop|lose" >&2
  exit 2
}

if [ "${1:-}" = --list ]; then
  { [ "${2:-}" = drop ] || [ "${2:-}" = lose ]; } || usage
  expected "$2"
  exit 0
fi
[ "$#" -eq 3 ] || usage
{ [ "$1" = drop ] || [ "$1" = lose ]; } || usage

status=0
said="$(bash "$3" "$1" "$2")" || status=$?
printf '%s\n' "$said"
failed=0
own() {
  if [ "$2" -eq 0 ]; then
    printf 'holds\t%s\n' "$1"
  else
    printf 'fails\t%s\n' "$1"
    failed=1
  fi
}

same=1
[ "$(cut -f2- <<<"$said")" != "$(expected "$1")" ] || same=0
own "the judge said the expected clauses, each once and in order" "$same"

refusals=0
grep -q '^fails' <<<"$said" && refusals=1
ended=1
[ "$status" -ne "$refusals" ] || ended=0
own "the judge ran to its end, and its exit status says what its lines say" "$ended"

grep -q '^fails' <<<"$said" && failed=1
exit "$failed"
