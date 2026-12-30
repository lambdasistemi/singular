#!/usr/bin/env bash
# The judge of a vault run must pass the files of a run that went right and
# refuse, on its own clause, each way they can be wrong: every clause it must
# say has a case here. No node is needed: the files are made here, in the shape
# a run leaves them.
#
# usage: cli_recovery_vault_judge.test.sh VERDICT-SCRIPT JUDGE-SCRIPT
# The jq programs' $names are not the shell's.
# shellcheck disable=SC2016
set -euo pipefail

[ "$#" -eq 2 ] || {
  echo "usage: $0 VERDICT-SCRIPT JUDGE-SCRIPT" >&2
  exit 2
}
verdict="$1"
judge="$2"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/cli-recovery-vault-judge.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
fail() {
  echo "cli-recovery-vault-judge.test: FAIL: $*" >&2
  exit 1
}

hex64() { printf "$1%.0s" {1..64}; }
one="$(hex64 a)"
two="$(hex64 b)"
three="$(hex64 c)"
# made up, and named as the program names a bundle: by the hash of its bytes
bundle_bytes="a made-up saved bundle"
bundle="$(printf '%s' "$bundle_bytes" | b2sum -l 256 | cut -d' ' -f1)"

# receipt NAME EXIT OUTCOME HOW HOW HOW
receipt() {
  local name="$1" code="$2" outcome="$3"
  shift 3
  printf '%s\n' "$code" >"$run/$name.exit"
  jq -n --arg outcome "$outcome" --arg b "$bundle" --arg one "$one" --arg two "$two" \
    --arg three "$three" --arg h1 "$1" --arg h2 "$2" --arg h3 "$3" \
    '{outcome: $outcome,
      submissions: [{identity: $one, how: $h1}, {identity: $two, how: $h2},
        {identity: $three, how: $h3}]}' >"$run/$name.json"
}

# The made-up chain: the block of a slot has the hash of that slot.
block() { printf '%064x' "$1"; }
# journal_line EVENT TXID [DETAIL] [SLOT]: only a landed line names a block.
journal_line() {
  jq -nc --arg e "$1" --arg t "$2" --arg d "${3:-}" --arg p "${4:+$4.$(block "$4")}" \
    '{journalEvent: $e, journalTxId: $t, journalDetail: $d,
      journalChainPoint: (if $p == "" then null else $p end)}'
}
arrived() { jq -nc --arg s "$(hex64 "$1")" --arg t "$2" --arg f "$3" '{sha256: $s, tx: $t, fate: $f}'; }
# asked NAME SLOT OUTPUT...: an answer at a made-up tip
asked() {
  printf '0\n' >"$run/$1.exit"
  jq -n --argjson slot "$2" --arg hash "$(block "$2")" \
    '{tip: {slot: $slot, hash: $hash}, live: $ARGS.positional, spent: []}' --args "${@:3}" >"$run/$1.json"
}

# The files of a run that went right, broken at the second submission as FAULT says.
right_run() {
  local fault="$1" id
  run="$scratch/run"
  rm -rf "$run"
  mkdir -p "$run"
  printf '%s' "$bundle_bytes" >"$run/saved.bundle"
  printf '%s\n' "$run/saved.bundle" >"$run/vault.bundle-found"
  printf '%s\n' "$bundle" >"$run/vault.continue-given"
  receipt vault-create 15 partial sent sent-unknown not-sent
  rewrite vault-create.json '. + {bundle: {hash: $b, saved: $saved,
      transactions: [.submissions[] | {identity}]},
    reason: ("the outcome of " + $two + " is not known; it may or may not have been accepted, and nothing is sent again: the service gave no answer")}' \
    --arg b "$bundle" --arg two "$two" --arg saved "$run/saved.bundle"
  if [ "$fault" = drop ]; then
    receipt vault-continue 0 success found sent sent
    {
      arrived 1 "$one" forwarded
      arrived 2 "$two" dropped
    } >"$run/vault.received-after-create.jsonl"
    cp "$run/vault.received-after-create.jsonl" "$run/vault.received-after-continue.jsonl"
    {
      arrived 2 "$two" forwarded
      arrived 3 "$three" forwarded
    } >>"$run/vault.received-after-continue.jsonl"
  else
    receipt vault-continue 0 success found found sent
    {
      arrived 1 "$one" forwarded
      arrived 2 "$two" answer-lost
    } >"$run/vault.received-after-create.jsonl"
    cp "$run/vault.received-after-create.jsonl" "$run/vault.received-after-continue.jsonl"
    arrived 3 "$three" forwarded >>"$run/vault.received-after-continue.jsonl"
    asked vault.lost-second 95 "$two#0"
  fi
  cp "$run/vault.received-after-continue.jsonl" "$run/vault.received.jsonl"
  receipt vault-again 0 success found found found
  for id in vault-continue vault-again; do
    rewrite "$id.json" '. + {continued: {bundleHash: $b}}' --arg b "$bundle"
  done
  {
    for id in "$one" "$two" "$three"; do journal_line waiting-for-signatures "$id" "$bundle"; done
    # the third is sent by continue: its block is after the look before it
    journal_line landed "$one" "" 80
    journal_line landed "$two" "" 85
    journal_line landed "$three" "" 98
  } >"$run/vault.journal.jsonl"
  asked vault.chain 100 "$one#0" "$two#0" "$three#0"
}

