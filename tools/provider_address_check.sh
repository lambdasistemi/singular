#!/usr/bin/env bash
# The provider's address never shows a user, a password, a query or a fragment.
#
# Every command of `singular` and `open-datum`, and of the mounted wallet tree,
# is run with an address that carries a marker in each of those parts. Every
# file a run leaves (standard output, standard error, receipts, traces, state,
# bundles, the home directory) is searched for the markers. Each case also
# names the sentence of the place it has to reach, so a case that stops short
# fails; and the commands are read from each program's own help, so a command
# without a case fails.
#
# A second part records, on a local server, the requests each kind of address
# produces: what is sent to the provider does not depend on what is shown.
#
# Usage: tools/provider_address_check.sh SINGULAR OPEN_DATUM BLUEPRINT BUNDLE
set -euo pipefail

S=$1
O=$2
BP=$3
bundle=$(realpath "$4")

work=$(mktemp -d)
server=
cleanup() {
  [ -z "$server" ] || kill "$server" 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
mkdir -p "$work/cases" "$work/inputs"
in=$work/inputs

secrets='USERMARK|PASSMARK|TOKENMARK|FRAGMARK'
marked='http://USERMARK:PASSMARK@127.0.0.1:9/PATHMARK/api/v1?token=TOKENMARK#FRAGMARK'
shown='http://127.0.0.1:9/PATHMARK/api/v1'
unparsed='htp//USERMARK:PASSMARK@host?token=TOKENMARK#FRAGMARK'
withheld='(an address, not shown)'
refused='is not an http or https address'

address=addr_test1vz2fxv2umyhttkxyxp8x0dlpdt3k6cwng5pxj3jhsydzerspjrlsz
token=f2eda709c815f04752ac946de58c53fe40801a34cfff99c6614b687a.$(printf 'ab%.0s' {1..32})
outref="$(printf '00%.0s' {1..32})#0"

printf '{"a":1}\n' >"$in/payload.json"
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
  (cd "$d" && timeout 120 env -i "PATH=$PATH" "HOME=$d/home" \
    "XDG_CONFIG_HOME=$d/home/.config" "XDG_STATE_HOME=$d/home/.state" \
    "$@" >stdout 2>stderr </dev/null) || true
}

leaked() { grep -rEl -- "$secrets" "$work/cases/$1" 2>/dev/null | sed "s|^$work/cases/$1/||" | sort | tr '\n' ' ' || true; }

# The current run reached the place that says TEXT and wrote no marker.
hides() {
  local files
  grep -qF -- "$1" "$work/cases/$current/stdout" "$work/cases/$current/stderr" \
    || fail "$current: did not say: $1"
  files=$(leaked "$current")
  [ -z "$files" ] || fail "$current: a secret part of the address is in: $files"
}

# The wallet library's own output, which this repository cannot change. The
# case holds while the library repeats the address, and fails when it stops,
# so that the pin that fixes it turns it into an ordinary case.
library_repeats() {
  local issue=$1 text=$2
  grep -qF -- "$text" "$work/cases/$current/stdout" "$work/cases/$current/stderr" \
    || fail "$current: did not say: $text"
  if [ -n "$(leaked "$current")" ]; then
    printf 'KNOWN %s: the wallet library repeats the address (%s)\n' "$current" "$issue"
  else
    fail "$current: the wallet library no longer repeats the address: make this an ordinary case"
  fi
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

# --- the checker's own controls: it sees a marker, and it sees a missing case
mkdir -p "$work/cases/control/home"
echo PASSMARK >"$work/cases/control/home/planted"
[ "$(leaked control)" = "home/planted " ] || {
  echo "the search does not find a planted marker: nothing below would mean anything"
  exit 2
}
rm -rf "$work/cases/control"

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
check=("$S" bundle-check "$bundle" --network-magic 1)
run bundle-check.flag "${check[@]}" --koios-url "$marked" --receipt report.json \
  --trace how --trace-to file:trace.log
hides "the provider at $shown could not be read"
run bundle-check.flag-unparsed "${check[@]}" --koios-url "$unparsed" --receipt report.json
hides "--koios-url $refused"
run bundle-check.variable-unparsed CWT_KOIOS_URL="$unparsed" "${check[@]}"
hides "CWT_KOIOS_URL $refused"

# --- the writes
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
  hides "the provider at $shown could not be used"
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

# --- the wallet commands that reach the provider
covered["singular wallet submit"]=1
covered["singular wallet send"]=1
submit=("$S" wallet submit "$bundle" --network-magic 1 --receipt receipt.json --json
  --confirm-timeout 5)
send=("$S" wallet send --to "$address 2 ada" --from "$address" --bundle out.bundle --network-magic 1)
run wallet-submit.flag "${submit[@]}" --koios-url "$marked"
hides "the network of the provider is not known"
run wallet-send.flag "${send[@]}" --koios-url "$marked"
hides "the provider cannot establish its network"
run wallet-submit.flag-unparsed "${submit[@]}" --koios-url "$unparsed"
library_repeats cardano-wallet-tools#126 "not a base URL"
run wallet-send.flag-unparsed "${send[@]}" --koios-url "$unparsed"
library_repeats cardano-wallet-tools#126 "not a base URL"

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
run wallet.first-word "$S" wallet "$marked"
library_repeats "outside cardano-wallet-tools#126" "Unrecognised command"

listing=$(commands)
[ "$(grep -c . <<<"$listing")" -ge 16 ] || fail "the help texts list too few commands: $listing"
uncased "$listing" >"$work/uncased"
while IFS= read -r line; do fail "$line"; done <"$work/uncased"
[ -n "$(uncased "$listing
singular planted-command")" ] || fail "the coverage check accepts a command with no case"

# --- what is sent to the provider, for each kind of address
cat >"$in/server.py" <<'PY'
import http.server, sys

log, port = sys.argv[1], sys.argv[2]


class Handler(http.server.BaseHTTPRequestHandler):
    def answer(self):
        self.rfile.read(int(self.headers.get("content-length") or 0))
        with open(log, "a") as out:
            out.write("%s %s authorization=%s\n" % (self.command, self.path, self.headers.get("authorization")))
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
python3 -I "$in/server.py" "$work/requests" "$work/port" &
server=$!
for _ in $(seq 100); do
  [ -s "$work/port" ] && break
  sleep 0.1
done
port=$(cat "$work/port")
printf 'BEARERTOKEN\n' >"$in/token"

# sent NAME ADDRESS [FLAG ...] : the request lines one read produced
sent() {
  local name=$1 url=$2
  shift 2
  : >"$work/requests"
  run "sent-$name" "$S" registry inspect --state-token "$token" --key k --network-magic 1 \
    --koios-url "$url" "$@"
  sort -u "$work/requests" >"$work/sent-$name"
}
# as_sent NAME EXPECTED
as_sent() {
  diff <(printf '%s\n' "$2") "$work/sent-$1" >"$work/diff" \
    || fail "sent-$1: the request changed: $(tr '\n' ' ' <"$work/diff")"
}
base=127.0.0.1:$port/PATHMARK/api/v1
sent plain "http://$base"
sent userinfo "http://USERMARK:PASSMARK@$base"
sent query "http://$base?token=TOKENMARK"
sent fragment "http://$base#FRAGMARK"
sent token "http://$base" --koios-token-file "$in/token"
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

printf '%s cases, %s failures\n' "$cases" "$failures"
[ "$failures" -eq 0 ]
