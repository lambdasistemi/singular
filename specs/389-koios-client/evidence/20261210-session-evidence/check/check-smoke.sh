#!/usr/bin/env bash
# usage: check-smoke.sh <work-dir> [<case> ...]  one line per check; exit 1 when any check fails
# RECEIPT_OVERRIDE=<file> replaces the receipt (or document) of a single case, for the tamper controls
set -uo pipefail
W=$1
shift
cases=${*:-"inspect-alice create insert update terminate"}
here=$(cd "$(dirname "$0")" && pwd)
bad=0
prog=$(cat "$here/check-smoke.jq")
for c in $cases; do
  case $c in
    inspect-alice)
      rec=${RECEIPT_OVERRIDE:-$W/inspect-alice.out}
      trace=$W/inspect-alice.trace.jsonl
      phase=$W/inspect.phase.jsonl
      ;;
    *)
      rec=${RECEIPT_OVERRIDE:-$W/$c.receipt.json}
      trace=$W/$c.trace.jsonl
      phase=$W/$c.phase.jsonl
      ;;
  esac
  out=$(jq -n -r --slurpfile r "$rec" --slurpfile t <(jq -c . "$trace") --slurpfile p <(jq -c . "$phase") --argjson net 1 \
    '$r[0] as $r | $t as $t | $p as $p | '"$prog"' | .[] | [.check, (if .ok then "PASS" else "FAIL" end), .detail] | @tsv' 2>&1) || {
    printf '%s\tJQ-ERROR\t%s\n' "$c" "$out"
    bad=1
    continue
  }
  while IFS=$'\t' read -r check verdict detail; do
    printf '%s\t%s\t%s\t%s\n' "$c" "$check" "$verdict" "$detail"
    [ "$verdict" = PASS ] || bad=1
  done <<<"$out"
done
exit $bad
