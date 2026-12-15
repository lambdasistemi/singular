#!/usr/bin/env bash
# The singular agent skill names only commands and flags that the built programs have.
#   check_skill_commands.sh [--self-test] SKILL_DIR SINGULAR OPEN_DATUM
# Every `singular ...` and `open-datum ...` statement of SKILL.md and references/*.md (fenced blocks with continuation lines joined, and inline code) is read: its command
# words must be a command listed under "All commands:" of the program's own help, and each --flag of the statement must be in that command's own help. Every other --flag
# of the skill must be a flag of some command of the two programs. The check refuses to pass on nothing: it needs at least eight distinct commands. With --self-test it
# also shows that it can fail: a copy of the skill with one invented flag, one invented command and one invented flag of the other program must each be refused, naming it.
set -uo pipefail
selftest=0
if [[ ${1:-} == --self-test ]]; then
  selftest=1
  shift
fi
skill=${1:?usage: check_skill_commands.sh [--self-test] SKILL_DIR SINGULAR OPEN_DATUM}
singular=${2:?}
opendatum=${3:?}
work=$(mktemp -d)
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT

help_of() {
  local bin=$1
  shift
  XDG_STATE_HOME=$work/state "$bin" "$@" --help 2>&1 || true
}
flags_in() { grep -oE -- '--[a-z][a-z0-9-]*' | sort -u; }
commands_of() { # the command paths a program lists under "All commands:", one per line, without the program's name
  local bin=$1 name=$2
  help_of "$bin" | sed -n '/^All commands:/,/^$/p' | sed 1d | sed -E "s/^ *$name //; s/  .*//" | sed -E 's/ +$//' | grep -v '^$'
}
# The mounted wallet tree is the library's: its commands are discovered from the
# tree's own help, one level of "Available commands:" at a time, so a command of
# the tree is a path word of the program like any other.
expand_group() { # expand_group BIN PATH-WORDS...: the command paths of the group's own "Available commands", recursively
  local bin=$1 sub rest
  shift
  while read -r sub; do
    [[ -n $sub ]] || continue
    if help_of "$bin" "$@" "$sub" | grep -q '^Available commands:'; then
      expand_group "$bin" "$@" "$sub"
    else
      echo "$* $sub"
    fi
  done < <(help_of "$bin" "$@" | sed -n '/^Available commands:/,/^$/p' | sed 1d | awk 'NF { print $1 }')
}
singular_cmds=$(commands_of "$singular" singular)
singular_cmds=$({
  printf '%s\n' "$singular_cmds" | grep -vx wallet
  expand_group "$singular" wallet
})
opendatum_cmds=$(commands_of "$opendatum" open-datum)
[[ -n $singular_cmds && -n $opendatum_cmds ]] || {
  echo "FAIL: the help of the programs gave no command list" >&2
  exit 1
}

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

frontmatter() { # frontmatter DIR: the SKILL.md frontmatter must parse as YAML, name the folder and give a description
  local dir=$1 f=$1/SKILL.md name desc
  name=$(yq --front-matter=extract -r .name "$f" 2>&1) || {
    echo "FAIL SKILL.md: the frontmatter is not valid YAML: $name" >&2
    return 1
  }
  desc=$(yq --front-matter=extract -r .description "$f" 2>&1) || {
    echo "FAIL SKILL.md: the frontmatter is not valid YAML: $desc" >&2
    return 1
  }
  [[ $name == "${SKILL_NAME:-$(basename "$dir")}" ]] || {
    echo "FAIL SKILL.md: the frontmatter name '$name' is not the folder name" >&2
    return 1
  }
  [[ ${#desc} -gt 60 ]] || {
    echo "FAIL SKILL.md: the frontmatter description is empty or too short" >&2
    return 1
  }
  echo "frontmatter: valid YAML, name $name, description ${#desc} characters"
}

usage_of() { # usage_of BIN WORDS...: the usage block of the command's own --help, on one line
  local bin=$1
  shift
  help_of "$bin" "$@" | awk '/^Usage:/{u=1} u&&/^$/{exit} u{printf "%s ", $0}' | sed -E 's/ +/ /g'
}
normalise_tokens() { # normalise_tokens: from the global array tokens, drop shell redirections (N>file, N>>file, N<file, N>&M, N<&M, >file, <file, &>file, and a separate target word) and cut the line at a pipe, a list separator or a comment
  local t skip=0 norm=()
  for t in "${tokens[@]}"; do
    if [[ $skip -eq 1 ]]; then
      skip=0
      continue
    fi
    case $t in
      '|' | '||' | '&&' | ';' | '#'*) break ;;
      '<'[A-Za-z_-]*'>') norm+=("$t") ;; # a placeholder such as <address>
      [0-9]'>' | [0-9]'>>' | [0-9]'<' | '>' | '>>' | '<' | '&>' | '&>>') skip=1 ;;
      [0-9]'>&'* | [0-9]'<&'* | '>&'* | '<&'* | [0-9]'>>'?* | [0-9]'>'?* | [0-9]'<'?* | '&>>'?* | '&>'?* | '>>'?* | '>'?* | '<'?*) ;;
      *) norm+=("$t") ;;
    esac
  done
  tokens=("${norm[@]}")
}

