#!/usr/bin/env bash
# runs-not-cancelled: every concurrency setting of the workflows is the one the
# table below names.
#
# Only a pull request's older run is replaced. A run outside a pull request has
# a group of its own, or waits in a line that keeps every waiting run
# (queue: max): a shared group alone drops the older waiting run even when
# nothing is cancelled. The check does not evaluate expressions: a setting that
# is not literally the table's is refused, so a change of one is a change of
# the table, where it is read.
#
# usage: check_runs_not_cancelled.sh [--self-test] REPOSITORY_ROOT
#
# the table and the controls hold workflow expressions, ${{ ... }}, literally
# shellcheck disable=SC2016
set -euo pipefail

self_test=no
if [ "${1:-}" = "--self-test" ]; then
  self_test=yes
  shift
fi
root=${1:?usage: check_runs_not_cancelled.sh [--self-test] REPOSITORY_ROOT}

# workflow, job ("-" for the workflow itself), its concurrency setting.
# Every workflow has a row, "null" when it sets none; a job has one when it
# sets one.
table() {
  sed 's/  */\t/; s/  */\t/' <<'TABLE'
ci.yml                 -            {"group":"docs-${{ github.workflow }}-${{ github.event_name == 'pull_request' && github.event.pull_request.number || github.run_id }}","cancel-in-progress":"${{ github.event_name == 'pull_request' }}"}
ci.yml                 pages        {"group":"github-pages","queue":"max"}
conformance.yml        -            {"group":"conformance-${{ github.workflow }}-${{ github.event_name == 'pull_request' && github.event.pull_request.number || github.run_id }}","cancel-in-progress":"${{ github.event_name == 'pull_request' }}"}
registry.yml           -            {"group":"blueprint-${{ github.workflow }}-${{ github.event_name == 'pull_request' && github.event.pull_request.number || github.run_id }}","cancel-in-progress":"${{ github.event_name == 'pull_request' }}"}
release-bundles.yml    -            {"group":"release-bundles-${{ github.event_name == 'pull_request' && github.event.pull_request.number || github.run_id }}","cancel-in-progress":"${{ github.event_name == 'pull_request' }}"}
release-bundles.yml    dev-channels {"group":"homebrew-tap","queue":"max"}
release.yml            -            {"group":"documentation-release-${{ startsWith(github.ref, 'refs/tags/') && 'tags' || github.run_id }}","cancel-in-progress":false,"queue":"max"}
release.yml            release-pr   {"group":"release-please-main","queue":"max"}
release.yml            homebrew     {"group":"homebrew-tap","queue":"max"}
sync-cabal-version.yml -            {"group":"sync-cabal-versions-${{ github.event.pull_request.number }}","cancel-in-progress":true}
TABLE
}

# A group more than one row holds, and exactly which rows mean to hold it.
shared() {
  # the two writers of the Homebrew tap follow each other
  echo "homebrew-tap release-bundles.yml/dev-channels release.yml/homebrew"
}

# A workflow that always cancels is safe only for the triggers it has here.
triggers() {
  echo "sync-cabal-version.yml pull_request"
}

# one form for a setting, whatever order its keys are written in
canonical='def canonical: if type == "object" then to_entries | sort_by(.key) | from_entries else . end;'

# The rows of a table on standard input are sound: one row per place, no group
# held by two places unless named above, no job in its own workflow's line.
table_check() {
  local file job setting group key meant held refused=0
  local -A at=() holders=() own=()
  while IFS=$'\t' read -r file job setting; do
    key=$file/$job
    if [ -n "${at[$key]:-}" ]; then
      echo "refused: table: two rows for $key"
      refused=1
      continue
    fi
    at[$key]=yes
    if [ "$(jq -r 'if type == "object" then ."cancel-in-progress" else false end' <<<"$setting")" = true ] \
      && ! triggers | grep -q "^$file "; then
      echo "refused: table: $key always cancels and names no trigger"
      refused=1
    fi
    group=$(jq -r 'if type == "object" then .group else . end // "" | ascii_downcase' <<<"$setting")
    [ -n "$group" ] || continue
    holders[$group]+="$key"$'\n'
    if [ "$job" = - ]; then
      own[$file]=$group
    elif [ "${own[$file]:-}" = "$group" ]; then
      echo "refused: table: $key waits for the line its own workflow holds"
      refused=1
    fi
  done
  for group in "${!holders[@]}"; do
    held=$(grep . <<<"${holders[$group]}" | sort)
    [ "$(grep -c . <<<"$held")" -gt 1 ] || continue
    meant=$(shared | awk -v g="$group" '$1 == g { for (i = 2; i <= NF; i++) print $i }' | sort)
    if [ "$meant" != "$held" ]; then
      echo "refused: table: the group $group is shared by $(tr '\n' ' ' <<<"$held")"
      refused=1
    fi
  done
  [ "$refused" -eq 0 ]
}

