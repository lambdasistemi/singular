#!/usr/bin/env bash
# usage: replay.sh <evidence-folder> [--write]
# Offline replay of one evidence folder, from the files it holds and nothing else: unpack the compressed receipts, run the verifier over
# the receipts, narrated traces and phase logs, apply each tamper edit of check/controls.def to a copy and run the verifier on it, and
# compare both tables with the ones the folder keeps (or, with --write, write them). The number of rejected edits is counted from the
# table that was just produced: the untouched copy is left out, and an edit counts only where the verifier rejects it.
set -uo pipefail
D=$(cd "$1" && pwd)
mode=${2:-compare}
here=$D/check
W=$(mktemp -d)
trap 'rm -rf "$W"' EXIT
gunzip -c "$D/inspect-alice.json.gz" >"$W/inspect-alice.out"
cp "$D/inspect-alice.trace.jsonl" "$W/inspect-alice.trace.jsonl"
cp "$D/inspect-alice.phase.jsonl" "$W/inspect.phase.jsonl"
for c in create insert update terminate; do
  gunzip -c "$D/staged/$c.receipt.json.gz" >"$W/$c.receipt.json"
  cp "$D/staged/$c.trace.jsonl" "$W/$c.trace.jsonl"
  cp "$D/staged/$c.phase.jsonl" "$W/$c.phase.jsonl"
done
checks=$W/checks.tsv
tamper=$W/tamper.tsv
"$here/check-smoke.sh" "$W" >"$checks" 2>/dev/null
printf 'control\tcase\tverifier_exit\tfailed_checks\tfirst_failure\n' >"$tamper"
while IFS=$'\t' read -r name c how expr; do
  case "$name" in '' | '#'*) continue ;; esac
  src=$W/$c.receipt.json
  [ "$c" = inspect-alice ] && src=$W/inspect-alice.out
  out=$W/tamper-$name.json
  if [ "$how" = jq ]; then jq -c "$expr" "$src" >"$out"; else sed -E "$expr" "$src" >"$out"; fi
  if cmp -s "$src" "$out" && [ "$name" != untouched-copy ]; then
    echo "CONTROL-NOT-APPLIED $name" >&2
    printf '%s\t%s\tNOT-APPLIED\t\t\n' "$name" "$c" >>"$tamper"
    continue
  fi
  res=$(RECEIPT_OVERRIDE=$out "$here/check-smoke.sh" "$W" "$c" 2>/dev/null)
  code=$?
  failed=$(printf '%s\n' "$res" | awk -F'\t' '$3!="PASS"{print $2}' | paste -sd'|')
  first=$(printf '%s\n' "$res" | awk -F'\t' '$3!="PASS"{print $4; exit}')
  printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$c" "$code" "$failed" "$first" >>"$tamper"
done <"$here/controls.def"
status=0
if [ "$mode" = --write ]; then
  cp "$checks" "$here/checks.tsv"
  cp "$tamper" "$here/tamper-controls.tsv"
else
  diff -u "$here/checks.tsv" "$checks" >"$W/checks.diff" || {
    echo "checks.tsv differs from the replay:"
    cat "$W/checks.diff"
    status=1
  }
  diff -u "$here/tamper-controls.tsv" "$tamper" >"$W/tamper.diff" || {
    echo "tamper-controls.tsv differs from the replay:"
    cat "$W/tamper.diff"
    status=1
  }
fi
passed=$(awk -F'\t' '$3=="PASS"' "$checks" | wc -l)
total=$(wc -l <"$checks")
edits=$(awk -F'\t' 'NR>1 && $1!="untouched-copy"' "$tamper" | wc -l)
rejected=$(awk -F'\t' 'NR>1 && $1!="untouched-copy" && $3!="NOT-APPLIED" && $3!=0 && $4!=""' "$tamper" | wc -l)
untouched=$(awk -F'\t' '$1=="untouched-copy"{print $3}' "$tamper")
echo "$(basename "$D"): checks passed $passed of $total; edits $edits, rejected $rejected (untouched copy exit ${untouched:-none}, excluded); tables $([ $status = 0 ] && echo identical || echo DIFFER)"
exit $status
