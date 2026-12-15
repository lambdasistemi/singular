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

strip() { sed -e 's/[[:space:]]*$//'; }

# The row of the program's own --version is not part of the tree: a mounted
# tree is a command of a program, which states its own version, and the
# reference is not stamped. Its paragraph is left out of both pages.
without_version_row() {
  awk -v RS="" -v ORS="\n\n" '$0 !~ /switch: --version/'
}

compared=0
failures=0

page_filter() {
  if [ -z "$1" ]; then without_version_row; else cat; fi
}

# compare PATH-WORDS...: one page of the tree, and below it. The page of the
# reference is read once and its status is looked at: a page that cannot be
# read is a failure, never an empty list of commands.
compare() {
  local label="${*:-}"
  local theirs_page ours_page sub
  if ! theirs_page=$("$cwt" "$@" --help 2>"$scratch/cwt.err"); then
    echo "setup: cwt $label --help failed" >&2
    cat "$scratch/cwt.err" >&2
    failures=$((failures + 1))
    return
  fi
  if ! ours_page=$("$singular" wallet "$@" --help 2>"$scratch/singular.err"); then
    echo "refused: singular wallet $label --help does not answer" >&2
    failures=$((failures + 1))
    return
  fi
  seen+=("$label")
  compared=$((compared + 1))
  # only the overview of the tree may differ by the program's version row; the
  # pages of the commands are compared as they are
  printf "%s\n" "$theirs_page" | page_filter "$label" | strip >"$scratch/theirs"
  printf "%s\n" "$ours_page" | sed -e "s/singular wallet/cwt/g" | page_filter "$label" | strip >"$scratch/ours"
  if ! diff -u "$scratch/theirs" "$scratch/ours" >"$scratch/diff"; then
    echo "differs: singular wallet $label --help is not cwt $label --help" >&2
    cat "$scratch/diff" >&2
    failures=$((failures + 1))
  fi
  while read -r sub; do
    [ -n "$sub" ] || continue
    compare "$@" "$sub"
  done <<<"$(printf "%s\n" "$theirs_page" | commands_of)"
}

seen=()
compare
# the pages the tree is known to have must all have been reached
for required in "" seal sign-tx "bundle" "bundle check" create address sign submit send; do
  found=no
  for page in "${seen[@]}"; do [ "$page" = "$required" ] && found=yes; done
  if [ "$found" = no ]; then
    echo "setup: the page of '$required' was not discovered from cwt" >&2
    failures=$((failures + 1))
  fi
done
# the program names the wallet library it embeds, and the commit is the one
# the project pins: a missing stamp is a failure
pinned=$(awk '/location: https:\/\/github.com\/lambdasistemi\/cardano-wallet-tools/ { getline; print $2 }' "$root/offchain/cabal.project")
if ! [[ "$pinned" =~ ^[0-9a-f]{40}$ ]]; then
  echo "setup: no pinned cardano-wallet-tools commit in offchain/cabal.project" >&2
  exit 2
fi
identity=$("$singular" --version | sed -n 2p)
if ! [[ "$identity" =~ ^cardano-wallet-tools\ [0-9]+\.[0-9]+\.[0-9]+-commit-$pinned$ ]]; then
  echo "refused: singular --version does not name the wallet library at the pinned commit $pinned: '$identity'" >&2
  failures=$((failures + 1))
fi
if [ "$compared" -lt 8 ]; then
  echo "setup: only $compared pages were discovered from cwt; the tree has at least 8" >&2
  exit 2
fi
if [ "$failures" -ne 0 ]; then
  echo "wallet help equality: $failures of $compared pages failed" >&2
  exit 1
fi
echo "wallet help equality: $compared pages equal"