# "place<TAB>setting" for every row of the table
expected() {
  local file job setting
  while IFS=$'\t' read -r file job setting; do
    printf '%s/%s\t%s\n' "$file" "$job" "$(jq -c "$canonical canonical" <<<"$setting")"
  done < <(table)
}

# "place<TAB>setting" for every workflow of a directory and every job that
# sets one
found() {
  local directory=$1 file
  for file in "$directory"/*.yml "$directory"/*.yaml; do
    [ -f "$file" ] || continue
    yq -o=json '.' "$file" | jq -r --arg file "${file##*/}" "$canonical"'
      ( [ {job: "-", setting: .concurrency} ]
        + [ (.jobs // {}) | to_entries[] | select(.value.concurrency != null)
            | {job: .key, setting: .value.concurrency} ] )[]
      | "\($file)/\(.job)\t\(.setting | canonical | tojson)"'
  done
}

check() { # check DIRECTORY : its workflows equal the table
  local directory=$1 key setting listing refused=0
  local -A want=() got=()
  listing=$(found "$directory")
  if [ -z "$listing" ]; then
    echo "runs-not-cancelled: no workflow under $directory" >&2
    return 2
  fi
  table_check < <(table) || refused=1
  while IFS=$'\t' read -r key setting; do want[$key]=$setting; done < <(expected)
  while IFS=$'\t' read -r key setting; do got[$key]=$setting; done <<<"$listing"
  for key in "${!got[@]}"; do
    if [ -z "${want[$key]+x}" ]; then
      echo "refused: ${key%/*}: ${key#*/}: not in the table, sets ${got[$key]}"
      refused=1
    elif [ "${want[$key]}" != "${got[$key]}" ]; then
      echo "refused: ${key%/*}: ${key#*/}: sets ${got[$key]}, the table says ${want[$key]}"
      refused=1
    fi
  done
  for key in "${!want[@]}"; do
    if [ -z "${got[$key]+x}" ]; then
      echo "refused: ${key%/*}: ${key#*/}: sets nothing, the table says ${want[$key]}"
      refused=1
    fi
  done
  local file wanted actual
  while read -r file wanted; do
    [ -f "$directory/$file" ] || continue
    actual=$(yq -o=json '.on' "$directory/$file" \
      | jq -r 'if type == "string" then [.] elif type == "array" then . else keys end | sort | join(",")')
    if [ "$actual" != "$wanted" ]; then
      echo "refused: $file: -: always cancels, so it is triggered by $wanted alone, not by $actual"
      refused=1
    fi
  done < <(triggers)
  [ "$refused" -eq 0 ] || return 1
  echo "runs-not-cancelled: ${#got[@]} settings are the table's"
}

workflows=$root/.github/workflows
check "$workflows"

[ "$self_test" = yes ] || exit 0

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
failures=0

fresh() {
  rm -rf "$scratch/copy"
  cp -r "$workflows" "$scratch/copy"
  chmod -R u+w "$scratch/copy"
}

# copy FILE EDIT : the workflows with one of them edited; the edit must apply
copy() {
  fresh
  yq -i "$2" "$scratch/copy/$1"
  if cmp -s "$workflows/$1" "$scratch/copy/$1"; then
    echo "setup: the edit did not change $1: $2" >&2
    exit 2
  fi
}

report() { # report refused|accepted LABEL WANTED_STATUS STATUS [PLACE]
  if [ "$4" -eq "$3" ] && { [ -z "${5:-}" ] || grep -q "^refused: $5: " "$scratch/out"; }; then
    echo "control: $1, $2"
  else
    echo "control failed: not $1, $2" >&2
    cat "$scratch/out" >&2
    failures=$((failures + 1))
  fi
}

