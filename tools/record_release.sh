#!/usr/bin/env bash
# Record a published release in the packaged contract table, whole or not at all.
#
# Obligation: tools/record_release_controls.sh runs in the release check job, and
# the release pull request runs this script (sync-cabal-version.yml).
#
# Usage: tools/record_release.sh --blueprint FILE [--root DIR] [--assets DIR]
#          (TAG | --from-base REF)
# TAG is a published release (vX.Y.Z). --from-base reads it instead from the
# release manifest of REF, which on a release pull request names the release
# before the one being cut. FILE is the compiled deployment blueprint of this
# tree, for the compatibility record. Without --assets the release is
# downloaded; with it DIR holds what a download gives: the on-chain archive,
# SHA256SUMS, digest (the release's own sha256 of the archive) and commit (the
# commit the tag names).
#
# It refuses, leaving the tree as it was, when: one of the four is missing; the
# archive's sha256 differs from the release's digest or from its SHA256SUMS
# line; the archive is not of the tag's commit; the archive does not package the
# open-datum application at the release's version; the archive recorded for this
# release was another; or the release carries a state policy the table does not
# hold, which a person decides. A release already recorded changes nothing.
#
# Nothing in the downloaded archive is executed: it is unpacked into an empty
# directory and read.
set -euo pipefail

repository=lambdasistemi/singular

usage() {
  echo 'usage: record_release.sh --blueprint FILE [--root DIR] [--assets DIR] (TAG | --from-base REF)' >&2
  exit 64
}

refuse() {
  echo "REFUSED: $*" >&2
  exit 1
}

blueprint=''
root=.
assets=''
tag=''
base=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --blueprint | --root | --assets | --from-base)
      [ "$#" -ge 2 ] || usage
      case "$1" in
        --blueprint) blueprint=$2 ;;
        --root) root=$2 ;;
        --assets) assets=$2 ;;
        --from-base) base=$2 ;;
      esac
      shift 2
      ;;
    -*) usage ;;
    *)
      [ -z "$tag" ] || usage
      tag=$1
      shift
      ;;
  esac
done
[ -n "$blueprint" ] || usage
blueprint=$(realpath "$blueprint")
root=$(realpath "$root")
[ -z "$assets" ] || assets=$(realpath "$assets")
if [ -n "$base" ]; then
  [ -z "$tag" ] || usage
  tag=v$(git -C "$root" show "$base:.release-please-manifest.json" | jq -er '."."')
fi
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || refuse "not a release tag: '$tag'"

table=$root/offchain/singular-ledger-provider/data/contracts/state-contracts.json
rows=$root/docs/compatibility.rows.json
page=$root/docs/compatibility.md
name=singular-onchain-${tag#v}.tar.gz

scratch=$(mktemp -d)
changing=0
finish() {
  if [ "$changing" = 1 ]; then
    cp "$scratch/before/table.json" "$table"
    cp "$scratch/before/rows.json" "$rows"
    cp "$scratch/before/page.md" "$page"
  fi
  rm -rf "$scratch"
}
trap finish EXIT

if [ -z "$assets" ]; then
  assets=$scratch/assets
  mkdir "$assets"
  gh release download "$tag" --repo "$repository" --dir "$assets" \
    --pattern "$name" --pattern SHA256SUMS \
    || refuse "$tag has no published release with $name and SHA256SUMS"
  gh api "repos/$repository/releases/tags/$tag" \
    --jq ".assets[] | select(.name == \"$name\") | .digest" >"$assets/digest" \
    || refuse "the digest of $name in release $tag cannot be read"
  gh api "repos/$repository/commits/$tag" --jq .sha >"$assets/commit" \
    || refuse "the commit of tag $tag cannot be read"
fi
for file in "$name" SHA256SUMS digest commit; do
  [ -s "$assets/$file" ] || refuse "$tag: $file is missing"
done

sum=$(sha256sum "$assets/$name" | cut -d' ' -f1)
[ "sha256:$sum" = "$(cat "$assets/digest")" ] \
  || refuse "$name differs from the digest of release $tag"
listed=$(awk -v name="$name" '$2 == name || $2 == "*" name { print $1 }' "$assets/SHA256SUMS")
[ "$sum" = "$listed" ] || refuse "$name differs from its SHA256SUMS line"

mkdir "$scratch/archive"
tar -xzf "$assets/$name" -C "$scratch/archive"
stated=$(cat "$scratch/archive/RELEASE-COMMIT" 2>/dev/null || echo nothing)
[ "$stated" = "$(cat "$assets/commit")" ] \
  || refuse "$name states commit $stated, and $tag names $(cat "$assets/commit")"

# The table names the tag as the application's release too, so the archive has to
# package the application at that version.
manifest=$scratch/archive/applications/open-datum/offchain/open-datum.cabal
[ -f "$manifest" ] || refuse "$name carries no open-datum package manifest"
packaged=$(awk '/^name:/ { name = $2 } /^version:/ { version = $2 } END { print name " " version }' "$manifest")
[ "$packaged" = "open-datum ${tag#v}.0" ] \
  || refuse "$name packages $packaged, and $tag is open-datum ${tag#v}.0"

# The row is made on a copy of the table and looked at before the tree is touched.
cp "$table" "$scratch/table.json"
bash "$root/tools/fill_contract_table.sh" --table "$scratch/table.json" \
  --state-blueprint "$scratch/archive/onchain/plutus.json" \
  --application-blueprint "$scratch/archive/onchain/plutus.json" \
  --state-title singular_state.singular_state.spend \
  --policy-title open_datum_requests.open_datum_requests.mint \
  --script-title open_datum_requests.open_datum_requests.spend \
  --project "$scratch/archive/onchain" \
  --singular-release "$tag" --application-release "$tag" \
  --archive "$assets/$name" \
  || refuse "the contract table does not take $tag"

policies() { jq -r '[(.applications // [])[]."state-policy"] | sort | .[]' "$1"; }
same_policies() { [ "$(policies "$table")" = "$(policies "$scratch/table.json")" ]; }
same_policies || refuse "$tag carries a state policy the table does not hold; a person decides a new row"

mkdir "$scratch/before"
cp "$table" "$scratch/before/table.json"
cp "$rows" "$scratch/before/rows.json"
cp "$page" "$scratch/before/page.md"
changing=1
cp "$scratch/table.json" "$table"
python3 "$root/tools/compatibility_record.py" --write --root "$root" --blueprint "$blueprint" \
  || refuse "the compatibility record cannot be rebuilt with $tag"
changing=0
echo "recorded $tag"
