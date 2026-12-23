#!/usr/bin/env bash
# The controls of tools/record_release.sh: it records a release from a download,
# in the row of the state policy the downloaded archive carries, and refuses
# each bad download, leaving the whole tree as it was.
#
# Obligation: runs in the release check job.
#
# Usage: tools/record_release_controls.sh --blueprint FILE --published ARCHIVE [REPO-ROOT]
# It works on copies of the tracked files of REPO-ROOT, one for each case.
# REPO-ROOT's history holds the commit a person recorded v3.1.0 in; ARCHIVE is
# that release's published on-chain archive.
#
# Exit 1: a control failed. Exit 2: a control could not be set up, or the
# recorder stopped without recording or refusing; nothing is concluded then.
set -Eeuo pipefail

setup_failed() {
  echo "SETUP-FAIL: $*" >&2
  exit 2
}
trap 'setup_failed "controls line $LINENO"' ERR

# A tool this environment does not have is a setup failure wherever it is
# called from: inside a condition its absence reads as an answer, and in the
# recorder, run as a child, it could read as a refusal.
exec 3>&2
export controls_pid=$$
trap 'setup_failed "a tool is missing from this environment"' USR1
command_not_found_handle() {
  echo "SETUP-FAIL: missing tool: $1" >&3
  kill -s USR1 "$controls_pid"
  return 127
}
export -f command_not_found_handle

[ "${1:-}" = "--blueprint" ] && [ "${3:-}" = "--published" ] && [ "$#" -ge 4 ] || {
  echo 'usage: record_release_controls.sh --blueprint FILE --published ARCHIVE [REPO-ROOT]' >&2
  exit 64
}
blueprint=$(realpath "$2")
published=$(realpath "$4")
root=$(realpath "${5:-.}")
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

table=offchain/singular-ledger-provider/data/contracts/state-contracts.json
files=("$table" docs/compatibility.rows.json docs/compatibility.md)
tagged=0000000000000000000000000000000000000001
other=0000000000000000000000000000000000000002

