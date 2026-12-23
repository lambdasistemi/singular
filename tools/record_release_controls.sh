#!/usr/bin/env bash
# The controls of tools/record_release.sh: it records a release from assets made
# of this tree's compiled blueprint, and refuses each bad set of them, leaving
# the tree as it was.
#
# Obligation: runs in the release check job.
#
# Usage: tools/record_release_controls.sh --blueprint FILE --published ARCHIVE [REPO-ROOT]
# It works on a copy of the tracked files of REPO-ROOT, whose history holds the
# commit a person recorded v3.1.0 in; ARCHIVE is that release's published
# on-chain archive.
set -euo pipefail

[ "${1:-}" = "--blueprint" ] && [ "${3:-}" = "--published" ] && [ "$#" -ge 4 ] || {
  echo 'usage: record_release_controls.sh --blueprint FILE --published ARCHIVE [REPO-ROOT]' >&2
  exit 64
}
blueprint=$(realpath "$2")
published=$(realpath "$4")
root=$(realpath "${5:-.}")
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

tree=$scratch/tree
mkdir "$tree" "$scratch/before"
(cd "$root" && git ls-files -z | xargs -0 cp --parents -t "$tree")
script=$tree/tools/record_release.sh
table=$tree/offchain/singular-ledger-provider/data/contracts/state-contracts.json
rows=$tree/docs/compatibility.rows.json
page=$tree/docs/compatibility.md