# rewrite FILE PROGRAM [JQ-ARGUMENT...]
rewrite() {
  local file="$1" program="$2"
  shift 2
  jq -c "$@" "$program" "$run/$file" >"$run/edited"
  mv "$run/edited" "$run/$file"
}
# Every record of what arrived, rewritten the same way.
rewrite_arrivals() {
  local file
  for file in "$run"/vault.received*.jsonl; do rewrite "${file##*/}" "$@"; done
}

judged() {
  status=0
  bash "$verdict" "$1" "$run" "${2:-$judge}" >"$scratch/said" 2>&1 || status=$?
}

passes() {
  judged "$1"
  [ "$status" -eq 0 ] || fail "$1: ${2:-a run that went right} exited $status: $(cat "$scratch/said")"
  ! grep -q '^fails' "$scratch/said" || fail "$1: ${2:-a run that went right} failed a clause: $(cat "$scratch/said")"
  echo "cli-recovery-vault-judge.test: $1: ${2:-a run that went right} passes"
}

# refused FAULT NAME CLAUSE [JUDGE]: the verdict exits 1 and this clause fails.
refused() {
  judged "$1" "${4:-}"
  [ "$status" -eq 1 ] || fail "$1: $2 exited $status, expected 1: $(cat "$scratch/said")"
  grep -qxF "fails	$3" "$scratch/said" || fail "$1: $2 did not fail \"$3\": $(cat "$scratch/said")"
  printf '%s\n' "$3" >>"$scratch/refused"
  echo "cli-recovery-vault-judge.test: $1: $2 is refused"
}

# broken NAME CLAUSE COMMAND...: a right run, broken by the command, is refused.
broken() {
  local name="$1" clause="$2"
  shift 2
  right_run "$fault"
  "$@"
  refused "$fault" "$name" "$clause"
}

# accepted NAME COMMAND...: a right run, changed by the command, still passes.
accepted() {
  local name="$1"
  shift
  right_run "$fault"
  "$@"
  passes "$fault" "$name"
}
# The saved bundle kept under another name, as every file of the run names it.
saved_as() {
  mv "$run/saved.bundle" "$run/$1"
  printf '%s\n' "$run/$1" >"$run/vault.bundle-found"
  rewrite vault-create.json '.bundle.saved = $s' --arg s "$run/$1"
}

put() { printf '%b' "$2" >"$run/$1"; }
add() { printf '%s\n' "$2" >>"$run/$1"; }
same_identity() {
  local file
  for file in "$run"/vault*.json "$run"/vault*.jsonl; do
    sed -i "s/$two/$one/g; s/$three/$one/g" "$file"
  done
}
journal_lines() {
  local program="$1"
  shift
  jq -cs "$@" "$program" "$run/vault.journal.jsonl" >"$run/edited"
  mv "$run/edited" "$run/vault.journal.jsonl"
}

