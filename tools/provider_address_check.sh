#!/usr/bin/env bash
# The provider's address never shows a user, a password, a query or a fragment.
#
# Every command of `singular` and `open-datum`, and of the mounted wallet tree,
# is run with an address that carries a marker in each of those parts: against a
# port nothing listens on, against a local server that answers every request
# with an error, and once with a text no address can be read from. Every file a
# run leaves (standard output, standard error, receipts, traces, state, bundles,
# the home directory) is searched for the markers, however they are written:
# percent-encoded, JSON-escaped, split over lines, coloured or in another case.
# Each case also names the sentence of the place it has to reach, so a case that
# stops short fails, and a write has to leave the receipt that says it. The
# commands are read from each program's own help, so a command without a case
# fails.
#
# `continue` of either program is the exception: it is run with the vault of a
# run but the check holds no saved run, so it stops before it contacts the
# provider. What it says once a provider has answered is not looked at here.
#
# The local server also records the requests each kind of address produces:
# what is sent to the provider does not depend on what is shown.
#
# Last, the sources under SOURCE are read for every use of the address as given.
#
# Usage: tools/provider_address_check.sh SINGULAR OPEN_DATUM REFUSALS BLUEPRINT BUNDLE SOURCE
set -euo pipefail

S=$1
O=$2
R=$3
BP=$4
bundle=$(realpath "$5")
source_root=$(realpath "$6")

work=$(mktemp -d)
server=
cleanup() {
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/cases" "$work/inputs"
in=$work/inputs

# search DIRECTORY [SENTENCE PLACE ...] : the files under DIRECTORY that hold a
# marker, leaving out SENTENCE where it stands in each PLACE
cat >"$in/search.py" <<'PY'
import os
import re
import sys

MARKS = ("usermark", "passmark", "tokenmark", "fragmark")


def plain(text):
    """The text with each way of writing a character undone."""
    for _ in range(4):
        before = text
        text = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", text)
        text = re.sub(r"\\u([0-9a-fA-F]{4})", lambda m: chr(int(m[1], 16)), text)
        text = re.sub(r"\\[nrt]", "", text)
        text = re.sub(r"%([0-9a-fA-F]{2})", lambda m: chr(int(m[1], 16)), text)
        if text == before:
            break
    return re.sub(r"[\s\\]+", "", text).lower()


def holds(text):
    return any(mark in plain(text) for mark in MARKS)


root, sentence, places = sys.argv[1], "".join(sys.argv[2:3]), sys.argv[3:]
found = []
for folder, folders, names in os.walk(root):
    for name in folders + names:
        path = os.path.join(folder, name)
        here = os.path.relpath(path, root)
        text = ""
        if os.path.isfile(path):
            with open(path, "rb") as content:
                text = content.read().decode("latin-1")
        if here in places:
            text = text.replace(sentence, "")
        if holds(here) or holds(text):
            found.append(here)
print(" ".join(sorted(found)))
PY
search() { python3 -I "$in/search.py" "$@"; }

# a provider that answers, and answers every request with an error
cat >"$in/server.py" <<'PY'
import http.server
import sys

log, port = sys.argv[1], sys.argv[2]


class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self):
        self.rfile.read(int(self.headers.get("content-length") or 0))
        line = (self.command, self.path, self.headers.get("authorization"))
        with open(log, "a") as out:
            out.write("%s %s authorization=%s\n" % line)
        self.send_response(500)
        self.send_header("content-length", "0")
        self.end_headers()

    do_GET = do_POST = answer

    def log_message(self, *_):
        pass


with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
    with open(port, "w") as out:
        out.write(str(server.server_address[1]))
    server.serve_forever()
PY
: >"$work/requests"
python3 -I "$in/server.py" "$work/requests" "$work/port" &
server=$!
for _ in $(seq 100); do
  [ -s "$work/port" ] && break
  sleep 0.1
done
port=$(cat "$work/port")

marked='http://USERMARK:PASSMARK@127.0.0.1:9/PATHMARK/api/v1?token=TOKENMARK#FRAGMARK'
shown='http://127.0.0.1:9/PATHMARK/api/v1'
unparsed='htp//USERMARK:PASSMARK@host?token=TOKENMARK#FRAGMARK'
withheld='(an address, not shown)'
refused='is not an http or https address'

