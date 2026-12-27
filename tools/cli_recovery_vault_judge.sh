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
# (vault.lost-second.json and .exit); the saved bundle file the runner found
# after the creation (vault.bundle-found, one path) and what it then gave
# `continue` (vault.continue-given). The first receipt names the saved bundle.
#
# One line per clause on standard output, `holds` or `fails`, a tab, the
# clause. Exit 0 when all hold, 1 when one fails, 2 for a wrong command line.
# Which clauses there must be is said apart, by cli_recovery_vault_verdict.sh.
#
# usage: cli_recovery_vault_judge.sh --later RECEIPT SUBMISSIONS COUNT
#
# The second wallet's creation, signed by a key file: what the forwarder has
# received after its first COUNT records, a whole number of zero or more, is
# exactly the one transaction the receipt names (as `tx`), forwarded. Exit 0
# when it is.
# The questions are jq programs, whose $names are not the shell's; the helpers
# are called through `clause`, by name.
# shellcheck disable=SC2016,SC2329
set -u

if [ "${1:-}" = --later ] && [ "$#" -eq 4 ]; then
  jq -es --slurpfile receipt "$2" --argjson before "$4" \
    'if ($before | type == "number" and . >= 0 and . == floor) then
       (.[$before:] | map({tx, fate})) as $new
       | ($receipt | length) == 1
         and ($receipt[0].submissions | type == "array" and length == 1)
         and ($receipt[0].submissions[0].tx | type == "string" and test("^[0-9a-f]{64}$"))
         and $new == [{tx: $receipt[0].submissions[0].tx, fate: "forwarded"}]
     else false end' \
    "$3" >/dev/null
  exit
fi

if [ "$#" -ne 2 ] || { [ "$1" != drop ] && [ "$1" != lose ]; } || [ ! -d "$2" ]; then
  echo "usage: $0 drop|lose DIRECTORY | $0 --later RECEIPT SUBMISSIONS COUNT" >&2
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
# The program names a bundle by the BLAKE2b-256 of its file's bytes; reading a
# bundle with the program itself asks a node, so the bytes are compared here.
# The path is compared as the receipt's JSON string, which the shell would trim,
# and the file read from standard input, whatever its name holds.
found_file() {
  jq -e --rawfile found "$dir/vault.bundle-found" \
    '$found == .bundle.saved + "\n"' "$dir/vault-create.json" \
    && [ -s "$saved" ]
}
file_hash() { [ "$(b2sum -l 256 <"$saved" | cut -d' ' -f1)" = "$bundle" ]; }
clause "its saved file is the one the runner found, and is not empty" found_file
clause "that file's BLAKE2b-256 is the bundle's hash" file_hash
clause "continue was given that bundle" \
  test "$(cat "$dir/vault.continue-given" 2>/dev/null)" = "$bundle"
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
clause "and none rejects any of the three" \
  asks_all vault.journal.jsonl --argjson ids "$ids" \
  'length > 0 and all(.[];
     .journalEvent != "rejected" or ([.journalTxId] | inside($ids) | not))'
# The bundle is saved, every member waiting, before anything is sent.
clause "the last waiting line is in the journal before the first landed line" \
  asks_all vault.journal.jsonl \
  'def at($e): [to_entries[] | select(.value.journalEvent == $e) | .key];
   at("waiting-for-signatures") as $w | at("landed") as $l
   | ($w | length) > 0 and ($l | length) > 0 and ($w | max) < ($l | min)'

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
    '(.live | type) == "array" and (.live | sort) == ($want | sort) and .spent == []'
}
# A tip is a whole slot above zero and a whole block hash.
tip_shaped() {
  asks "$1" '(.tip.slot | type == "number" and . > 0 and . == floor)
    and (.tip.hash | type == "string" and test("^[0-9a-f]{64}$"))'
}
each_tip_shaped() {
  tip_shaped vault.chain.json && { [ "$fault" = drop ] || tip_shaped vault.lost-second.json; }
}
# The slot of the block a landed line names, for these transactions, is not
# after the tip of this answer.
tip_reaches() {
  local tip
  tip="$(jq -e '.tip.slot' "$dir/$1")" || return 1
  asks_all vault.journal.jsonl --argjson want "$2" --argjson tip "$tip" \
    '[.[] | select(.journalEvent == "landed" and ([.journalTxId] | inside($want)))
       | .journalChainPoint | split(".")[0] | tonumber] as $slots
     | ($slots | length) == ($want | length) and all($slots[]; . <= $tip)'
}
no_tip_too_early() {
  tip_reaches vault.chain.json "$ids" \
    && { [ "$fault" = drop ] || tip_reaches vault.lost-second.json "$(jq -cn --argjson ids "$ids" '[$ids[1]]')"; }
}
# The tips and the blocks of the landed lines are of one chain.
one_chain() {
  local answers=("$dir/vault.chain.json")
  [ "$fault" = drop ] || answers+=("$dir/vault.lost-second.json")
  jq -en --slurpfile journal "$dir/vault.journal.jsonl" \
    '[$journal[] | select(.journalEvent == "landed") | .journalChainPoint] as $points
     | ($points | length) > 0
       and all($points[]; type == "string" and test("^[0-9]+\\.[0-9a-f]{64}$"))
       and ([inputs | [.tip.slot, .tip.hash]]
            + [$points[] | split(".") | [(.[0] | tonumber), .[1]]]
            | unique
            | (map(.[0]) | length == (unique | length))
              and (map(.[1]) | length == (unique | length)))' \
    "${answers[@]}"
}
# Each is sent once the one before has landed, so their blocks follow one another.
one_after_another() {
  asks_all vault.journal.jsonl \
    '[.[] | select(.journalEvent == "landed")
      | .journalChainPoint | split(".")[0] | tonumber] as $slots
     | ($slots | length) == 3 and $slots[0] < $slots[1] and $slots[1] < $slots[2]'
}
# The third is sent by continue, so no block held it when the second was looked for.
third_after_look() {
  local look
  look="$(jq -e '.tip.slot' "$dir/vault.lost-second.json")" || return 1
  asks_all vault.journal.jsonl --argjson ids "$ids" --argjson look "$look" \
    '[.[] | select(.journalEvent == "landed" and .journalTxId == $ids[2])
      | .journalChainPoint | split(".")[0] | tonumber]
     | length == 1 and .[0] > $look'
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
clause "each tip is a whole slot above zero and a full block hash" each_tip_shaped
clause "no tip is before a block its answer must hold" no_tip_too_early
clause "one chain: no slot has two block hashes, and no block hash two slots" one_chain
clause "each of the three is in a later block than the one before" one_after_another
if [ "$fault" = lose ]; then
  clause "the last tip is after the one before continue" \
    jq -en --slurpfile a "$dir/vault.lost-second.json" --slurpfile b "$dir/vault.chain.json" \
    '$b[0].tip.slot > $a[0].tip.slot'
  clause "the look before continue is before the third's block" third_after_look
fi

exit "$failed"