walk_operands() { # walk_operands BIN PATH-WORDS... -- TOKENS...: print why the tokens after the command path do not fit the command's own usage, or nothing
  local bin=$1 usage flat valued many declared count=0 t name
  shift
  local path=()
  while [[ $1 != -- ]]; do
    path+=("$1")
    shift
  done
  shift
  usage=$(usage_of "$bin" "${path[@]}")
  flat=$usage
  # the options that take a value: an option name followed by an uppercase value word in the usage
  valued=" $(grep -oE -- '--[a-z][a-z0-9-]* [A-Z][A-Za-z0-9_.#-]*' <<<"$usage" | awk '{print $1}' | tr '\n' ' ')"
  # the operands: uppercase words of the usage outside every option group and option value
  while :; do
    local prev=$flat
    flat=$(sed -E 's/\[[^][]*--[^][]*\]//g' <<<"$flat")
    [[ $flat != "$prev" ]] || break
  done
  flat=$(sed -E 's/--[a-z][a-z0-9-]* [A-Z][A-Za-z0-9_.#-]*//g; s/--[a-z][a-z0-9-]*//g' <<<"$flat")
  declared=$(grep -oE '[A-Z][A-Z0-9_]+(\.\.\.)?' <<<"$flat" | grep -c . || true)
  many=0
  grep -qE '[A-Z][A-Z0-9_]+\.\.\.' <<<"$flat" && many=1
  while [[ $# -gt 0 ]]; do
    t=$1
    shift
    case $t in
      --*=*) ;;
      --*)
        name=$t
        name=${name#\"}
        if [[ $valued == *" $name "* ]]; then shift || true; fi
        ;;
      '|'* | '>'* | '<'* | '&'* | ';'* | '#'* | [0-9]'<'* | [0-9]'>'*) break ;;
      *) count=$((count + 1)) ;;
    esac
  done
  if [[ $many -eq 0 && $count -gt $declared ]]; then
    echo "takes $declared operand(s) and the line gives $count"
  fi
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

frontmatter "$skill" || exit 1
failures=0
checked=0
declare -A seen
fail() {
  echo "FAIL $*" >&2
  failures=$((failures + 1))
}