for fault in drop lose; do
  : >"$scratch/refused"
  right_run "$fault"
  passes "$fault"

  broken "a second document after the repeat's receipt" \
    "each receipt and probe answer is exactly one JSON document" add vault-again.json '{}'
  broken "two exit statuses in one file" "each kept exit status is one number" put vault-again.exit '1\n0\n'
  broken "a probe that failed" "the node was asked without failing" put vault.chain.exit '1\n'
  broken "a creation that exits 10" "the creation exits 15" put vault-create.exit '10\n'
  broken "a creation that says success" "and reports partial" rewrite vault-create.json '.outcome = "success"'
  broken "one id three times" "the first run names three different transactions" same_identity
  broken "a bundle that lists them in another order" "its bundle lists the same three in the same order" \
    rewrite vault-create.json '.bundle.transactions |= reverse'
  broken "no bundle hash" "and names one saved bundle" rewrite vault-create.json '.bundle.hash = ""'
  found="its saved file is the one the runner found, and is not empty"
  broken "no saved bundle file" "$found" rm "$scratch/run/saved.bundle"
  broken "an empty saved bundle" "$found" put saved.bundle ''
  broken "another file found by the runner" "$found" put vault.bundle-found '/elsewhere.bundle\n'
  broken "two files found by the runner" "$found" add vault.bundle-found '/elsewhere.bundle'
  broken "a saved path with a new line at its end" "$found" \
    rewrite vault-create.json '.bundle.saved += "\n"'
  accepted "a bundle whose name has a backslash" saved_as 'saved\bundle'
  broken "other bytes in the saved file" "that file's BLAKE2b-256 is the bundle's hash" put saved.bundle 'other'
  broken "continue given another bundle" "continue was given that bundle" put vault.continue-given 'other\n'
  broken "another stop reason" "its reason: the second's outcome is not known and nothing is sent again" \
    rewrite vault-create.json '.reason = "the ledger refused it"'
  broken "another account of what was sent" "it reports them sent, sent-unknown and not-sent, in that order" \
    rewrite vault-create.json '.submissions[2].how = "sent"'
  broken "an empty journal" "the journal holds a waiting line for each of the three, in order, under that bundle" \
    put vault.journal.jsonl ''
  landed="the journal says landed for exactly the three, once each and in order"
  broken "landed lines in another order" "$landed" journal_lines '.[0:3] + [.[4], .[3], .[5]] | .[]'
  broken "a landed line twice" "$landed" journal_lines '. + [.[5]] | .[]'
  broken "a foreign landed line" "$landed" journal_lines '. + [.[5] | .journalTxId = "ff"] | .[]'
  broken "a dead line" "no line of the journal calls the bundle dead" \
    add vault.journal.jsonl '{"journalEvent":"dead"}'
  broken "a rejected line for one of the three" "and none rejects any of the three" \
    add vault.journal.jsonl "$(journal_line rejected "$two")"
  waiting="the last waiting line is in the journal before the first landed line"
  broken "a landed line before its waiting line" "$waiting" \
    journal_lines '[.[3], .[0], .[1], .[2], .[4], .[5]] | .[]'
  broken "a waiting line after another's landed line" "$waiting" \
    journal_lines '[.[0], .[3], .[1], .[2], .[4], .[5]] | .[]'
  broken "absent digests" "every submission the forwarder received has a digest and a transaction id" \
    rewrite_arrivals 'del(.sha256)'
  broken "one digest for all" "three different transactions arrived under three different digests" \
    rewrite_arrivals '.sha256 = $s' --arg s "$(hex64 9)"
  if [ "$fault" = drop ]; then
    creating="during the creation: the first forwarded and the second dropped, nothing else"
    continuing="during continue: the second again and the third, forwarded, nothing else"
  else
    creating="during the creation: the first forwarded and the second's answer lost, nothing else"
    continuing="during continue: the third, forwarded, nothing else"
  fi
  broken "a third arrival during the creation" "$creating" \
    add vault.received-after-create.jsonl "$(arrived 3 "$three" forwarded)"
  broken "one more arrival during continue" "$continuing" \
    add vault.received-after-continue.jsonl "$(arrived 1 "$one" forwarded)"
  broken "an arrival during the repeat" "during continue run again: nothing" \
    add vault.received.jsonl "$(arrived 3 "$three" forwarded)"
  if [ "$fault" = drop ]; then
    right_run drop
    sed -i "3s/$(hex64 2)/$(hex64 4)/" "$run"/vault.received-after-continue.jsonl "$run"/vault.received.jsonl
    refused drop "other bytes the second time" \
      "what arrived the second time for the second is byte for byte what was dropped"
  else
    broken "a look before continue that is the last answer" \
      "the node showed the second, asked alone, before continue was run" \
      cp "$scratch/run/vault.chain.json" "$scratch/run/vault.lost-second.json"
  fi
  broken "continue that exits 10" "continue exits 0" put vault-continue.exit '10\n'
  broken "continue under another bundle" "and succeeds, naming the same bundle and the same three in order" \
    rewrite vault-continue.json '.continued.bundleHash = "other"'
  broken "continue that sends what had landed" "it found what had landed and sent the rest" \
    rewrite vault-continue.json '.submissions[0].how = "sent"'
  broken "a repeat that succeeds with another exit status" "continue run again exits 0" put vault-again.exit '10\n'
  broken "a repeat that names no member" "and succeeds, naming all three as found, the same and in order" \
    rewrite vault-again.json '.submissions = []'
  node="the node holds all three first outputs, asked together, and spent none"
  broken "one of the three also spent" "$node" rewrite vault.chain.json '.spent = [$o]' --arg o "$two#0"
  shaped="each tip is a whole slot above zero and a full block hash"
  broken "an answer with no tip" "$shaped" rewrite vault.chain.json 'del(.tip)'
  broken "a tip at slot zero" "$shaped" rewrite vault.chain.json '.tip.slot = 0'
  broken "a tip at a fraction of a slot" "$shaped" rewrite vault.chain.json '.tip.slot = 100.5'
  broken "a short block hash" "$shaped" rewrite vault.chain.json '.tip.hash = "ab12"'
  early="no tip is before a block its answer must hold"
  broken "a last tip before a landed block" "$early" rewrite vault.chain.json '.tip.slot = 89'
  if [ "$fault" = lose ]; then
    broken "a look before continue with a tip before the block it shows" "$early" \
      rewrite vault.lost-second.json '.tip.slot = 84'
    broken "a last tip no later than the one before continue" \
      "the last tip is after the one before continue" rewrite vault.chain.json '.tip.slot = 95'
    unsent="the look before continue is before the third's block"
    broken "a look before continue at the third's own block" "$unsent" \
      rewrite vault.lost-second.json '.tip = {slot: 98, hash: $h}' --arg h "$(block 98)"
    broken "a third in a block before it was sent" "$unsent" \
      journal_lines '.[5].journalChainPoint = $p | .[]' --arg p "90.$(block 90)"
  fi
  chain="one chain: no slot has two block hashes, and no block hash two slots"
  broken "a tip with another hash at a landed slot" "$chain" rewrite vault.chain.json '.tip.slot = 98'
  broken "two landed blocks at one slot" "$chain" \
    journal_lines '.[4].journalChainPoint = $p | .[]' --arg p "80.$(block 81)"
  broken "one block hash at two slots" "$chain" \
    rewrite vault.chain.json '.tip.hash = $h' --arg h "$(block 98)"
  broken "a landed line whose block has no hash" "$chain" \
    journal_lines '.[3].journalChainPoint = "80" | .[]'
  rising="each of the three is in a later block than the one before"
  broken "the second in the first's own block" "$rising" \
    journal_lines '.[4].journalChainPoint = $p | .[]' --arg p "80.$(block 80)"
  broken "the second in a block before the first's" "$rising" \
    journal_lines '.[4].journalChainPoint = $p | .[]' --arg p "79.$(block 79)"
  broken "the three run together in one string" "$node" rewrite vault.chain.json '.live = (.live | join(" "))'
  broken "one of the three missing" "$node" rewrite vault.chain.json '.live |= .[0:2]'

  # The judge itself: a clause taken out, one said twice, and one that stops
  # half way with all it has said holding.
  right_run "$fault"
  printf '#!/usr/bin/env bash\nbash %q "$@" | sed "$ d"\n' "$judge" >"$scratch/short.sh"
  refused "$fault" "a judge with a clause taken out" \
    "the judge said the expected clauses, each once and in order" "$scratch/short.sh"
  printf '#!/usr/bin/env bash\nbash %q "$@" | sed "1p"\n' "$judge" >"$scratch/twice.sh"
  refused "$fault" "a judge that says a clause twice" \
    "the judge said the expected clauses, each once and in order" "$scratch/twice.sh"
  printf '#!/usr/bin/env bash\nbash %q "$@" | head -n 5\nexit 143\n' "$judge" >"$scratch/half.sh"
  refused "$fault" "a judge that stops half way" \
    "the judge ran to its end, and its exit status says what its lines say" "$scratch/half.sh"
  printf '#!/usr/bin/env bash\nbash %q "$@"\nexit 1\n' "$judge" >"$scratch/status.sh"
  refused "$fault" "a judge whose lines hold and whose status does not" \
    "the judge ran to its end, and its exit status says what its lines say" "$scratch/status.sh"

  while IFS= read -r clause; do
    grep -qxF "$clause" "$scratch/refused" || fail "$fault: no case refuses \"$clause\""
  done < <(bash "$verdict" --list "$fault")
  echo "cli-recovery-vault-judge.test: $fault: every expected clause has a case that refuses it"
