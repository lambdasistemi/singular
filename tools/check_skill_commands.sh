#!/usr/bin/env bash
# The singular agent skill names only commands and flags that the built programs have.
#   check_skill_commands.sh [--self-test] SKILL_DIR SINGULAR OPEN_DATUM
# Every `singular ...` and `open-datum ...` statement of SKILL.md and references/*.md (fenced blocks with continuation lines joined, and inline code) is read: its command
# words must be a command listed under "All commands:" of the program's own help, and each --flag of the statement must be in that command's own help. Every other --flag
# of the skill must be a flag of some command of the two programs. The check refuses to pass on nothing: it needs at least eight distinct commands. With --self-test it
# also shows that it can fail: a copy of the skill with one invented flag, one invented command and one invented flag of the other program must each be refused, naming it.
set -uo pipefail
selftest=0
if [[ ${1:-} == --self-test ]]; then selftest=1; shift; fi
skill=${1:?usage: check_skill_commands.sh [--self-test] SKILL_DIR SINGULAR OPEN_DATUM}
singular=${2:?}
opendatum=${3:?}
work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT

help_of() { local bin=$1; shift; XDG_STATE_HOME=$work/state "$bin" "$@" --help 2>&1 || true; }
flags_in() { grep -oE -- '--[a-z][a-z0-9-]*' | sort -u; }
commands_of() { # the command paths a program lists under "All commands:", one per line, without the program's name
  local bin=$1 name=$2
  help_of "$bin" | sed -n '/^All commands:/,/^$/p' | sed 1d | sed -E "s/^ *$name //; s/  .*//" | sed -E 's/ +$//' | grep -v '^$'
}
singular_cmds=$(commands_of "$singular" singular)
opendatum_cmds=$(commands_of "$opendatum" open-datum)
[[ -n $singular_cmds && -n $opendatum_cmds ]] || { echo "FAIL: the help of the programs gave no command list" >&2; exit 1; }

declare -A allowed
allowed_for() { # allowed_for NAME PATH-WORDS...
  local name=$1 key bin
  shift
  key="$name $*"
  if [[ -z ${allowed[$key]+x} ]]; then
    [[ $name == singular ]] && bin=$singular || bin=$opendatum
    allowed[$key]=$(help_of "$bin" "$@" | flags_in | tr '\n' ' ')
  fi
  printf '%s' "${allowed[$key]}"
}

statements() {
  local f
  for f in "$skill"/SKILL.md "$skill"/references/*.md; do
    [[ -f $f ]] || continue
    awk -v file="$(basename "$f")" '
      /^```/ { fence = !fence; if (!fence && buf != "") { print file "\t" buf; buf = "" } ; next }
      fence {
        line = $0
        if (line ~ /\\$/) { sub(/\\$/, "", line); buf = buf " " line; next }
        buf = buf " " line
        print file "\t" buf; buf = ""
        next
      }
      {
        rest = $0
        while (match(rest, /`[^`]+`/)) {
          print file "\t" substr(rest, RSTART + 1, RLENGTH - 2)
          rest = substr(rest, RSTART + RLENGTH)
        }
      }' "$f"
  done
}

failures=0; checked=0
declare -A seen
fail() { echo "FAIL $*" >&2; failures=$((failures + 1)); }

while IFS=$'\t' read -r file statement; do
  read -ra tokens <<<"$statement"
  [[ ${#tokens[@]} -gt 0 ]] || continue
  bin=${tokens[0]}
  [[ $bin == singular || $bin == open-datum ]] || continue
  words=()
  for t in "${tokens[@]:1}"; do
    [[ $t =~ ^[a-z][a-z-]*$ ]] || break
    words+=("$t")
  done
  checked=$((checked + 1))
  [[ $bin == singular ]] && cmds=$singular_cmds || cmds=$opendatum_cmds
  found=""
  for n in 2 1; do
    [[ ${#words[@]} -ge $n ]] || continue
    candidate="${words[*]:0:$n}"
    if grep -qxF "$candidate" <<<"$cmds" || grep -qE "^$candidate " <<<"$cmds"; then found=$candidate; break; fi
  done
  if [[ -z $found && ${#words[@]} -gt 0 ]]; then
    fail "$file: $bin has no command '${words[*]}': $statement"
    continue
  fi
  read -ra path <<<"$found"
  seen["$bin $found"]=1
  allow=$(allowed_for "$bin" "${path[@]}")
  for t in "${tokens[@]:1}"; do
    if [[ $t =~ ^\"?(--[a-z][a-z0-9-]*) ]]; then
      flag=${BASH_REMATCH[1]}
      [[ " $allow " == *" $flag "* ]] || fail "$file: '$bin $found' has no flag $flag: $statement"
    fi
  done
done < <(statements)

union=" $(allowed_for singular) $(allowed_for open-datum)"
while IFS= read -r c; do [[ -n $c ]] || continue; read -ra p <<<"$c"; union+=" $(allowed_for singular "${p[@]}")"; done <<<"$singular_cmds"
while IFS= read -r c; do [[ -n $c ]] || continue; read -ra p <<<"$c"; union+=" $(allowed_for open-datum "${p[@]}")"; done <<<"$opendatum_cmds"
for f in "$skill"/SKILL.md "$skill"/references/*.md; do
  [[ -f $f ]] || continue
  while IFS= read -r flag; do
    [[ " $union " == *" $flag "* ]] || fail "$(basename "$f"): the flag $flag is a flag of no singular or open-datum command"
  done < <(flags_in <"$f")
done

echo "statements read: $checked; distinct commands: ${#seen[@]}"
if [[ $checked -eq 0 || ${#seen[@]} -lt 8 ]]; then
  echo "FAIL: the check found $checked statements and ${#seen[@]} distinct commands: it would pass on nothing" >&2
  exit 1
fi
[[ $failures -eq 0 ]] || { echo "$failures failure(s)" >&2; exit 1; }

if [[ $selftest -eq 1 ]]; then
  for control in "invented-flag:\`open-datum fold --frobnicate\`:--frobnicate" \
                 "invented-command:\`open-datum frobnicate\`:frobnicate" \
                 "invented-singular-flag:\`singular submit --frobnicate-witnesses\`:--frobnicate-witnesses"; do
    name=${control%%:*}; rest=${control#*:}; line=${rest%:*}; needle=${rest##*:}
    copy=$work/control-$name
    mkdir -p "$copy"; cp -r "$skill"/. "$copy"/
    chmod -R u+w "$copy"
    printf '\n%s\n' "$line" >>"$copy/SKILL.md"
    if bash "$0" "$copy" "$singular" "$opendatum" >"$work/control.out" 2>&1; then
      echo "FAIL: the control '$name' passed: the check cannot fail" >&2; exit 1
    fi
    grep -qF -- "$needle" "$work/control.out" || { echo "FAIL: the control '$name' failed without naming $needle" >&2; cat "$work/control.out" >&2; exit 1; }
    echo "control $name: refused, naming $needle"
  done
fi
echo "ok: every singular and open-datum command and flag of the skill is in the built help"