on_copy() {
  local status=0
  check "$scratch/copy" >"$scratch/out" 2>&1 || status=$?
  echo "$status"
}

refuses() { # refuses LABEL FILE EDIT
  copy "$2" "$3"
  report refused "$1" 1 "$(on_copy)" "$2"
}

accepts() { # accepts LABEL FILE EDIT
  copy "$2" "$3"
  report accepted "$1" 0 "$(on_copy)"
}

refuses "a push run that is cancelled" ci.yml '.concurrency."cancel-in-progress" = true'
refuses "a group keyed on the ref" registry.yml '.concurrency.group = "x-${{ github.ref }}"'
refuses "the line of the tag releases removed" release.yml 'del(.concurrency)'
refuses "the line of the release planner removed" release.yml 'del(.jobs."release-pr".concurrency)'
refuses "the release planner given a group per run" release.yml \
  '.jobs."release-pr".concurrency.group = "release-please-${{ github.run_id }}"'
refuses "the line of the documentation deploy removed" ci.yml 'del(.jobs.pages.concurrency)'
refuses "the release formula written outside the tap's line" release.yml \
  'del(.jobs.homebrew.concurrency)'
refuses "the dev formula written in a line of its own" release-bundles.yml \
  '.jobs."dev-channels".concurrency.group = "release-dev-channels-${{ matrix.system }}"'
refuses "a pull request's run sent into the deploy's group" sync-cabal-version.yml \
  '.concurrency.group = "${{ github.event.pull_request.number && '\''GITHUB-PAGES'\'' }}"'
refuses "a job that starts to set one" ci.yml '.jobs."build-gate".concurrency = "x"'
refuses "a queue that is not max" release.yml '.concurrency.queue = "single"'
refuses "a push trigger on the workflow that always cancels" sync-cabal-version.yml \
  '.on.push = {"branches": ["main"]}'
accepts "a new job that sets none" ci.yml '.jobs.another = {"runs-on": "nixos", "steps": []}'
accepts "a setting with its keys in another order" sync-cabal-version.yml \
  '.concurrency |= {"cancel-in-progress": ."cancel-in-progress", "group": .group}'

fresh
printf 'on: push\njobs: {}\n' >"$scratch/copy/another.yml"
report refused "a workflow that is not in the table" 1 "$(on_copy)" another.yml
fresh
rm "$scratch/copy/registry.yml"
report refused "a workflow of the table that is gone" 1 "$(on_copy)" registry.yml
mkdir -p "$scratch/empty"
status=0
check "$scratch/empty" >"$scratch/out" 2>&1 || status=$?
report refused "no workflow to read" 2 "$status"

# the table itself: an edited table must be refused
table_refuses() { # table_refuses LABEL SED_EDIT
  local status=0 edited
  edited=$(table | sed "$2")
  if [ "$edited" = "$(table)" ]; then
    echo "setup: the edit did not change the table: $2" >&2
    exit 2
  fi
  table_check <<<"$edited" >"$scratch/out" 2>&1 || status=$?
  report refused "$1" 1 "$status" table
}

table_refuses "a table where two places share a group in another case" \
  's/"github-pages"/"RELEASE-PLEASE-MAIN"/'
table_refuses "a table with a third writer in the tap's line" \
  's/"github-pages"/"homebrew-tap"/'
table_refuses "a table where a job waits for its own workflow's line" \
  's|"release-please-main"|"documentation-release-${{ startsWith(github.ref, '\''refs/tags/'\'') \&\& '\''tags'\'' \|\| github.run_id }}"|'
table_refuses "a table with an always-cancelling row that names no trigger" \
  '/^ci\.yml\t-\t/s/"cancel-in-progress":"[^"]*"/"cancel-in-progress":true/'
table_refuses "a table with two rows for one place" '/ci\.yml\tpages\t/p'

if [ "$failures" -ne 0 ]; then
  echo "runs-not-cancelled: $failures control(s) failed" >&2
  exit 1
fi
echo "runs-not-cancelled: the controls hold"