while IFS=$'\t' read -r file statement; do
  read -ra tokens <<<"$statement"
  normalise_tokens
  [[ ${#tokens[@]} -gt 0 ]] || continue
  bin=${tokens[0]}
  [[ $bin == singular || $bin == open-datum ]] || continue
  words=()
  for t in "${tokens[@]:1}"; do
    [[ $t == -* || $t == "<"*">" ]] && break
    words+=("$t")
  done
  checked=$((checked + 1))
  [[ $bin == singular ]] && cmds=$singular_cmds || cmds=$opendatum_cmds
  found=""
  # the whole path must be a listed command; a bare group word (the first words of listed commands) is accepted only when it is all the statement says
  for n in 3 2 1; do
    [[ ${#words[@]} -ge $n ]] || continue
    candidate="${words[*]:0:$n}"
    if grep -qxF "$candidate" <<<"$cmds"; then
      found=$candidate
      break
    fi
  done
  if [[ -z $found && ${#words[@]} -eq 1 ]] && grep -qE "^${words[0]} " <<<"$cmds"; then found=${words[0]}; fi
  if [[ -z $found && ${#words[@]} -gt 0 ]]; then
    fail "$file: $bin has no command '${words[*]}': $statement"
    continue
  fi
  read -ra path <<<"$found"
  # the rest of the line is walked against the leaf's own usage: an option must be one of its options, takes its value if it has one, and a bare word counts against the operands it declares
  if grep -qxF "$found" <<<"$cmds"; then
    why=$(walk_operands "$([[ $bin == singular ]] && echo "$singular" || echo "$opendatum")" "${path[@]}" -- "${tokens[@]:$((1 + ${#path[@]}))}")
    if [[ -n $why ]]; then
      fail "$file: '$bin $found' $why: $statement"
      continue
    fi
  fi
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
while IFS= read -r c; do
  [[ -n $c ]] || continue
  read -ra p <<<"$c"
  union+=" $(allowed_for singular "${p[@]}")"
done <<<"$singular_cmds"
while IFS= read -r c; do
  [[ -n $c ]] || continue
  read -ra p <<<"$c"
  union+=" $(allowed_for open-datum "${p[@]}")"
done <<<"$opendatum_cmds"
# inline code spans that start with `nix ` are another program's command line and are not judged; a nix flag on a singular or open-datum line is still refused
for f in "$skill"/SKILL.md "$skill"/references/*.md; do
  [[ -f $f ]] || continue
  # shellcheck disable=SC2016
  while IFS= read -r flag; do
    [[ " $union " == *" $flag "* ]] || fail "$(basename "$f"): the flag $flag is a flag of no singular or open-datum command"
  done < <(sed -E 's/`nix [^`]*`//g' <"$f" | flags_in)
done

echo "statements read: $checked; distinct commands: ${#seen[@]}"
if [[ $checked -eq 0 || ${#seen[@]} -lt 8 ]]; then
  echo "FAIL: the check found $checked statements and ${#seen[@]} distinct commands: it would pass on nothing" >&2
  exit 1
fi
[[ $failures -eq 0 ]] || {
  echo "$failures failure(s)" >&2
  exit 1
}

if [[ $selftest -eq 1 ]]; then
  # the frontmatter control: the plain description of the first draft, with a colon and a space inside
  copy=$work/control-frontmatter/$(basename "$skill")
  mkdir -p "$copy"
  cp -r "$skill"/. "$copy"/
  chmod -R u+w "$copy"
  sed -i -E '/^description: >-$/{N;s/^description: >-\n  (.*)$/description: \1: x/}' "$copy/SKILL.md"
  if bash "$0" "$copy" "$singular" "$opendatum" >"$work/control.out" 2>&1; then
    echo "FAIL: the control 'broken-frontmatter' passed: the check cannot fail" >&2
    exit 1
  fi
  grep -qF "not valid YAML" "$work/control.out" || {
    echo "FAIL: the control 'broken-frontmatter' failed for another reason" >&2
    cat "$work/control.out" >&2
    exit 1
  }
  echo "control broken-frontmatter: refused, naming the YAML error"
  for control in "invented-flag:\`open-datum fold --frobnicate\`:--frobnicate" \
    "invented-command:\`open-datum frobnicate\`:frobnicate" \
    "nested-unknown-command:\`singular wallet frobnicate\`:frobnicate" \
    "nested-unknown-registry:\`singular registry frobnicate\`:frobnicate" \
    "nix-flag-on-a-program-line:\`singular wallet submit --ignore-environment\`:--ignore-environment" \
    "extra-word-after-leaf:\`singular registry inspect history\`:history" \
    "capitalised-command-word:\`singular wallet History\`:History" \
    "redirection-hides-extra-word:\`singular registry inspect --key my-key 2>/dev/null history\`:history" \
    "extra-word-after-option:\`singular registry inspect --key my-key history\`:history" \
    "capitalised-extra-word:\`singular registry inspect History\`:History" \
    "extra-bundle-operand:\`singular wallet sign --signing-key-vault v.vault bundle.json extra\`:extra" \
    "invented-singular-flag:\`singular wallet submit --frobnicate-witnesses\`:--frobnicate-witnesses"; do
    name=${control%%:*}
    rest=${control#*:}
    line=${rest%:*}
    needle=${rest##*:}
    copy=$work/control-$name/$(basename "$skill")
    mkdir -p "$copy"
    cp -r "$skill"/. "$copy"/
    chmod -R u+w "$copy"
    printf '\n%s\n' "$line" >>"$copy/SKILL.md"
    if bash "$0" "$copy" "$singular" "$opendatum" >"$work/control.out" 2>&1; then
      echo "FAIL: the control '$name' passed: the check cannot fail" >&2
      exit 1
    fi
    grep -qF -- "$needle" "$work/control.out" || {
      echo "FAIL: the control '$name' failed without naming $needle" >&2
      cat "$work/control.out" >&2
      exit 1
    }
    echo "control $name: refused, naming $needle"
  done
fi
# the positive control: an operand where the usage declares one is accepted
if [[ $selftest -eq 1 ]]; then
  copy=$work/control-operand/$(basename "$skill")
  mkdir -p "$copy"
  cp -r "$skill"/. "$copy"/
  chmod -R u+w "$copy"
  # shellcheck disable=SC2016
  printf '\n`singular wallet sign --signing-key-vault v.vault bundle.json` and `singular wallet submit --witnesses w.json --koios-url http://x --network-magic 42 bundle.json` and `singular registry inspect --key my-key 2>/dev/null` and `singular wallet sign --signing-key-vault v.vault 3<passphrase bundle.json 2>&1`\n' >>"$copy/SKILL.md"
  bash "$0" "$copy" "$singular" "$opendatum" >"$work/control.out" 2>&1 || {
    echo "FAIL: a valid operand after wallet sign and submit was refused" >&2
    cat "$work/control.out" >&2
    exit 1
  }
  echo "control operand-after-leaf: accepted (the valid bundle lines of wallet sign and submit)"
fi
echo "ok: every singular and open-datum command and flag of the skill is in the built help"
