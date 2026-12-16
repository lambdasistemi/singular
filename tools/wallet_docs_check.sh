#!/usr/bin/env bash
# The wallet page of the documentation is the page cardano-wallet-tools renders
# for its own tree with the words `singular wallet` for the invocation, included
# unchanged. This check fails when docs/wallet.md differs from what the built
# `wallet-docs` prints, and proves it can fail: a copy of the page with one
# line removed must be found different.
#
# usage: wallet_docs_check.sh REPOSITORY_ROOT
#        WALLET_DOCS=/path/to/wallet-docs overrides the program.
set -euo pipefail

root=${1:?usage: wallet_docs_check.sh REPOSITORY_ROOT}
program=${WALLET_DOCS:-$(nix build --quiet --no-link --print-out-paths "$root/offchain#wallet-docs")/bin/wallet-docs}
page="$root/docs/wallet.md"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

"$program" >"$scratch/generated"

if ! diff -u "$page" "$scratch/generated" >"$scratch/difference"; then
  echo "docs/wallet.md is not the page of the mounted wallet tree:" >&2
  head -n 40 "$scratch/difference" >&2
  echo "regenerate it with: wallet-docs > docs/wallet.md" >&2
  exit 1
fi

# control: the same comparison finds a page with a line gone
sed '10d' "$page" >"$scratch/damaged"
if diff -q "$scratch/damaged" "$scratch/generated" >/dev/null; then
  echo "control failed: a page with a line removed compares equal to the generated page" >&2
  exit 1
fi

echo "wallet-docs-check: docs/wallet.md is the page of the mounted wallet tree"