# The newest recorded release is taken out of the copy, so there is one to record.
release=$(jq -er '[.applications[]."singular-releases"[]]
  | max_by(ltrimstr("v") | split(".") | map(tonumber))' "$table")
jq --arg release "$release" '
  .applications |= map(."singular-releases" -= [$release]
    | ."application-releases" -= [$release])
  | del(.archives[$release])' "$table" >"$scratch/without.json"
cp "$scratch/without.json" "$table"
python3 "$tree/tools/compatibility_record.py" --write --root "$tree" --blueprint "$blueprint"
cp "$table" "$rows" "$page" "$scratch/before/"

restore() {
  cp "$scratch/before/state-contracts.json" "$table"
  cp "$scratch/before/compatibility.rows.json" "$rows"
  cp "$scratch/before/compatibility.md" "$page"
}
files() { sha256sum "$table" "$rows" "$page"; }

name=singular-onchain-${release#v}.tar.gz
tagged=0000000000000000000000000000000000000001
other=0000000000000000000000000000000000000002

# assets DIRECTORY STATED [NAMED] : what a download gives, for an archive that
# states the commit STATED, of a tag that names the commit NAMED
assets() {
  local dir=$1 stated=$2 named=${3:-$tagged} sum
  rm -rf "$dir" "$dir.pack"
  mkdir -p "$dir" "$dir.pack/onchain"
  cp "$blueprint" "$dir.pack/onchain/plutus.json"
  cp "$tree/applications/open-datum/onchain/aiken.toml" "$dir.pack/onchain/"
  printf '%s\n' "$stated" >"$dir.pack/RELEASE-COMMIT"
  tar -czf "$dir/$name" -C "$dir.pack" .
  sum=$(sha256sum "$dir/$name" | cut -d' ' -f1)
  printf '%s  %s\n' "$sum" "$name" >"$dir/SHA256SUMS"
  printf 'sha256:%s\n' "$sum" >"$dir/digest"
  printf '%s\n' "$named" >"$dir/commit"
}

# record SCRIPT ASSETS : run it on the copy, what it says in $scratch/said
record() {
  bash "$1" --blueprint "$blueprint" --root "$tree" --assets "$2" "$release" \
    >"$scratch/said" 2>&1
}

failures=0
fail() {
  echo "FAIL $*"
  failures=$((failures + 1))
}

# refusal SCRIPT ASSETS SENTENCE : succeeds when SCRIPT refuses with SENTENCE
# and leaves the tree as it was, and otherwise says what it did
refusal() {
  local before
  before=$(files)
  if record "$1" "$2"; then
    echo "accepted it"
    return 1
  fi
  grep -qF -- "$3" "$scratch/said" || {
    echo "refused for another reason: $(tail -n 3 "$scratch/said")"
    return 1
  }
  [ "$(files)" = "$before" ] || {
    echo "refused and left the tree changed"
    return 1
  }
}
# expect LABEL ASSETS SENTENCE
expect() {
  local why
  if why=$(refusal "$script" "$2" "$3"); then
    echo "refused: $1"
  else
    fail "$1: $why"
  fi
}

good=$scratch/good
assets "$good" "$tagged"
if record "$script" "$good"; then
  sum=$(sha256sum "$good/$name" | cut -d' ' -f1)
  jq -e --arg release "$release" --arg sum "$sum" '
    .archives[$release] == $sum
    and ([.applications[] | select((."singular-releases" | index($release))
      and (."application-releases" | index($release)))] | length) == 1' \
    "$table" >/dev/null || fail "recorded: the table does not hold $release"
  python3 "$tree/tools/compatibility_record.py" --check --root "$tree" --blueprint "$blueprint" \
    || fail "recorded: the compatibility record does not follow the table"
  echo "recorded: $release"
else
  cat "$scratch/said"
  fail "recorded: the good assets are refused"
fi
policy=$(jq -r --arg release "$release" \
  '.applications[] | select(."singular-releases" | index($release)) | ."state-policy"' "$table")
[ -n "$policy" ] || fail "no row took $release: the controls below say nothing"

before=$(files)
record "$script" "$good" || fail "a second run is refused: $(tail -n 3 "$scratch/said")"
[ "$(files)" = "$before" ] || fail "a second run changes the tree"
echo "a second run changes nothing"

assets "$scratch/recorded" "$other" "$other"
expect "another archive for a recorded release" "$scratch/recorded" "does not take $release"

restore
assets "$scratch/flipped" "$tagged"
printf 'x' >>"$scratch/flipped/$name"
expect "a changed archive" "$scratch/flipped" "differs from the digest of release"

assets "$scratch/sums" "$tagged"
printf '%064d  %s\n' 0 "$name" >"$scratch/sums/SHA256SUMS"
expect "another SHA256SUMS line" "$scratch/sums" "differs from its SHA256SUMS line"

assets "$scratch/missing" "$tagged"
rm "$scratch/missing/$name"
expect "no archive" "$scratch/missing" "$name is missing"

assets "$scratch/commit" "$other"
expect "an archive of another commit" "$scratch/commit" "states commit $other"

jq --arg policy "$policy" '.applications |= map(select(."state-policy" != $policy))' \
  "$table" >"$scratch/unheld.json"
cp "$scratch/unheld.json" "$table"
expect "a state policy the table does not hold" "$good" "a person decides a new row"

# The control above must be able to fail: the same, on a copy of the script
# without that refusal, has to find it accepted or refused for something else.
planted=$scratch/planted.sh
sed '/^same_policies || refuse /d' "$script" >"$planted"
if cmp -s "$script" "$planted"; then
  fail "the planted copy is the script itself"
elif why=$(refusal "$planted" "$good" "a person decides a new row"); then
  fail "the new-row control does not see its refusal removed"
else
  echo "the new-row control sees its refusal removed: ${why%%:*}"
fi

# What a person wrote for a published release is what the script writes: on the
# tree the person started from, with that release's own archive and blueprint,
# the three files come out byte for byte as committed.
recorded=87158889c
history=$scratch/history
mkdir "$history" "$scratch/v3.1.0"
git -C "$root" archive "$recorded~1" | tar -x -C "$history"
cp "$root/tools/record_release.sh" "$history/tools/"
cp "$published" "$scratch/v3.1.0/singular-onchain-3.1.0.tar.gz"
sum=$(sha256sum "$published" | cut -d' ' -f1)
printf '%s  %s\n' "$sum" singular-onchain-3.1.0.tar.gz >"$scratch/v3.1.0/SHA256SUMS"
printf 'sha256:%s\n' "$sum" >"$scratch/v3.1.0/digest"
# the commit tag v3.1.0 names
printf '%s\n' 668b7ac3cbee5afc4bc845b486d0529efaad0d1f >"$scratch/v3.1.0/commit"
tar -xzf "$published" -O ./onchain/plutus.json >"$scratch/published-blueprint.json"
if bash "$history/tools/record_release.sh" --blueprint "$scratch/published-blueprint.json" \
  --root "$history" --assets "$scratch/v3.1.0" v3.1.0 >"$scratch/said" 2>&1; then
  same=0
  for file in offchain/singular-ledger-provider/data/contracts/state-contracts.json \
    docs/compatibility.rows.json docs/compatibility.md; do
    if git -C "$root" show "$recorded:$file" | cmp -s - "$history/$file"; then
      same=$((same + 1))
    else
      fail "v3.1.0: $file differs from what was recorded by hand"
    fi
  done
  [ "$same" -ne 3 ] || echo "v3.1.0: the three files as they were recorded by hand"
else
  tail -n 5 "$scratch/said"
  fail "v3.1.0: the published release is refused"
fi

[ "$failures" -eq 0 ] || exit 1
echo "PASS record-release controls"