done
# The second wallet's creation, by a key file: its receipt names a transaction
# `tx`, and the forwarder's record must have gained exactly that one.
four="$(hex64 d)"
later_run() {
  before=2
  run="$scratch/later"
  rm -rf "$run"
  mkdir -p "$run"
  {
    arrived 1 "$one" forwarded
    arrived 2 "$two" forwarded
    arrived 4 "$four" forwarded
  } >"$run/vault.submissions.jsonl"
  jq -nc --arg t "$four" \
    '{outcome: "success", submissions: [{case: "included", observed: true, step: "create", tx: $t}]}' \
    >"$run/vault-later.json"
}
later_status() {
  status=0
  bash "$judge" --later "$run/vault-later.json" "$run/vault.submissions.jsonl" "$before" \
    >"$scratch/said" 2>&1 || status=$?
}
later_refused() {
  local name="$1"
  shift
  later_run
  "$@"
  later_status
  [ "$status" -eq 1 ] || fail "later creation: $name exited $status, expected 1: $(cat "$scratch/said")"
  echo "cli-recovery-vault-judge.test: later creation: $name is refused"
}
keep_arrivals() {
  head -n "$1" "$run/vault.submissions.jsonl" >"$run/edited"
  mv "$run/edited" "$run/vault.submissions.jsonl"
}
# A count that is not a whole number of zero or more, over a record that the
# count, read loosely, would cut down to the one transaction.
counting() {
  before="$1"
  shift
  [ "$#" -eq 0 ] || "$@"
}
only_the_new() {
  tail -n 1 "$run/vault.submissions.jsonl" >"$run/edited"
  mv "$run/edited" "$run/vault.submissions.jsonl"
}
without_the_second() {
  sed 2d "$run/vault.submissions.jsonl" >"$run/edited"
  mv "$run/edited" "$run/vault.submissions.jsonl"
}
both_empty() {
  rewrite vault-later.json '.submissions[0].tx = ""'
  jq -c 'if .tx == $four then .tx = "" else . end' --arg four "$four" \
    "$run/vault.submissions.jsonl" >"$run/edited"
  mv "$run/edited" "$run/vault.submissions.jsonl"
}

