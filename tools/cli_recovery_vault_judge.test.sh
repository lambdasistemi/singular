#!/usr/bin/env bash
# The judge of a vault run must pass the files of a run that went right and
# refuse, on its own clause, each way they can be wrong. No node is needed:
# the files are made here, in the shape a run leaves them.
#
# usage: cli_recovery_vault_judge.test.sh JUDGE-SCRIPT
set -euo pipefail

[ "$#" -eq 1 ] || {
  echo "usage: $0 JUDGE-SCRIPT" >&2
  exit 2
}
judge="$1"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/cli-recovery-vault-judge.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
fail() {
  echo "cli-recovery-vault-judge.test: FAIL: $*" >&2
  exit 1
}

one="$(printf 'a%.0s' {1..64})"
two="$(printf 'b%.0s' {1..64})"
three="$(printf 'c%.0s' {1..64})"
bundle="$(printf 'd%.0s' {1..64})"
first_bytes="$(printf '1%.0s' {1..64})"
second_bytes="$(printf '2%.0s' {1..64})"
third_bytes="$(printf '3%.0s' {1..64})"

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

journal_line() { jq -nc --arg e "$1" --arg t "$2" --arg d "${3:-}" '{journalEvent: $e, journalTxId: $t, journalDetail: $d}'; }
received() { jq -nc --arg s "$1" --arg t "$2" --arg f "$3" '{sha256: $s, tx: $t, fate: $f}'; }

# The files of a run that went right, broken as FAULT says.
right_run() {
  local fault="$1" id
  run="$scratch/run"
  rm -rf "$run"
  mkdir -p "$run"
  receipt vault-create 15 partial sent sent-unknown not-sent
  jq --arg b "$bundle" --arg two "$two" \
    '. + {bundle: {hash: $b}, reason: ("the outcome of " + $two + " is not known; it may or may not have been accepted, and nothing is sent again: the service gave no answer")}' \
    "$run/vault-create.json" >"$run/edited" && mv "$run/edited" "$run/vault-create.json"
  if [ "$fault" = drop ]; then
    receipt vault-continue 0 success found sent sent
    {
      received "$first_bytes" "$one" forwarded
      received "$second_bytes" "$two" dropped
      received "$second_bytes" "$two" forwarded
      received "$third_bytes" "$three" forwarded
    } >"$run/vault.received.jsonl"
  else
    receipt vault-continue 0 success found found sent
    {
      received "$first_bytes" "$one" forwarded
      received "$second_bytes" "$two" answer-lost
      received "$third_bytes" "$three" forwarded
    } >"$run/vault.received.jsonl"
    jq -n --arg o "$two#0" '{live: [$o]}' >"$run/vault.lost-second.json"
  fi
  receipt vault-again 0 success found found found
  for id in vault-continue vault-again; do
    jq --arg b "$bundle" '. + {continued: {bundleHash: $b}}' "$run/$id.json" >"$run/edited" \
      && mv "$run/edited" "$run/$id.json"
  done
  {
    for id in "$one" "$two" "$three"; do journal_line waiting-for-signatures "$id" "$bundle"; done
    for id in "$one" "$two" "$three"; do journal_line landed "$id"; done
  } >"$run/vault.journal.jsonl"
  jq -n --arg a "$one#0" --arg b "$two#0" --arg c "$three#0" '{live: [$a, $b, $c]}' >"$run/vault.chain.json"
}

rewrite() {
  jq -c "$2" "$run/$1" >"$run/edited"
  mv "$run/edited" "$run/$1"
}

judged() {
  status=0
  bash "$judge" "$1" "$run" >"$scratch/said" 2>&1 || status=$?
}

passes() {
  judged "$1"
  [ "$status" -eq 0 ] || fail "$1: a run that went right exited $status: $(cat "$scratch/said")"
  ! grep -q '^fails' "$scratch/said" || fail "$1: a run that went right failed a clause: $(cat "$scratch/said")"
  [ "$(grep -c '^holds' "$scratch/said")" -ge 15 ] || fail "$1: too few clauses were judged: $(cat "$scratch/said")"
  echo "cli-recovery-vault-judge.test: $1: a run that went right passes"
}

# refused FAULT NAME CLAUSE: the judge exits 1 and this clause fails.
refused() {
  judged "$1"
  [ "$status" -eq 1 ] || fail "$1: $2 exited $status, expected 1: $(cat "$scratch/said")"
  grep -qxF "fails	$3" "$scratch/said" || fail "$1: $2 did not fail \"$3\": $(cat "$scratch/said")"
  echo "cli-recovery-vault-judge.test: $1: $2 is refused"
}

for fault in drop lose; do
  right_run "$fault"
  passes "$fault"

  right_run "$fault"
  rewrite vault.received.jsonl 'del(.sha256)'
  refused "$fault" "absent digests" "every submission the forwarder received has a digest and a transaction id"

  right_run "$fault"
  for file in "$run"/vault*.json "$run"/vault*.jsonl; do
    sed -i "s/$two/$one/g; s/$three/$one/g" "$file"
  done
  refused "$fault" "one id three times" "the first run names three different transactions"

  right_run "$fault"
  : >"$run/vault.journal.jsonl"
  refused "$fault" "an empty journal" "the journal holds a waiting line for each of the three, in order, under that bundle"

  right_run "$fault"
  rewrite vault-create.json '.reason = "the ledger refused it"'
  refused "$fault" "another stop reason" "its reason: the second's outcome is not known and nothing is sent again"

  right_run "$fault"
  rewrite vault-again.json '.submissions = []'
  refused "$fault" "a repeat that names no member" "and succeeds, naming all three as found, the same and in order"

  right_run "$fault"
  printf '10\n' >"$run/vault-again.exit"
  refused "$fault" "a repeat that succeeds with another exit status" "continue run again exits 0"
done
echo "cli-recovery-vault-judge.test: all cases passed"
