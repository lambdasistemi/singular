#!/usr/bin/env bash
# Judge a vault run that was broken at its second submission and finished by
# `continue`, from the files the run left. It asks nothing of a node.
#
# usage: cli_recovery_vault_judge.sh drop|lose DIRECTORY
#
# DIRECTORY holds: vault-create, vault-continue and vault-again (.json and
# .exit each); what the forwarder had received after each of the three
# commands (vault.received-after-create.jsonl,
# vault.received-after-continue.jsonl, vault.received.jsonl); the signer's
# journal at the end (vault.journal.jsonl); the node's answer about the three
# first outputs, asked together (vault.chain.json and .exit) and, for `lose`,
# its answer about the second before `continue` was run
# (vault.lost-second.json and .exit). The first receipt names the saved bundle.
#
# One line per clause on standard output, `holds` or `fails`, a tab, the
# clause. Exit 0 when all hold, 1 when one fails, 2 for a wrong command line.
# Which clauses there must be is said apart, by cli_recovery_vault_verdict.sh.
# The questions are jq programs, whose $names are not the shell's; the helpers
# are called through `clause`, by name.
# shellcheck disable=SC2016,SC2329
set -u

if [ "$#" -ne 2 ] || { [ "$1" != drop ] && [ "$1" != lose ]; } || [ ! -d "$2" ]; then
  echo "usage: $0 drop|lose DIRECTORY" >&2
  exit 2
fi
fault="$1"
dir="$2"
failed=0

clause() {
  local text="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    printf 'holds\t%s\n' "$text"
  else
    printf 'fails\t%s\n' "$text"
    failed=1
  fi
}

# A jq question whose answer must be `true`, over a file that is one document.
asks() {
  local file="$1"
  shift
  jq -e -s 'length == 1' "$dir/$file" >/dev/null && jq -e "$@" "$dir/$file" >/dev/null
}
# The same over all the lines of a JSONL file, which must have at least one.
asks_all() { jq -es "${@:2}" "$dir/$1" >/dev/null; }
exited() { [ "$(cat "$dir/$1.exit")" = "$2" ]; }

documents=(vault-create vault-continue vault-again vault.chain)
[ "$fault" = drop ] || documents+=(vault.lost-second)

one_document_each() {
  local name
  for name in "${documents[@]}"; do
    jq -es 'length == 1 and (.[0] | type == "object")' "$dir/$name.json" || return 1
  done
}
one_number_each() {
  local name
  for name in "${documents[@]}"; do
    [[ "$(cat "$dir/$name.exit")" =~ ^[0-9]+$ ]] || return 1
  done
}
probes_exited_zero() {
  exited vault.chain 0 && { [ "$fault" = drop ] || exited vault.lost-second 0; }
}

# The three transactions, as the first run names them.
ids="$(jq -c '[.submissions[]?.identity]' "$dir/vault-create.json" 2>/dev/null || echo '[]')"
bundle="$(jq -r '.bundle.hash // ""' "$dir/vault-create.json" 2>/dev/null || true)"
saved="$(jq -r '.bundle.saved // ""' "$dir/vault-create.json" 2>/dev/null || true)"

clause "each receipt and probe answer is exactly one JSON document" one_document_each
clause "each kept exit status is one number" one_number_each
clause "the node was asked without failing" probes_exited_zero

clause "the creation exits 15" exited vault-create 15
clause "and reports partial" asks vault-create.json '.outcome == "partial"'
clause "the first run names three different transactions" \
  jq -en --argjson ids "$ids" \
  '($ids | length) == 3 and ($ids | unique | length) == 3
   and all($ids[]; type == "string" and test("^[0-9a-f]{64}$"))'
clause "its bundle lists the same three in the same order" \
  asks vault-create.json --argjson ids "$ids" '[.bundle.transactions[].identity] == $ids'
clause "and names one saved bundle" jq -en --arg b "$bundle" '$b | test("^[0-9a-f]{64}$")'
clause "whose file is there" test -f "$saved"
clause "its reason: the second's outcome is not known and nothing is sent again" \
  asks vault-create.json --argjson ids "$ids" \
  '.reason | startswith("the outcome of " + $ids[1] + " is not known")
   and contains("nothing is sent again")'
clause "it reports them sent, sent-unknown and not-sent, in that order" \
  asks vault-create.json '[.submissions[].how] == ["sent","sent-unknown","not-sent"]'

clause "the journal holds a waiting line for each of the three, in order, under that bundle" \
  asks_all vault.journal.jsonl --argjson ids "$ids" --arg b "$bundle" \
  '[.[] | select(.journalEvent == "waiting-for-signatures")]
   | [.[].journalTxId] == $ids and all(.[]; .journalDetail == $b)'