# the same addresses on the server, with each secret part alone and all of them
base=127.0.0.1:$port/PATHMARK/api/v1
answering=http://$base
forms=(all userinfo query fragment)
declare -A at_server=(
  [all]="http://USERMARK:PASSMARK@$base?token=TOKENMARK#FRAGMARK"
  [userinfo]="http://USERMARK:PASSMARK@$base"
  [query]="http://$base?token=TOKENMARK"
  [fragment]="http://$base#FRAGMARK"
)

address=addr_test1vz2fxv2umyhttkxyxp8x0dlpdt3k6cwng5pxj3jhsydzerspjrlsz
token=f2eda709c815f04752ac946de58c53fe40801a34cfff99c6614b687a.$(printf 'ab%.0s' {1..32})
outref="$(printf '00%.0s' {1..32})#0"

printf '{"a":1}\n' >"$in/payload.json"
printf 'BEARERTOKEN\n' >"$in/token"
printf 'koios-url: "%s"\nnetwork-magic: 1\n' "$marked" >"$in/marked.yaml"
printf 'koios-url: "%s"\nnetwork-magic: 1\n' "$unparsed" >"$in/unparsed.yaml"
printf '{"koios-url":"http://USERMARK:ab"PASSMARK@127.0.0.1:9"}' >"$in/quote.json"
printf '{"%s":1}' "$marked" >"$in/key.json"

failures=0
cases=0
declare -A covered=()

fail() {
  printf 'FAIL %s\n' "$*"
  failures=$((failures + 1))
}

# run NAME [VARIABLE=VALUE ...] COMMAND ARGUMENT ...
# The command runs in a directory of its own, with a home inside it and an
# environment that holds nothing of the caller's.
run() {
  local name=$1 d
  shift
  d=$work/cases/$name
  current=$name
  cases=$((cases + 1))
  mkdir -p "$d/home"
  : >"$work/requests"
  (cd "$d" && timeout 120 env -i "PATH=$PATH" "HOME=$d/home" \
    "XDG_CONFIG_HOME=$d/home/.config" "XDG_STATE_HOME=$d/home/.state" \
    "$@" >stdout 2>stderr </dev/null) || true
}

# --- what can be wrong with a case: each says it, and says nothing otherwise
said() {
  grep -qF -- "$2" "$work/cases/$1/stdout" "$work/cases/$1/stderr" \
    || echo "did not say: $2"
}
secret() {
  local files
  files=$(search "$work/cases/$1") || files="(the search failed)"
  [ -z "$files" ] || echo "a secret part of the address is in: $files"
}
receipted() {
  grep -qsF -- "$2" "$work/cases/$1/receipt.json" || echo "no receipt says: $2"
}
asked() {
  [ -s "$work/requests" ] || echo "the provider received no request"
}
# beyond NAME SENTENCE PLACE ... : the wallet library's SENTENCE stands in each
# PLACE, and no marker stands anywhere else
beyond() {
  local name=$1 sentence=$2 place files
  shift 2
  for place; do
    grep -qsF -- "$sentence" "$work/cases/$name/$place" \
      || echo "the wallet library's sentence is not in $place: if it no longer repeats the address, make this an ordinary case"
  done
  files=$(search "$work/cases/$name" "$sentence" "$@") || files="(the search failed)"
  [ -z "$files" ] \
    || echo "a secret part of the address is outside the library's sentence, in: $files"
}

judge() {
  local line
  while IFS= read -r line; do fail "$current: $line"; done < <("$@")
}
# The current run reached the place that says TEXT and wrote no marker.
hides() {
  judge said "$current" "$1"
  judge secret "$current"
}
# The same for a write, which also leaves a receipt that says TEXT.
writes() {
  hides "$1"
  judge receipted "$current" "$1"
}
# The wallet library's own output, which this repository cannot change. The
# case passes on the library's own sentence, at its places, and nothing else,
# so that the pin that fixes it turns it into an ordinary case.
library_repeats() {
  local issue=$1 before=$failures
  shift
  judge beyond "$current" "$@"
  [ "$failures" -ne "$before" ] \
    || printf 'KNOWN %s: the wallet library repeats the address (%s)\n' "$current" "$issue"
}