later_run
later_status
[ "$status" -eq 0 ] || fail "later creation: a run that went right exited $status: $(cat "$scratch/said")"
echo "cli-recovery-vault-judge.test: later creation: a run that went right passes"
later_refused "a count of null" counting null only_the_new
later_refused "a count below zero" counting -1
later_refused "a count that is a fraction" counting 1.5 without_the_second
later_refused "another id in the receipt" rewrite vault-later.json '.submissions[0].tx = $t' --arg t "$three"
later_refused "a second transaction at the forwarder" add vault.submissions.jsonl "$(arrived 3 "$three" forwarded)"
later_refused "nothing at the forwarder" keep_arrivals 2
later_refused "one the forwarder dropped" \
  rewrite vault.submissions.jsonl 'if .tx == $t then .fate = "dropped" else . end' --arg t "$four"
later_refused "an empty receipt" put vault-later.json ''
later_refused "a receipt that names none" rewrite vault-later.json '.submissions = []'
later_refused "a receipt that names it as a vault run does" \
  rewrite vault-later.json '.submissions[0] |= (.identity = .tx | del(.tx))'
later_refused "an empty name on both sides" both_empty
later_refused "a receipt that names two" rewrite vault-later.json '.submissions += .submissions'

echo "cli-recovery-vault-judge.test: all cases passed"
