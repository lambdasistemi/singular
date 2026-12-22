#!/usr/bin/env bash
# Another package cannot change what a provider address shows (#903).
#
# The defining module is compiled with modules outside its package. Reading an
# address must compile; updating either of its two texts, and building one with
# the constructor, must be refused for that reason. The same refused modules
# must compile against a scratch copy that exports the two as record fields, so
# their refusal is the module's doing and not a fault of their own.
#
# Usage: tools/provider_address_sealed.sh REPO-ROOT -- GHC-FLAGS...
# GHC-FLAGS name the package databases and dependencies of the real module.
set -euo pipefail

root=$1
shift
[ "${1:-}" = "--" ] && shift
ghc_flags=("$@")
source="$root/offchain/singular-ledger-provider/src/Singular/Registry/ProviderAddress.hs"
fixtures="$root/offchain/provider-address-control"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

[ -f "$source" ] || {
  echo "SETUP-FAIL: no $source" >&2
  exit 2
}

declare -A refusal=(
  [ByUpdateOfShown]='Not in scope: record field .shownAddress.'
  [ByUpdateOfGiven]='Not in scope: record field .addressAsGiven.'
  [ByConstructor]='term-level use of the type constructor .ProviderAddress.'
)

mkdir -p "$scratch/real/Singular/Registry" "$scratch/broken/Singular/Registry" \
  "$scratch/fixtures"
cp "$source" "$scratch/real/Singular/Registry/ProviderAddress.hs"
cp "$fixtures"/*.hs "$scratch/fixtures/"

compile() {
  local tree=$1 fixture=$2
  ghc -fno-code -package-env - -outputdir "$scratch/out-$tree-$fixture" \
    -i"$scratch/$tree" "$scratch/fixtures/$fixture.hs" "${ghc_flags[@]}" \
    >"$scratch/$tree-$fixture.log" 2>&1
}

if ! compile real ByReading; then
  cat "$scratch/real-ByReading.log" >&2
  echo "SETUP-FAIL: reading an address does not compile; refusals would say nothing" >&2
  exit 2
fi
echo "control reading: compiles against the real module"

status=0
for forgery in ByUpdateOfShown ByUpdateOfGiven ByConstructor; do
  if compile real "$forgery"; then
    echo "FAIL provider-address-sealed: $forgery compiles" >&2
    status=1
  elif grep -qE "${refusal[$forgery]}" "$scratch/real-$forgery.log"; then
    echo "refused $forgery: $(grep -m1 -oE "${refusal[$forgery]}" "$scratch/real-$forgery.log")"
  else
    cat "$scratch/real-$forgery.log" >&2
    echo "FAIL provider-address-sealed: $forgery refused for a different reason" >&2
    status=1
  fi
done
[ "$status" -eq 0 ] || exit 1

# The scratch copy: the two texts as exported record fields.
sed -e 's/^    ( ProviderAddress$/    ( ProviderAddress (..)/' \
  -e '/^    , addressAsGiven$/d' -e '/^    , shownAddress$/d' \
  -e 's/^data ProviderAddress = ProviderAddress String String$/data ProviderAddress = ProviderAddress {addressAsGiven :: String, shownAddress :: String}/' \
  -e '/^addressAsGiven /d' -e '/^shownAddress /d' \
  "$source" >"$scratch/broken/Singular/Registry/ProviderAddress.hs"
grep -q '^data ProviderAddress = ProviderAddress {' \
  "$scratch/broken/Singular/Registry/ProviderAddress.hs" || {
  echo "SETUP-FAIL: the record fields did not apply to the scratch copy" >&2
  exit 2
}
for forgery in ByUpdateOfShown ByUpdateOfGiven ByConstructor; do
  if compile broken "$forgery"; then
    echo "control $forgery: compiles once the texts are exported fields"
  else
    cat "$scratch/broken-$forgery.log" >&2
    echo "FAIL provider-address-sealed: $forgery does not compile even against exported fields; its refusal proves nothing" >&2
    status=1
  fi
done
[ "$status" -eq 0 ] || exit 1
echo "PASS provider-address-sealed: no other package changes what an address shows"
