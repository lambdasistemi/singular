#!/usr/bin/env bash
# The wallet commands of `singular` are the wallet command tree of
# cardano-wallet-tools, mounted unchanged: for every command of the tree,
# `singular wallet <command> --help` equals `cwt <command> --help` once the
# invocation is replaced. The commands are discovered from `cwt` itself, one
# level at a time, so a command the library adds is compared without an edit
# here. Padding at the end of a line follows the width of the invocation and
# is not compared.
#
# Refused, each by name: a page that differs (the difference is printed), a
# command `singular wallet` does not answer, and an empty discovery, which is
# a setup failure and never a pass.
#
# Usage: tools/wallet_help_equality.sh [repo-root]
#        SINGULAR=/path/to/singular CWT=/path/to/cwt override the binaries,
#        which are otherwise built from the repository's offchain flake.
set -euo pipefail

root=${1:-$PWD}
singular=${SINGULAR:-}
cwt=${CWT:-}
if [ -z "$singular" ]; then
  singular="$(nix build --quiet --no-link --print-out-paths "$root/offchain#singular")/bin/singular"
fi
if [ -z "$cwt" ]; then
  cwt="$(nix build --quiet --no-link --print-out-paths "$root/offchain#cwt")/bin/cwt"
fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# the words naming the commands a page lists, one per line
commands_of() {
  awk '
    /^[A-Za-z].*[Cc]ommands?:?[[:space:]]*$/ { inside = 1; next }
    inside && /^[^[:space:]]/ { inside = 0 }
    inside && /^  [a-z][a-z0-9-]*([[:space:]]|$)/ { print $1 }
  '
}

strip() { sed -e 's/[[:space:]]*$//' ; }

compared=0
failures=0

# compare PATH-WORDS...: one page of the tree, and below it
compare() {
  local label="${*:-}"
  local ours theirs
  ours="$scratch/ours"
  theirs="$scratch/theirs"
  if ! "$cwt" "$@" --help 2>"$scratch/cwt.err" | strip >"$theirs"; then
    echo "setup: cwt $label --help failed" >&2
    failures=$((failures + 1))
    return
  fi
  if ! "$singular" wallet "$@" --help 2>"$scratch/singular.err" |
    sed -e 's/singular wallet/cwt/g' | strip >"$ours"; then
    echo "refused: singular wallet $label --help does not answer" >&2
    failures=$((failures + 1))
    return
  fi
  compared=$((compared + 1))
  if ! diff -u "$theirs" "$ours" >"$scratch/diff"; then
    echo "differs: singular wallet $label --help is not cwt $label --help" >&2
    cat "$scratch/diff" >&2
    failures=$((failures + 1))
  fi
  local sub
  while read -r sub; do
    [ -n "$sub" ] || continue
    compare "$@" "$sub"
  done < <("$cwt" "$@" --help | commands_of)
}

compare
if [ "$compared" -lt 8 ]; then
  echo "setup: only $compared pages were discovered from cwt; the tree has at least 8" >&2
  exit 2
fi
if [ "$failures" -ne 0 ]; then
  echo "wallet help equality: $failures of $compared pages failed" >&2
  exit 1
fi
echo "wallet help equality: $compared pages equal"