# The tree every case starts from: this one with the newest recorded release
# taken out, so there is one to record.
base=$scratch/base
mkdir "$base"
(cd "$root" && git ls-files -z | xargs -0 cp --parents -t "$base")
release=$(jq -er '[.applications[]."singular-releases"[]]
  | max_by(ltrimstr("v") | split(".") | map(tonumber))' "$base/$table")
jq --arg release "$release" '
  .applications |= map(."singular-releases" -= [$release]
    | ."application-releases" -= [$release])
  | del(.archives[$release])' "$base/$table" >"$scratch/without.json"
cp "$scratch/without.json" "$base/$table"
python3 "$base/tools/compatibility_record.py" --write --root "$base" --blueprint "$blueprint"
name=singular-onchain-${release#v}.tar.gz

# fresh ORIGIN : a new copy of ORIGIN, so that no case sees what another did
fresh() {
  local copy
  copy=$(mktemp -d "$scratch/case.XXXXXX")
  cp -a "$1/." "$copy/"
  echo "$copy"
}

# every file of a tree, with its kind, mode and content
snapshot() {
  (cd "$1" && find . -printf '%y %m %l %p\n' | LC_ALL=C sort \
    && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum)
}

# the state policy an on-chain blueprint carries, read without the recorder
policy_of() {
  jq -er '[.validators[] | select(.title == "singular_state.singular_state.spend") | .hash]
    | if length == 1 then .[0] else error("not one state validator") end' "$1"
}

# assets DIRECTORY STATED BLUEPRINT [NAMED [PACKAGED]] : what a download gives,
# for an archive that carries BLUEPRINT, states the commit STATED and packages
# the application at version PACKAGED (no package manifest when empty), of a tag
# that names the commit NAMED
assets() {
  local dir=$1 stated=$2 carried=$3 named=${4:-$tagged} sum
  local packaged=${5-${release#v}.0}
  local application=$dir.pack/applications/open-datum/offchain
  mkdir -p "$dir" "$dir.pack/onchain"
  if [ -n "$packaged" ]; then
    mkdir -p "$application"
    printf 'cabal-version: 3.4\nname:          open-datum\nversion:       %s\n' \
      "$packaged" >"$application/open-datum.cabal"
  fi
  cp "$carried" "$dir.pack/onchain/plutus.json"
  cp "$base/applications/open-datum/onchain/aiken.toml" "$dir.pack/onchain/"
  printf '%s\n' "$stated" >"$dir.pack/RELEASE-COMMIT"
  tar -czf "$dir/$name" -C "$dir.pack" .
  sum=$(sha256sum "$dir/$name" | cut -d' ' -f1)
  printf '%s  %s\n' "$sum" "$name" >"$dir/SHA256SUMS"
  printf 'sha256:%s\n' "$sum" >"$dir/digest"
  printf '%s\n' "$named" >"$dir/commit"
}

# record TREE BLUEPRINT ASSETS RELEASE : run TREE's recorder on TREE; what it
# says is in $scratch/said and its status in $code
record() {
  code=0
  bash "$1/tools/record_release.sh" --blueprint "$2" --root "$1" --assets "$3" "$4" \
    >"$scratch/said" 2>&1 || code=$?
}
said() { tail -n 3 "$scratch/said"; }
# a refusal is the recorder saying so; any other stop says nothing about it
refused() { [ "$code" = 1 ] && grep -q '^REFUSED: ' "$scratch/said"; }
# must_record LABEL : the run just made has to have recorded
must_record() {
  [ "$code" != 0 ] || return 0
  refused || setup_failed "$1: the recorder stopped without refusing: $(said)"
  fail "$1: refused: $(said)"
  exit 1
}

failures=0
fail() {
  echo "FAIL $*"
  failures=$((failures + 1))
}

# expect_refusal LABEL ORIGIN ASSETS SENTENCE
expect_refusal() {
  local label=$1 tree before after
  tree=$(fresh "$2")
  before=$(snapshot "$tree")
  record "$tree" "$blueprint" "$3" "$release"
  if [ "$code" = 0 ]; then
    fail "$label: accepted it"
    return
  fi
  refused || setup_failed "$label: the recorder stopped without refusing: $(said)"
  if ! grep -qF -- "$4" "$scratch/said"; then
    fail "$label: refused for another reason: $(said)"
    return
  fi
  after=$(snapshot "$tree")
  if [ "$after" != "$before" ]; then
    fail "$label: refused and changed the tree: $(diff <(echo "$before") <(echo "$after") | grep '^[<>]' | head -n 3 || true)"
    return
  fi
  echo "refused: $label"
}

# holds TREE POLICY : the row of the state policy POLICY, and no other, holds the
# release
holds() {
  jq -e --arg release "$release" --arg policy "$2" '
    [.applications[] | select((."singular-releases" | index($release))
      or (."application-releases" | index($release)))] as $rows
    | ($rows | length) == 1 and $rows[0]."state-policy" == $policy
      and ($rows[0]."singular-releases" | index($release)) != null
      and ($rows[0]."application-releases" | index($release)) != null' "$1/$table" >/dev/null
}

good=$scratch/good
assets "$good" "$tagged" "$blueprint"
policy=$(policy_of "$good.pack/onchain/plutus.json")

tree=$(fresh "$base")
record "$tree" "$blueprint" "$good" "$release"
must_record "recorded"
sum=$(sha256sum "$good/$name" | cut -d' ' -f1)
holds "$tree" "$policy" || fail "recorded: $release is not in the row of the archive's state policy"
[ "$(jq -r --arg release "$release" '.archives[$release]' "$tree/$table")" = "$sum" ] \
  || fail "recorded: the table does not hold the archive's hash"
python3 "$tree/tools/compatibility_record.py" --check --root "$tree" --blueprint "$blueprint" \
  || fail "recorded: the compatibility record does not follow the table"
echo "recorded: $release"
recorded_tree=$scratch/recorded
cp -a "$tree" "$recorded_tree"

tree=$(fresh "$recorded_tree")
before=$(snapshot "$tree")
record "$tree" "$blueprint" "$good" "$release"
must_record "a second run"
if [ "$(snapshot "$tree")" = "$before" ]; then
  echo "a second run changes nothing"
else
  fail "a second run changes the tree"
fi

assets "$scratch/another" "$other" "$blueprint" "$other"
expect_refusal "another archive for a recorded release" "$recorded_tree" "$scratch/another" \
  "archive checksum changed"

assets "$scratch/flipped" "$tagged" "$blueprint"
printf 'x' >>"$scratch/flipped/$name"
expect_refusal "a changed archive" "$base" "$scratch/flipped" "differs from the digest of release"

assets "$scratch/sums" "$tagged" "$blueprint"
printf '%064d  %s\n' 0 "$name" >"$scratch/sums/SHA256SUMS"
expect_refusal "another SHA256SUMS line" "$base" "$scratch/sums" "differs from its SHA256SUMS line"

assets "$scratch/missing" "$tagged" "$blueprint"
rm "$scratch/missing/$name"
expect_refusal "no archive" "$base" "$scratch/missing" "$name is missing"

assets "$scratch/commit" "$other" "$blueprint"
expect_refusal "an archive of another commit" "$base" "$scratch/commit" "states commit $other"

assets "$scratch/unpackaged" "$tagged" "$blueprint" "$tagged" ""
expect_refusal "an archive with no application package" "$base" "$scratch/unpackaged" \
  "carries no open-datum package manifest"

assets "$scratch/behind" "$tagged" "$blueprint" "$tagged" 0.0.1.0
expect_refusal "an application of another version" "$base" "$scratch/behind" "packages open-datum 0.0.1.0"

# An archive whose state program is not this checkout's: the same blueprint with
# another program, the request validator applied to an arbitrary value, in the
# state validator's place. Its policy is one the table does not hold.
(cd "$good.pack/onchain" && aiken blueprint apply -i plutus.json \
  -m open_datum_requests -v open_datum_requests "581c$(printf '%056d' 1)") >"$scratch/applied.json"
jq --slurpfile applied "$scratch/applied.json" '
  ($applied[0].validators[]
    | select(.title == "open_datum_requests.open_datum_requests.spend")) as $program
  | .validators |= map(if .title | startswith("singular_state.singular_state.")
      then .compiledCode = $program.compiledCode | .hash = $program.hash else . end)' \
  "$blueprint" >"$scratch/unheld-blueprint.json"
unheld=$(policy_of "$scratch/unheld-blueprint.json")
[ "$unheld" != "$policy" ] || setup_failed "the other state program has the same policy"
jq -e --arg unheld "$unheld" '[.applications[] | select(."state-policy" == $unheld)] == []' \
  "$base/$table" >/dev/null || setup_failed "the table already holds the other policy"
assets "$scratch/unheld" "$tagged" "$scratch/unheld-blueprint.json"
expect_refusal "an archive with a state policy the table does not hold" "$base" "$scratch/unheld" \
  "a person decides a new row"

# The control above must be able to fail: the recorder without that refusal has
# to record the release in a new row of the archive's policy.
tree=$(fresh "$base")
sed -i '/^same_policies || refuse /d' "$tree/tools/record_release.sh"
if cmp -s "$tree/tools/record_release.sh" "$base/tools/record_release.sh"; then
  fail "the planted copy is the recorder itself"
else
  record "$tree" "$blueprint" "$scratch/unheld" "$release"
  if [ "$code" != 0 ]; then
    refused || setup_failed "the planted recorder stopped without refusing: $(said)"
    fail "the planted recorder is stopped by something else: $(said)"
  elif holds "$tree" "$unheld"; then
    echo "without its refusal the recorder adds a row for the other policy"
  else
    fail "the planted recorder adds no row for the other policy"
  fi
fi

# What a person wrote for a published release is what the recorder writes: on the
# tree the person started from, with that release's own archive and blueprint,
# the three files come out byte for byte as committed.
by_hand=87158889c
history=$scratch/history
mkdir "$history" "$scratch/v3.1.0"
git -C "$root" archive "$by_hand~1" | tar -x -C "$history"
cp "$root/tools/record_release.sh" "$history/tools/"
# the comparison below has to see a difference before anything has run
for file in "${files[@]}"; do
  if git -C "$root" show "$by_hand:$file" | cmp -s - "$history/$file"; then
    fail "v3.1.0: $file is as recorded before anything ran"
  fi
done
cp "$published" "$scratch/v3.1.0/singular-onchain-3.1.0.tar.gz"
sum=$(sha256sum "$published" | cut -d' ' -f1)
printf '%s  %s\n' "$sum" singular-onchain-3.1.0.tar.gz >"$scratch/v3.1.0/SHA256SUMS"
printf 'sha256:%s\n' "$sum" >"$scratch/v3.1.0/digest"
# the commit tag v3.1.0 names
printf '%s\n' 668b7ac3cbee5afc4bc845b486d0529efaad0d1f >"$scratch/v3.1.0/commit"
tar -xzf "$published" -O ./onchain/plutus.json >"$scratch/published-blueprint.json"
record "$history" "$scratch/published-blueprint.json" "$scratch/v3.1.0" v3.1.0
must_record "v3.1.0"
same=0
for file in "${files[@]}"; do
  if git -C "$root" show "$by_hand:$file" | cmp -s - "$history/$file"; then
    same=$((same + 1))
  else
    fail "v3.1.0: $file differs from what was recorded by hand"
  fi
done
[ "$same" -ne 3 ] || echo "v3.1.0: the three files as they were recorded by hand"

[ "$failures" -eq 0 ] || exit 1
echo "PASS record-release controls"
