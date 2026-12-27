#!/usr/bin/env bash
# Judge a vault run that was broken at its second submission and finished by
# `continue`, from the files the run left. It asks nothing of a node.
#
# usage: cli_recovery_vault_judge.sh drop|lose DIRECTORY
#
# DIRECTORY holds: vault-create, vault-continue and vault-again (.json and
# .exit each), vault.received.jsonl (what the forwarder had received once
# `continue` had been run twice), vault.journal.jsonl (the signer's journal
# then), vault.chain.json (the node's answer about the three first outputs,
# asked together) and, for `lose`, vault.lost-second.json (its answer about
# the second before `continue` was run).
#
# One line per clause on standard output, `holds` or `fails`, a tab, the
# clause. Exit 0 when all hold, 1 when one fails, 2 for a wrong command line.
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

# A jq question whose answer must be `true`, over one JSON file.
asks() { jq -e "${@:2}" "$dir/$1" >/dev/null; }
# The same over all the lines of a JSONL file, which must have at least one.
asks_all() { jq -es "${@:2}" "$dir/$1" >/dev/null; }
exited() { [ "$(cat "$dir/$1.exit")" = "$2" ]; }

# The three transactions, as the first run names them.
ids="$(jq -c '[.submissions[]?.identity]' "$dir/vault-create.json" 2>/dev/null || echo '[]')"
bundle="$(jq -r '.bundle.hash // ""' "$dir/vault-create.json" 2>/dev/null || true)"

clause "the creation exits 15" exited vault-create 15
clause "and reports partial" asks vault-create.json '.outcome == "partial"'
clause "the first run names three different transactions" \
  jq -en --argjson ids "$ids" \
  '($ids | length) == 3 and ($ids | unique | length) == 3
   and all($ids[]; type == "string" and test("^[0-9a-f]{64}$"))'
clause "and one saved bundle" jq -en --arg b "$bundle" '$b | test("^[0-9a-f]{64}$")'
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
clause "the journal says each of the three landed" \
  asks_all vault.journal.jsonl --argjson ids "$ids" \
  '[.[] | select(.journalEvent == "landed") | .journalTxId] as $landed
   | ($ids | length) == 3 and all($ids[]; . as $id | $landed | index($id) != null)'
clause "no line of the journal calls the bundle dead" \
  asks_all vault.journal.jsonl 'length > 0 and all(.[]; .journalEvent != "dead")'

clause "every submission the forwarder received has a digest and a transaction id" \
  asks_all vault.received.jsonl \
  'length > 0 and all(.[];
     (.sha256 | type == "string" and test("^[0-9a-f]{64}$"))
     and (.tx | type == "string" and test("^[0-9a-f]{64}$")))'
if [ "$fault" = drop ]; then
  clause "the forwarder received the first, the second twice and the third, and dropped the second once" \
    asks_all vault.received.jsonl --argjson ids "$ids" \
    '[.[] | [.fate, .tx]] == [["forwarded",$ids[0]],["dropped",$ids[1]],
       ["forwarded",$ids[1]],["forwarded",$ids[2]]]'
  clause "what it received the second time for the second is byte for byte what it dropped" \
    asks_all vault.received.jsonl \
    '(.[1].sha256 | type == "string") and .[1].sha256 == .[2].sha256'
else
  clause "the forwarder received each once, and lost the answer for the second" \
    asks_all vault.received.jsonl --argjson ids "$ids" \
    '[.[] | [.fate, .tx]] == [["forwarded",$ids[0]],["answer-lost",$ids[1]],
       ["forwarded",$ids[2]]]'
  clause "the node showed the second before continue was run" \
    asks vault.lost-second.json --argjson ids "$ids" \
    '.live | index($ids[1] + "#0") != null'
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

clause "the node, asked for the three first outputs together, holds all three" \
  asks vault.chain.json --argjson ids "$ids" \
  '.live as $live | ($ids | length) == 3
   and all($ids[]; . as $id | $live | index($id + "#0") != null)'

exit "$failed"
