#!/usr/bin/env bash
# runs-not-cancelled: only a pull request's older run is replaced.
#
# Every other run of every workflow ends: a concurrency group that is not a
# run's own drops the older waiting run even when nothing is cancelled, so a
# run outside a pull request either has a group of its own, or waits in a line
# that keeps every waiting run (queue: max).
#
# usage: check_runs_not_cancelled.sh [--self-test] REPOSITORY_ROOT

# the rules and the controls hold workflow expressions, ${{ ... }}, literally
# shellcheck disable=SC2016
set -euo pipefail

self_test=no
if [ "${1:-}" = "--self-test" ]; then
  self_test=yes
  shift
fi
root=${1:?usage: check_runs_not_cancelled.sh [--self-test] REPOSITORY_ROOT}

# One line per rule a concurrency setting breaks, nothing for a sound one.
rules='
def triggers: .on | if type == "string" then [.] elif type == "array" then . else keys end;
def settings: if type == "string" then {group: .} else . end;
"${{ github.event_name == \u0027pull_request\u0027 }}" as $on_pull_request
| "\\$\\{\\{ github\\.event_name == \u0027pull_request\u0027 && (github\\.event\\.pull_request\\.number|github\\.ref) \\|\\| github\\.run_id \\}\\}$" as $own_group
| (triggers == ["pull_request"]) as $pull_requests_only
| ( [ {at: "the workflow", c: .concurrency} ]
    + [ (.jobs // {}) | to_entries[] | {at: ("job " + .key), c: .value.concurrency} ] )[]
| select(.c != null)
| .at as $at
| (.c | settings) as $c
| ($c["cancel-in-progress"] // false) as $cancel
| ($c.queue == "max") as $line
| if $c.queue != null and ($line | not) then
    "\($at): queue \($c.queue) is not max"
  elif $line and $cancel != false then
    "\($at): a line that keeps every waiting run cannot cancel one"
  elif ($cancel == false or $cancel == $on_pull_request or ($pull_requests_only and $cancel == true)) | not then
    "\($at): cancel-in-progress \($cancel) reaches a run that is not a pull request\u0027s"
  elif $line then
    empty
  elif $pull_requests_only and ($c.group | contains("github.event.pull_request.number")) then
    empty
  elif ($pull_requests_only | not) and ($c.group | test($own_group)) then
    empty
  else
    "\($at): group \($c.group) is shared by runs that are not one pull request\u0027s, so a waiting one is dropped"
  end
'

check() { # check DIRECTORY : every workflow in it
  local directory=$1 file found=0 refused=0 broken
  for file in "$directory"/*.yml "$directory"/*.yaml; do
    [ -f "$file" ] || continue
    found=$((found + 1))
    broken=$(yq -o=json '.' "$file" | jq -r "$rules")
    if [ -n "$broken" ]; then
      while IFS= read -r line; do
        echo "refused: ${file##*/}: $line"
      done <<<"$broken"
      refused=1
    fi
  done
  if [ "$found" -eq 0 ]; then
    echo "runs-not-cancelled: no workflow under $directory" >&2
    return 2
  fi
  [ "$refused" -eq 0 ] || return 1
  echo "runs-not-cancelled: $found workflows, only a pull request's older run is replaced"
}

workflows=$root/.github/workflows
check "$workflows"

[ "$self_test" = yes ] || exit 0

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
failures=0

# copy FILE EDIT : the workflows with one of them edited; the edit must apply
copy() {
  rm -rf "$scratch/copy"
  cp -r "$workflows" "$scratch/copy"
  chmod -R u+w "$scratch/copy"
  yq -i "$2" "$scratch/copy/$1"
  if cmp -s "$workflows/$1" "$scratch/copy/$1"; then
    echo "setup: the edit did not change $1: $2" >&2
    exit 2
  fi
}

refuses() { # refuses LABEL FILE EDIT
  copy "$2" "$3"
  local status=0
  check "$scratch/copy" >"$scratch/out" 2>&1 || status=$?
  if [ "$status" -eq 1 ] && grep -q "^refused: $2: " "$scratch/out"; then
    echo "control: refused, $1"
  else
    echo "control failed: not refused, $1" >&2
    cat "$scratch/out" >&2
    failures=$((failures + 1))
  fi
}

accepts() { # accepts LABEL FILE EDIT
  copy "$2" "$3"
  if check "$scratch/copy" >"$scratch/out" 2>&1; then
    echo "control: accepted, $1"
  else
    echo "control failed: refused, $1" >&2
    cat "$scratch/out" >&2
    failures=$((failures + 1))
  fi
}

own='x-${{ github.event_name == '\''pull_request'\'' && github.ref || github.run_id }}'
refuses "a push run that is cancelled" ci.yml \
  '.concurrency."cancel-in-progress" = true'
refuses "a group keyed on the ref outside a pull request" registry.yml \
  '.concurrency.group = "x-${{ github.event.pull_request.number || github.ref }}"'
refuses "a shared group that cancels nothing but drops the waiting run" release.yml \
  'del(.concurrency.queue)'
refuses "a job's shared group without a line" ci.yml \
  'del(.jobs.pages.concurrency.queue)'
refuses "a group written as one word" conformance.yml \
  '.concurrency = "conformance"'
refuses "a pull request workflow whose requests share a group" sync-cabal-version.yml \
  '.concurrency.group = "sync-cabal-versions"'
refuses "a line that also cancels" release.yml \
  '.concurrency."cancel-in-progress" = true'
refuses "a queue that is not max" release.yml \
  '.concurrency.queue = "single"'
accepts "a run's own group outside a pull request" conformance.yml \
  ".concurrency.group = \"$own\""
accepts "a workflow without a concurrency setting" registry.yml \
  'del(.concurrency)'
accepts "a line shared by every run" registry.yml \
  '.concurrency = {"group": "one-line", "queue": "max"}'
mkdir -p "$scratch/empty"
status=0
check "$scratch/empty" >/dev/null 2>&1 || status=$?
if [ "$status" -eq 2 ]; then
  echo "control: refused, no workflow to read"
else
  echo "control failed: an empty directory is accepted" >&2
  failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
  echo "runs-not-cancelled: $failures control(s) failed" >&2
  exit 1
fi
echo "runs-not-cancelled: the controls hold"