# The commands a help text lists under HEADING, without the program name.
listed() {
  local program=$1 heading=$2
  shift 2
  "$@" --help | awk -v heading="$heading" -v program="$program" '
    $0 == heading { on = 1; next }
    on && /^$/ { on = 0 }
    on && /^  [a-z]/ {
      sub(/^  /, ""); sub("^" program " ", ""); sub(/  .*$/, ""); print
    }'
}

commands() {
  local c w
  while IFS= read -r c; do
    if [ "$c" = wallet ]; then
      while IFS= read -r w; do
        if [ "$w" = bundle ]; then
          listed singular Commands: "$S" wallet bundle | sed 's/^/singular wallet bundle /'
        else
          echo "singular wallet $w"
        fi
      done < <(listed singular Commands: "$S" wallet)
    else
      echo "singular $c"
    fi
  done < <(listed singular "All commands:" "$S")
  listed open-datum "All commands:" "$O" | sed 's/^/open-datum /'
}

# Every listed command has a case, and every case names a listed command.
uncased() {
  local c
  while IFS= read -r c; do
    [ -n "${covered[$c]:-}" ] || echo "no case for the command: $c"
  done <<<"$1"
  for c in "${!covered[@]}"; do
    grep -qxF -- "$c" <<<"$1" || echo "a case for a command no help lists: $c"
  done
}

# --- the check's own controls: each thing it looks for, planted
broken() {
  echo "the check's own control failed, so nothing below would mean anything: $1"
  exit 2
}
control=$work/cases/control
planted() {
  rm -rf "$control"
  mkdir -p "$control/home"
  : >"$control/stdout"
  : >"$control/stderr"
}
for written in PASSMARK PassMark '%50%41%53%53%4d%41%52%4b' 'PASS%254DARK' \
  'PASS\u004dARK' '"PASS\nMARK"' $'PASS\nMARK' $'http://u:PASS\n       MARK@host' \
  $'PASS\e[31mMARK'; do
  planted
  printf '%s\n' "$written" >"$control/home/file"
  [ "$(search "$control")" = home/file ] || broken "a marker is not found when written: $written"
done
planted
printf '%s\n' "$shown" >"$control/home/file"
[ -z "$(search "$control")" ] || broken "the shown address is taken for a secret"

planted
echo 'the sentence' >"$control/stderr"
[ -n "$(receipted control 'the sentence')" ] || broken "a write without a receipt passes"
echo 'the sentence' >"$control/receipt.json"
[ -z "$(receipted control 'the sentence')" ] || broken "a receipt that says it is refused"

planted
echo "library: $marked" >"$control/stderr"
[ -z "$(beyond control "library: $marked" stderr)" ] || broken "the library's sentence is refused"
echo USERMARK >"$control/home/other"
[ -n "$(beyond control "library: $marked" stderr)" ] || broken "a marker beside the library's sentence passes"
rm "$control/home/other"
echo 'library: fixed' >"$control/stderr"
[ -n "$(beyond control "library: $marked" stderr)" ] || broken "a library that stopped repeating passes"

: >"$work/requests"
[ -n "$(asked)" ] || broken "a case that reached no provider passes"
rm -rf "$control"