clause "the journal says landed for exactly the three, once each and in order" \
  asks_all vault.journal.jsonl --argjson ids "$ids" \
  '[.[] | select(.journalEvent == "landed") | .journalTxId] == $ids and ($ids | length) == 3'
clause "no line of the journal calls the bundle dead" \
  asks_all vault.journal.jsonl 'length > 0 and all(.[]; .journalEvent != "dead")'

clause "every submission the forwarder received has a digest and a transaction id" \
  asks_all vault.received.jsonl \
  'length > 0 and all(.[];
     (.sha256 | type == "string" and test("^[0-9a-f]{64}$"))
     and (.tx | type == "string" and test("^[0-9a-f]{64}$")))'
clause "three different transactions arrived under three different digests" \
  asks_all vault.received.jsonl \
  '([.[] | [.tx, .sha256]] | unique | length) == 3
   and ([.[] | .tx] | unique | length) == 3
   and ([.[] | .sha256] | unique | length) == 3'

# What arrived during each command: each record is what it was, plus the new.
arrivals() {
  local earlier="$1" later="$2" expected="$3"
  jq -en --argjson ids "$ids" --slurpfile earlier "$earlier" --slurpfile later "$later" \
    "(\$later[0:(\$earlier | length)] == \$earlier)
     and ([\$later[(\$earlier | length):][] | [.fate, .tx]] == $expected)"
}

if [ "$fault" = drop ]; then
  clause "during the creation: the first forwarded and the second dropped, nothing else" \
    arrivals /dev/null "$dir/vault.received-after-create.jsonl" \
    '[["forwarded",$ids[0]],["dropped",$ids[1]]]'
  clause "during continue: the second again and the third, forwarded, nothing else" \
    arrivals "$dir/vault.received-after-create.jsonl" "$dir/vault.received-after-continue.jsonl" \
    '[["forwarded",$ids[1]],["forwarded",$ids[2]]]'
else
  clause "during the creation: the first forwarded and the second's answer lost, nothing else" \
    arrivals /dev/null "$dir/vault.received-after-create.jsonl" \
    '[["forwarded",$ids[0]],["answer-lost",$ids[1]]]'
  clause "during continue: the third, forwarded, nothing else" \
    arrivals "$dir/vault.received-after-create.jsonl" "$dir/vault.received-after-continue.jsonl" \
    '[["forwarded",$ids[2]]]'
fi
clause "during continue run again: nothing" \
  arrivals "$dir/vault.received-after-continue.jsonl" "$dir/vault.received.jsonl" '[]'

# The node's answer at a tip, about exactly these references, all unspent.
holds_exactly() {
  asks "$1" --argjson want "$2" \
    '(.live | type) == "array" and (.live | sort) == ($want | sort) and .spent == []
     and (.tip.slot | type) == "number"
     and (.tip.hash | type == "string" and test("^[0-9a-f]+$"))'
}
outputs="$(jq -cn --argjson ids "$ids" '[$ids[] + "#0"]' 2>/dev/null || echo '[]')"
second="$(jq -cn --argjson ids "$ids" '[$ids[1] + "#0"]' 2>/dev/null || echo '[]')"

if [ "$fault" = drop ]; then
  clause "what arrived the second time for the second is byte for byte what was dropped" \
    asks_all vault.received.jsonl \
    '(.[1].sha256 | type == "string") and .[1].sha256 == .[2].sha256'
else
  clause "the node showed the second, asked alone, before continue was run" \
    holds_exactly vault.lost-second.json "$second"
fi

found_then_sent='["found","sent","sent"]'
[ "$fault" = drop ] || found_then_sent='["found","found","sent"]'
clause "continue exits 0" exited vault-continue 0
clause "and succeeds, naming the same bundle and the same three in order" \
  asks vault-continue.json --argjson ids "$ids" --arg b "$bundle" \
  '.outcome == "success" and .continued.bundleHash == $b
   and [.submissions[].identity] == $ids'
clause "it found what had landed and sent the rest" \
  asks vault-continue.json --argjson how "$found_then_sent" \
  '[.submissions[].how] == $how'

clause "continue run again exits 0" exited vault-again 0
clause "and succeeds, naming all three as found, the same and in order" \
  asks vault-again.json --argjson ids "$ids" --arg b "$bundle" \
  '.outcome == "success" and .continued.bundleHash == $b
   and [.submissions[].identity] == $ids
   and [.submissions[].how] == ["found","found","found"]'

clause "the node holds all three first outputs, asked together, and spent none" \
  holds_exactly vault.chain.json "$outputs"

exit "$failed"
