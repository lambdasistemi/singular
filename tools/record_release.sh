#!/usr/bin/env bash
# Record a release in the packaged contract table. Nothing is refused yet.
#
# Obligation: tools/record_release_controls.sh runs in the release check job.
#
# Usage: tools/record_release.sh --blueprint FILE --root DIR --assets DIR TAG
set -euo pipefail

[ "$#" -eq 7 ] || {
  echo 'usage: record_release.sh --blueprint FILE --root DIR --assets DIR TAG' >&2
  exit 64
}
blueprint=$2
root=$4
assets=$6
tag=$7
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

archive=$assets/singular-onchain-${tag#v}.tar.gz
tar -xzf "$archive" -C "$scratch"
bash "$root/tools/fill_contract_table.sh" \
  --table "$root/offchain/singular-ledger-provider/data/contracts/state-contracts.json" \
  --state-blueprint "$scratch/onchain/plutus.json" \
  --application-blueprint "$scratch/onchain/plutus.json" \
  --state-title singular_state.singular_state.spend \
  --policy-title open_datum_requests.open_datum_requests.mint \
  --script-title open_datum_requests.open_datum_requests.spend \
  --project "$scratch/onchain" \
  --singular-release "$tag" --application-release "$tag" \
  --archive "$archive"
python3 "$root/tools/compatibility_record.py" --write --root "$root" --blueprint "$blueprint"