# --- the two readers, by flag, by variable and by the wallet configuration file
for program in "singular registry inspect" "open-datum inspect"; do
  covered[$program]=1
  if [ "${program%% *}" = singular ]; then
    read_key=("$S" registry inspect --state-token "$token" --key k)
  else
    read_key=("$O" inspect --state-token "$token" --key k)
  fi
  p=${program// /-}
  traced=(--trace how --trace-to file:trace.log)

  run "$p.flag" "${read_key[@]}" --network-magic 1 --koios-url "$marked" "${traced[@]}"
  hides "Provider: $shown"
  run "$p.flag-json" "${read_key[@]}" --network-magic 1 --koios-url "$marked" --json
  hides "\"provider\":\"$shown\""
  run "$p.variable" CWT_KOIOS_URL="$marked" "${read_key[@]}" --network-magic 1
  hides "Provider: $shown"
  run "$p.file" "${read_key[@]}" --wallet-config "$in/marked.yaml"
  hides "Provider: $shown"

  for form in "${forms[@]}"; do
    run "$p.answers-badly-$form" "${read_key[@]}" --network-magic 1 \
      --koios-url "${at_server[$form]}" "${traced[@]}"
    hides "Provider: $answering"
    judge asked
  done
  run "$p.answers-badly-json" "${read_key[@]}" --network-magic 1 \
    --koios-url "${at_server[all]}" --json
  hides "\"provider\":\"$answering\""
  judge asked

  run "$p.flag-unparsed" "${read_key[@]}" --network-magic 1 --koios-url "$unparsed" "${traced[@]}"
  hides "--koios-url $refused"
  run "$p.variable-unparsed" CWT_KOIOS_URL="$unparsed" "${read_key[@]}" --network-magic 1
  hides "CWT_KOIOS_URL $refused"
  run "$p.file-unparsed" "${read_key[@]}" --wallet-config "$in/unparsed.yaml"
  hides "koios-url in the wallet configuration file $refused"

  # a password holding /, ? or # ends the authority early
  for mark in / '?' '#'; do
    run "$p.password-with-$(printf '%d' "'$mark")" "${read_key[@]}" --network-magic 1 \
      --koios-url "http://USERMARK:12${mark}PASSMARK@127.0.0.1:9/api/v1"
    hides "--koios-url $refused"
  done

  # an address with no secret part is shown byte for byte
  for plain in "$shown" "$shown/" "HTTP://127.0.0.1:9/PATHMARK/api/v1" "http://127.0.0.1:9"; do
    run "$p.plain-$cases" "${read_key[@]}" --network-magic 1 --koios-url "$plain"
    grep -qxF -- "Provider: $plain" "$work/cases/$current/stdout" \
      || fail "$current: the plain address $plain is not shown as given"
  done

  # the file of settings: its text is not quoted back, nor a key that is an address
  run "$p.config-not-json" "${read_key[@]}" --config "$in/quote.json"
  hides "is not JSON"
  run "$p.config-unknown-key" "${read_key[@]}" --config "$in/key.json"
  hides "has no setting"
done

# --- the check of an unsigned bundle
covered["singular bundle-check"]=1
check=("$S" bundle-check "$bundle" --network-magic 1 --receipt report.json
  --trace how --trace-to file:trace.log)
run bundle-check.flag "${check[@]}" --koios-url "$marked"
hides "the provider at $shown could not be read"
for form in "${forms[@]}"; do
  run "bundle-check.answers-badly-$form" "${check[@]}" --koios-url "${at_server[$form]}"
  hides "the provider at $answering could not be read"
  judge asked
done
run bundle-check.flag-unparsed "${check[@]}" --koios-url "$unparsed"
hides "--koios-url $refused"
run bundle-check.variable-unparsed CWT_KOIOS_URL="$unparsed" "${check[@]}"
hides "CWT_KOIOS_URL $refused"

# --- the two programs of the application's refusals harness: each names the flag
harness=(--koios-url "$unparsed" --network-time times --network-magic 42
  --signing-key payment.skey --blueprint "$BP" --state-token "$token"
  --output-directory out)
run refusals.spares "$R" spares "${harness[@]}"
hides "--koios-url $refused"
run refusals.magic "$R" spares --koios-url http://host.invalid --network-time times \
  --network-magic "$unparsed" --signing-key payment.skey --blueprint "$BP" \
  --state-token "$token"
hides "--network-magic is not a number"
run refusals.creation "$R" creation "${harness[@]}"
hides "--koios-url $refused"

# --- the writes. An address refused on the command line stops before there is
# anything to receipt; every other write has to leave its receipt.
write=(--blueprint "$BP" --state-dir state --wallet-address "$address" --bundle out.bundle
  --receipt receipt.json --network-magic 1 --trace how --trace-to file:trace.log)
declare -A arguments=(
  [create]=""
  [insert]="--state-token $token --key k --payload $in/payload.json"
  [update]="--state-token $token --holding $outref --payload $in/payload.json"
  [terminate]="--state-token $token --holding $outref"
  [fold]="--state-token $token"
  [reclaim]="--state-token $token --pending $outref"
  [cleanup]="--state-token $token --pending $outref"
)
for verb in "${!arguments[@]}"; do
  covered["open-datum $verb"]=1
  read -r -a args <<<"${arguments[$verb]}"
  run "open-datum-$verb.flag" "$O" "$verb" "${args[@]}" "${write[@]}" --koios-url "$marked"
  writes "the provider at $shown could not be used"
  for form in "${forms[@]}"; do
    run "open-datum-$verb.answers-badly-$form" "$O" "$verb" "${args[@]}" "${write[@]}" \
      --koios-url "${at_server[$form]}"
    writes "the provider at $answering could not be used"
    judge asked
  done
  run "open-datum-$verb.flag-unparsed" "$O" "$verb" "${args[@]}" "${write[@]}" --koios-url "$unparsed"
  hides "--koios-url $refused"
  run "open-datum-$verb.variable-unparsed" CWT_KOIOS_URL="$unparsed" "$O" "$verb" "${args[@]}" "${write[@]}"
  hides "CWT_KOIOS_URL $refused"
done

covered["singular registry create"]=1
create=("$S" registry create --blueprint "$BP" --application-policy "$(printf '00%.0s' {1..28})"
--wallet-address "$address" --bundle out.bundle --network-magic 1)
run registry-create.flag "${create[@]}" --koios-url "$marked"
hides "registry creation needs an application"
run registry-create.flag-unparsed "${create[@]}" --koios-url "$unparsed"
hides "--koios-url $refused"

# --- going on with a saved run. `continue` takes the vault of the run and no
# other signer. The vault is made in the check's own folder, on the development
# network, with a passphrase that protects nothing. It holds no saved run, so
# every case here stops before the provider is contacted.
(cd "$in" && env -i "PATH=$PATH" "HOME=$in" CWT_PASSPHRASE=weak \
  "$S" wallet create --out "$in/continue.vault" --network-magic 42 \
  >/dev/null 2>&1 </dev/null) || true
[ -s "$in/continue.vault" ] || fail "the vault of the continue cases was not made"
printf 'koios-url: "%s"\nnetwork-magic: 42\n' "$marked" >"$in/marked-development.yaml"
saved=$(printf 'ab%.0s' {1..32})
unsaved="no saved bundle of that hash for this wallet on network 42"
for program in "singular registry continue" "open-datum continue"; do
  covered[$program]=1
  if [ "${program%% *}" = singular ]; then
    again=("$S" registry continue "$saved")
  else
    again=("$O" continue "$saved")
  fi
  again+=(--signing-key-vault "$in/continue.vault" --state-dir state
    --receipt receipt.json --trace how --trace-to file:trace.log)
  p=${program// /-}

  run "$p.flag" CWT_PASSPHRASE=weak "${again[@]}" --network-magic 42 --koios-url "$marked"
  writes "$unsaved"
  run "$p.variable" CWT_PASSPHRASE=weak CWT_KOIOS_URL="$marked" "${again[@]}" --network-magic 42
  writes "$unsaved"
  run "$p.file" CWT_PASSPHRASE=weak "${again[@]}" --wallet-config "$in/marked-development.yaml"
  writes "$unsaved"
  run "$p.flag-unparsed" CWT_PASSPHRASE=weak "${again[@]}" --network-magic 42 --koios-url "$unparsed"
  hides "--koios-url $refused"
  run "$p.variable-unparsed" CWT_PASSPHRASE=weak CWT_KOIOS_URL="$unparsed" "${again[@]}" --network-magic 42
  hides "CWT_KOIOS_URL $refused"
done

# --- the wallet commands that reach the provider
covered["singular wallet submit"]=1
covered["singular wallet send"]=1
submit=("$S" wallet submit "$bundle" --network-magic 1 --receipt receipt.json --json
  --confirm-timeout 5)
send=("$S" wallet send --to "$address 2 ada" --from "$address" --bundle out.bundle --network-magic 1)
run wallet-submit.flag "${submit[@]}" --koios-url "$marked"
writes "the network of the provider is not known"
run wallet-submit.answers-badly "${submit[@]}" --koios-url "${at_server[all]}"
writes "the network of the provider is not known"
judge asked
run wallet-send.flag "${send[@]}" --koios-url "$marked"
hides "the provider cannot establish its network"
run wallet-send.answers-badly "${send[@]}" --koios-url "${at_server[all]}"
hides "the provider cannot establish its network"
judge asked
unreadable="not a base URL: $unparsed"
run wallet-submit.flag-unparsed "${submit[@]}" --koios-url "$unparsed"
library_repeats cardano-wallet-tools#126 \
  "the network of the provider is not known ($unreadable)" stderr stdout receipt.json
run wallet-send.flag-unparsed "${send[@]}" --koios-url "$unparsed"
library_repeats cardano-wallet-tools#126 \
  "the provider cannot establish its network ($unreadable)" stderr

# --- the wallet commands that take no provider: given one by variable and by
# file, they write no part of it
offline() {
  local command=$1 text=$2
  shift 2
  covered["singular wallet $command"]=1
  run "wallet-${command// /-}.variable" CWT_KOIOS_URL="$marked" CWT_NETWORK_MAGIC=1 "$@"
  hides "$text"
  run "wallet-${command// /-}.file" CWT_CONFIG_FILE="$in/marked.yaml" "$@"
  hides "$text"
}
offline seal "no-such-key" "$S" wallet seal --signing-key no-such-key --out vault
offline sign-tx "no-such-key" "$S" wallet sign-tx --signing-key no-such-key
offline address "no-such-key" "$S" wallet address --signing-key no-such-key --network-magic 1
offline local-overlay "no-such-key" "$S" wallet local-overlay --signing-key no-such-key --network-magic 1
offline sign "no-such-key" "$S" wallet sign "$bundle" --signing-key no-such-key
offline create "passphrase" "$S" wallet create --out vault --network-magic 1
offline "bundle check" "ok: transactions=" "$S" wallet bundle check "$bundle"

# --- a command line that repeats a word
words() {
  local name=$1 text=$2
  shift 2
  run "$name" "$@"
  hides "$text"
}
words singular.first-word "not a command singular supports: $shown" "$S" "$marked"
words singular.first-word-unparsed "not a command singular supports: $withheld" "$S" "$unparsed"
words singular.stray-word "not a command singular supports: registry inspect $shown" \
  "$S" registry inspect --network-magic 1 --koios-url "$shown" "$marked"
words bundle-check.stray-word "bundle-check $bundle $shown" "$S" bundle-check "$bundle" \
  --network-magic 1 --koios-url "$shown" "$marked"
words open-datum.first-word "not a command singular supports: $shown" "$O" "$marked"
words open-datum.stray-word "not a command singular supports: inspect $shown" \
  "$O" inspect --network-magic 1 --koios-url "$shown" "$marked"
words open-datum.stray-word-unparsed "not a command singular supports: inspect $withheld" \
  "$O" inspect --network-magic 1 --koios-url "$shown" "$unparsed"
words singular.flag-shaped-word "$withheld is not a flag singular reads" \
  "$S" registry inspect --network-magic 1 "--$marked"
words open-datum.flag-shaped-word "$withheld is not a flag singular reads" \
  "$O" inspect --network-magic 1 "--$marked"
# `singular wallet <address>`: the wallet library's refusal of an unknown word
run wallet.first-word "$S" wallet "$marked"
library_repeats "not named in cardano-wallet-tools#126" "Unrecognised command: $marked" stderr

listing=$(commands)
[ "$(grep -c . <<<"$listing")" -ge 16 ] || fail "the help texts list too few commands: $listing"
uncased "$listing" >"$work/uncased"
while IFS= read -r line; do fail "$line"; done <"$work/uncased"
[ -n "$(uncased "$listing
singular planted-command")" ] || fail "the coverage check accepts a command with no case"

# --- what is sent to the provider, for each kind of address
# sent NAME ADDRESS [FLAG ...] : the request lines one read produced
sent() {
  local name=$1 url=$2
  shift 2
  run "sent-$name" "$S" registry inspect --state-token "$token" --key k --network-magic 1 \
    --koios-url "$url" "$@"
  hides "Provider: $answering"
  sort -u "$work/requests" >"$work/sent-$name"
}
# as_sent NAME EXPECTED
as_sent() {
  diff <(printf '%s\n' "$2") "$work/sent-$1" >"$work/diff" \
    || fail "sent-$1: the request changed: $(tr '\n' ' ' <"$work/diff")"
}
sent plain "$answering"
sent userinfo "${at_server[userinfo]}"
sent query "${at_server[query]}"
sent fragment "${at_server[fragment]}"
sent token "$answering" --koios-token-file "$in/token"
for name in plain userinfo query fragment token; do
  [ -s "$work/sent-$name" ] || fail "sent-$name: the server received nothing"
  printf 'SENT %s: %s\n' "$name" "$(tr '\n' ';' <"$work/sent-$name")"
done

# The lines the build before this change sent, taken from its run of this check.
# A query or a fragment displaces the endpoint the library appends, so those two
# ask for the base path.
with_endpoint='GET /PATHMARK/api/v1/genesis authorization=None'
base_only='GET /PATHMARK/api/v1 authorization=None'
as_sent plain "$with_endpoint"
as_sent userinfo "$with_endpoint"
as_sent query "$base_only"
as_sent fragment "$base_only"
as_sent token 'GET /PATHMARK/api/v1/genesis authorization=Bearer BEARERTOKEN'

# --- the address as given has two readers in the code that ships: the adapter
# that configures the provider's library, and the mounted wallet's variables
# uses of the address as given, by file; an import statement is not a use
raw_readers() {
  (cd "$1" && grep -rlw addressAsGiven --include='*.hs' \
    --exclude-dir=test --exclude-dir=e2e-test --exclude-dir=contract-test \
    --exclude-dir=devnet --exclude-dir=private-facade --exclude-dir=refusals \
    --exclude-dir=provider-address-control \
    --exclude-dir='dist*' offchain applications/*/offchain \
    | LC_ALL=C sort \
    | while read -r file; do
      uses=$(awk '/^import / { importing = 1; next }
        importing && /^[[:space:]]/ { next }
        { importing = 0; print }' "$file" \
        | { grep -ow addressAsGiven || true; } | wc -l)
      [ "$uses" -eq 0 ] || echo "$file $uses"
    done) || true
}
expected='offchain/cli/src/Singular/CLI/WalletMount.hs 1
offchain/koios-http/src/Singular/Registry/LocknessKoios.hs 2
offchain/singular-ledger-provider/src/Singular/Registry/ProviderAddress.hs 4'
readers=$(raw_readers "$source_root")
[ "$readers" = "$expected" ] \
  || fail "the address as given is used by (file and count): $(tr '\n' ' ' <<<"$readers")"
mkdir -p "$work/planted/offchain/cli/src" "$work/planted/applications/planted/offchain"
printf '%s\n' 'import Singular.Registry.ProviderAddress (addressAsGiven)' \
  'import Singular.Registry.ProviderAddress' '    ( addressAsGiven' '    )' '' \
  'url = addressAsGiven address' >"$work/planted/offchain/cli/src/Planted.hs"
[ "$(raw_readers "$work/planted")" = 'offchain/cli/src/Planted.hs 1' ] \
  || fail "the check of readers does not see a planted one"

# a further use in a file that already reads it has to be seen too
mkdir -p "$work/again/applications/planted/offchain"
while read -r reader _; do
  mkdir -p "$work/again/${reader%/*}"
  cp "$source_root/$reader" "$work/again/$reader"
done <<<"$expected"
[ "$(raw_readers "$work/again")" = "$expected" ] \
  || fail "a copy of the readers does not read as the sources do"
echo 'again = addressAsGiven address' >>"$work/again/offchain/cli/src/Singular/CLI/WalletMount.hs"
[ "$(raw_readers "$work/again")" != "$expected" ] \
  || fail "the check of readers does not see a further use in a listed file"

printf '%s cases, %s failures\n' "$cases" "$failures"
[ "$failures" -eq 0 ]
