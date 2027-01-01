#!/usr/bin/env bash
# The registration journey of the proved design (#742): a registry of open
# datum is created, keys are booked, folded, updated, terminated, reclaimed and cleaned up through
# the packaged `singular` and `open-datum` programs on a generated development
# network, and the chain is read afterwards by a program that takes nothing
# from any command.
#
# usage: no_pin_registration_journey.sh SINGULAR OPEN_DATUM DEVNET BLUEPRINT CHAIN_VIEW [HARNESS] WORKDIR
#
# SINGULAR, OPEN_DATUM and DEVNET are executables, BLUEPRINT is the release's
# compiled validators (plutus.json), CHAIN_VIEW is tools/no_pin_chain_view.py
# HARNESS is the no-pin-refusals program, whose `book` makes the bookings with a
# pointer refund address that the commands refuse to make; without it those
# bookings are not run. WORKDIR is the directory the receipts are kept in. The node and its
# record of the chain live under ${TMPDIR:-/tmp}, which must be short enough
# for a unix socket path, and are removed on exit.
#
# Carol creates registries, Alice books, Bob folds, Dave cleans up and Erin
# creates from another wallet's publications without ever publishing. Each
# runs every command as a separate process in a working directory and
# a home of their own, with nothing in the environment but that home. The
# registry parameters make the journey wait minutes: a registration is folded
# within a minute of its booking, can be taken back for the next three, and can
# be cleaned up by anyone after that.
#
#   creation      the first registry of the application publishes the state and
#                 request scripts and creates the registry; a later registry
#                 sends the creation alone and references the live copies
#   fold          a registration is folded by Bob alone, from the network, the
#                 release, the registry's name and his own key: nothing of the
#                 booker's is in the folder's directories, the fold's signer is
#                 not the booker, and the holding at the committed address holds
#                 the key's token, the payload and exactly the deposit
#   reclaim       a registration is taken back inside its window by the refund
#                 address, which gets everything back
#   cleanup       a registration is cleaned up after its window by a wallet that
#                 is not the refund address; the deposit returns to the refund
#                 address
#   termination   the controller updates the holding and books termination,
#                 donating its deposit; a second wallet in fresh directories
#                 folds the public request and receives its whole value after
#                 its fee; booking the registration of that terminated key is
#                 refused before anything is signed
#   stake part    a booking staged for an address with a stake part is signed
#                 elsewhere and submitted, funded from that address; its reclaim
#                 and another's cleanup pay the whole address
#   pointer       bookings with a pointer refund address are reclaimed and
#                 cleaned up, paying the whole pointer address
#   controls      each assertion above, handed altered input, fails
#
# Every verdict is computed from the chain's own record or from files; none is
# typed. The verdict table is WORKDIR/verdicts.md, the creation measurement
# WORKDIR/creation-measurement.json and the story in words WORKDIR/receipt.md.
# A setup failure (no node, no socket) exits
# 3 and is never a verdict; any clause that does not hold exits 1.
# shellcheck disable=SC2016 # single-quoted jq programs name jq variables, never shell ones
set -euo pipefail

[ "$#" -eq 6 ] || [ "$#" -eq 7 ] || {
  echo "usage: $0 SINGULAR OPEN_DATUM DEVNET BLUEPRINT CHAIN_VIEW [HARNESS] WORKDIR" >&2
  exit 2
}
singular="$1"
open_datum="$2"
devnet="$3"
blueprint_source="$4"
chain_view="$5"
harness=""
if [ "$#" -eq 7 ]; then
  harness="$6"
  work="$7"
else
  work="$6"
fi
# The bech32 text of a test-network address made from a key: "staked" adds a
# stake key to an enterprise address, "pointer" a pointer to a key hash.
address_variant() { # staked|restaked ENTERPRISE-ADDRESS | pointer KEY-HASH-HEX
  python3 -I - "$1" "$2" <<'PY'
import sys

SYMBOLS = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
HRP = "addr_test"


def checksum(values):
    total = 1
    for value in values:
        top = total >> 25
        total = (total & 0x1FFFFFF) << 5 ^ value
        for bit, generator in enumerate(
            (0x3B6A57B2, 0x26508E6D, 0x1EA119FA, 0x3D4233DD, 0x2A1462B3)
        ):
            total ^= generator if top >> bit & 1 else 0
    return total


def regroup(data, width, wanted, pad):
    held, bits, out = 0, 0, []
    for value in data:
        held = (held << width | value) & 0xFFFFFF
        bits += width
        while bits >= wanted:
            bits -= wanted
            out.append(held >> bits & (1 << wanted) - 1)
    if pad and bits:
        out.append(held << (wanted - bits) & (1 << wanted) - 1)
    return out


def natural(number):
    groups = [number & 127]
    while number >> 7:
        number >>= 7
        groups.insert(0, number & 127 | 128)
    return bytes(groups)


kind, given = sys.argv[1], sys.argv[2]
stakes = {"staked": b"\x33", "restaked": b"\x44"}
if kind in stakes:
    data = [SYMBOLS.index(c) for c in given.rpartition("1")[2][:-6]]
    payment = bytes(regroup(data, 5, 8, False))[1:29]
    payload = b"\x00" + payment + stakes[kind] * 28
else:
    pointer = natural(2498243) + natural(27) + natural(3)
    payload = b"\x40" + bytes.fromhex(given) + pointer
values = regroup(payload, 8, 5, True)
prefix = [ord(c) >> 5 for c in HRP] + [0] + [ord(c) & 31 for c in HRP]
total = checksum(prefix + values + [0] * 6) ^ 1
values += [total >> 5 * (5 - i) & 31 for i in range(6)]
print(HRP + "1" + "".join(SYMBOLS[v] for v in values))
PY
}
rig_name=journey
# The bundle signer keeps its key in a vault. Fund only the public address the
# packaged wallet command prints; no key is exported for the devnet harness.
prepare_extra_funding() {
  mkdir -p "$work/actors/erin/cwd" "$work/actors/erin/home"
  od -An -tx1 -N32 /dev/urandom | tr -d ' \n' >"$work/actors/erin/cwd/erin.skey"
  actors+=(erin)
  fund+=(--fund-skey "$work/actors/erin/cwd/erin.skey")
  bundle_address="$(env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
    "$singular" wallet create --out "$work/actors/alice/cwd/bundle.vault" \
    --network-magic 42 --passphrase-fd 3 3<<<'journey bundle signer')"
  fund+=(--fund-address "$bundle_address:3:2000000000")
  # the same payment key with a stake key: funds of its own
  staked="$(address_variant staked "$bundle_address")"
  fund+=(--fund-address "$staked:2:2000000000")
}
# shellcheck source=tools/no_pin_rig.sh
# shellcheck disable=SC1091 # resolved from this script's own directory at runtime
source "$(dirname "$0")/no_pin_rig.sh"
# shellcheck source=tools/shared_publication_checks.sh
# shellcheck disable=SC1091
source "$(dirname "$0")/shared_publication_checks.sh"

# The assertions, as functions of files and values so that a control can hand
# each one altered input.
receipt_steps_are() { jq -e --argjson steps "$2" '[.submissions[].step] == $steps and all(.submissions[]; .case == "included" and .observed == true)' "$1"; }
scripts_published_are() { jq -e --argjson want "$2" '[.scripts[].published] == $want' "$1"; }
# The outputs of a transaction that carry a reference script.
script_outputs_of() { jq -c '[.outputs[] | select(.script) | .ref]' "$1"; }
refs_equal() { jq -e -n --argjson a "$1" --argjson b "$2" '($a | sort) == ($b | sort) and ($a | length) > 0'; }
# The transaction reads exactly these outputs by reference.
reads_refs() { jq -e --argjson want "$2" '[.referenceInputs[].ref] | sort == ($want | sort)' "$1"; }
mints() { jq -e --arg p "$2" --arg n "$3" --argjson q "$4" 'any(.mint[]; .policy == $p and .name == $n and .quantity == $q)' "$1"; }
# Nothing unspent carries the asset.
none_unspent_with() { jq -e --arg p "$2" --arg n "$3" '[.outputs[] | select(any(.assets[]; .policy == $p and .name == $n))] | length == 0' "$1"; }
one_unspent_with() { jq -e --arg p "$2" --arg n "$3" '[.outputs[] | select(any(.assets[]; .policy == $p and .name == $n))] | length == 1' "$1"; }
# The holding the fold delivered: the one output of the fold that carries a
# token of the registry other than its state token, with the key's token alone,
# at the committed address, with the deposit and no more, and the key, the
# controller, the deposit and the payload in its datum.
holding_is() { # FOLD-TX STATE-POLICY STATE-NAME KEYHEX CONTROLLER DEPOSIT PAYLOAD-JSON
  jq -e --arg sp "$2" --arg sn "$3" --arg key "$4" --arg ctl "$5" --argjson deposit "$6" --argjson payload "$7" --arg app "$application_hash" '
    [.outputs[] | select(any(.assets[]; .policy == $sp and .name != $sn))] as $holdings
    | ($holdings | length) == 1
    and ($holdings[0]
      | (.assets | length) == 1 and .assets[0].policy == $sp and .assets[0].quantity == 1
      and .credential == {type: "script", hash: $app}
      and .lovelace == $deposit
      and .datum.constructor == 2
      and .datum.fields[0].fields[2] == {bytes: $key}
      and .datum.fields[0].fields[3] == {bytes: $ctl}
      and .datum.fields[0].fields[4] == {int: $deposit}
      and .datum.fields[1] == $payload)' "$1"
}
# The ref of that holding.
holding_ref() { jq -r --arg sp "$2" --arg sn "$3" '[.outputs[] | select(any(.assets[]; .policy == $sp and .name != $sn))][0].ref' "$1"; }
# The state output after a fold: unspent, one, with this root.
state_is() { # UNSPENT STATE-POLICY STATE-NAME ROOT
  jq -e --arg sp "$2" --arg sn "$3" --arg root "$4" '
    [.outputs[] | select(any(.assets[]; .policy == $sp and .name == $sn))] as $states
    | ($states | length) == 1 and $states[0].datum == {constructor: 0, fields: [{bytes: $root}]}' "$1"
}
# Everything the request returned went to the refund address.
paid_to() { # TX ADDRESS LOVELACE
  jq -e --arg a "$2" --argjson l "$3" 'any(.outputs[]; .address == $a and .lovelace == $l and (.assets | length) == 0)' "$1"
}
signed_by_only() { jq -e --argjson want "$2" '(.signers | sort) == ($want | sort) and (.signers | length) > 0' "$1"; }
signed_by_none_of() { jq -e --argjson not "$2" '(.signers | length) > 0 and ([.signers[] | select(. as $s | $not | index($s))] | length) == 0' "$1"; }
spends_ref() { jq -e --arg r "$2" 'any(.inputs[]; .ref == $r)' "$1"; }
listing_is() { # FILE LINE...
  local file="$1"
  shift
  diff -u <(printf '%s\n' "$@") "$file"
}
# The transaction burns the approval and nothing unspent carries it.
burned_and_gone() { # TX UNSPENT POLICY NAME
  mints "$1" "$3" "$4" -1 && none_unspent_with "$2" "$3" "$4"
}
# Each of these approvals is gone from the unspent outputs.
both_gone() { # UNSPENT POLICY NAME POLICY NAME
  none_unspent_with "$1" "$2" "$3" && none_unspent_with "$1" "$4" "$5"
}
# The transaction read exactly the live copies and created no reference script.
reads_and_creates_no_script() { # TX REFS
  reads_refs "$1" "$2" && [ "$(script_outputs_of "$1")" = "[]" ]
}
all_distinct() { [ "$(printf '%s\n' "$@" | sort -u | wc -l)" = "$#" ]; }
# These pending registrations are the unspent outputs of the request validator
# that hold the deposit and the tip.
pendings_hold() { # UNSPENT TOTAL REF...
  local unspent="$1" total="$2"
  shift 2
  jq -e --arg app "$application_hash" --argjson total "$total" --argjson refs "$(printf '%s\n' "$@" | jq -R . | jq -sc .)" '
    [.outputs[] | select(.ref as $r | $refs | index($r))] as $found
    | ($found | length) == ($refs | length)
    and all($found[]; .credential == {type: "script", hash: $app} and .lovelace == $total)' "$unspent"
}

# ------------------------------------------------------------------
# 1. The first registry of the application
# ------------------------------------------------------------------
leg="creation"
as carol create-first "$open_datum" create --blueprint plutus.json \
  --process-time 60000 --reclaim-time 180000 --booking-width 60000
token="$(field create-first .stateToken)"
[[ "$token" =~ ^[0-9a-f]{56}\.[0-9a-f]{64}$ ]] || setup_fail "the first creation printed no state token"
state_policy="${token%%.*}"
state_name="${token##*.}"
say "registry $token created"
publish_state_tx="$(tx_of create-first publish-state-script)"
publish_request_tx="$(tx_of create-first publish-application-script)"
create_tx="$(tx_of create-first create)"
view_tx first-publish-state "$publish_state_tx"
view_tx first-publish-request "$publish_request_tx"
view_tx first-create "$create_tx"
state_reference="$(field create-first '.scripts[] | select(.script == "state") | .reference')"
application_reference="$(field create-first '.scripts[] | select(.script == "application") | .reference')"
live_copies="$(jq -c -n --arg s "$state_reference" --arg a "$application_reference" '[$s, $a]')"
check "the first registry sends the state publication, the request publication and the creation, each included and observed" \
  receipt_steps_are "$receipts/create-first.json" '["publish-state-script","publish-application-script","create"]'
check "the publications and the creation are distinct transactions" \
  all_distinct "$publish_state_tx" "$publish_request_tx" "$create_tx"
check "it publishes both scripts" scripts_published_are "$receipts/create-first.json" '[true,true]'
check "the chain holds the state reference script in the first publication" \
  refs_equal "$(script_outputs_of "$chain_dir/first-publish-state.tx.json")" "[\"$state_reference\"]"
check "the chain holds the request reference script in the second publication" \
  refs_equal "$(script_outputs_of "$chain_dir/first-publish-request.tx.json")" "[\"$application_reference\"]"
control "one transaction named twice is not two publications and a creation" \
  all_distinct "$publish_state_tx" "$publish_state_tx" "$create_tx"
control "the first publication does not carry both scripts" \
  refs_equal "$(script_outputs_of "$chain_dir/first-publish-state.tx.json")" "$live_copies"
control "the second publication does not carry the state script" \
  refs_equal "$(script_outputs_of "$chain_dir/first-publish-request.tx.json")" "[\"$state_reference\"]"
check "the creation reads both live copies by reference" reads_refs "$chain_dir/first-create.tx.json" "$live_copies"
check "the creation mints the registry's state token" mints "$chain_dir/first-create.tx.json" "$state_policy" "$state_name" 1
control "a creation that sent the creation alone is not the first registry's" \
  receipt_steps_are "$receipts/create-first.json" '["create"]'
control "a first registry that published nothing is not this one" scripts_published_are "$receipts/create-first.json" '[false,false]'
control "other live copies are not the ones the creation read" reads_refs "$chain_dir/first-create.tx.json" '["0000000000000000000000000000000000000000000000000000000000000000#0"]'

# ------------------------------------------------------------------
# A registration built as a bundle, signed offline and submitted separately
# ------------------------------------------------------------------
leg="bundle submission"
(
  cd "$work/actors/alice/cwd"
  printf '%s\n' '{"name":"bundle"}' >bundle-payload.json
  build_status=0
  env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
    "$timeout_bin" 900 "$open_datum" insert --blueprint plutus.json \
    --state-token "$token" --key journey-bundle --payload bundle-payload.json --deposit 2100000 \
    --wallet-address "$bundle_address" --bundle booking.json "${node[@]}" \
    >"$receipts/bundle-build.json" 2>"$receipts/bundle-build.err" || build_status=$?
  [ "$build_status" = 19 ]
  jq -e '.outcome == "waiting-for-signatures"' "$receipts/bundle-build.json" >/dev/null
  env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
    "$timeout_bin" 900 "$singular" wallet sign booking.json --signing-key-vault bundle.vault \
    --out bundle-witnesses --passphrase-fd 3 3<<<'journey bundle signer' \
    >"$receipts/bundle-sign.out" 2>"$receipts/bundle-sign.err"
  env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
    "$timeout_bin" 900 "$singular" wallet submit booking.json --witnesses bundle-witnesses "${node[@]}" \
    >"$receipts/bundle-submit.json" 2>"$receipts/bundle-submit.err"
)
bundle_tx="$(jq -er '.transactions[0].identity' "$work/actors/alice/cwd/booking.json")"
view_tx bundle-submit "$bundle_tx"
check "wallet submit sends and observes the transaction built by insert and signed by wallet sign" \
  jq -e --arg tx "$bundle_tx" '.outcome == "success" and (.transactions | length) == 1 and .transactions[0].identity == $tx and .transactions[0].outcome == "confirmed" and .transactions[0].how == "sent" and .transactions[0].chainPoint != null and .transactions[0].confirmations > 0' "$receipts/bundle-submit.json"
check "the chain independently holds that same transaction" \
  jq -e --arg tx "$bundle_tx" '.id == $tx' "$chain_dir/bundle-submit.tx.json"
control "a different transaction is not the submitted booking" \
  jq -e --arg tx "$(printf '%064d' 0)" '.id == $tx' "$chain_dir/bundle-submit.tx.json"

# ------------------------------------------------------------------
# A payment by the shared wallet command, on the same chain
# ------------------------------------------------------------------
leg="wallet send"
send_amount=5000000
send_payee="$(env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
  "$singular" wallet create --out "$work/actors/alice/cwd/payee.vault" \
  --network-magic 42 --passphrase-fd 3 3<<<'journey payee')"
(
  cd "$work/actors/alice/cwd"
  env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
    "$timeout_bin" 900 "$singular" wallet send --to "$send_payee $((send_amount / 1000000)) ada" --yes \
    --signing-key-vault bundle.vault --passphrase-fd 3 "${node[@]}" \
    3<<<'journey bundle signer' >"$receipts/wallet-send.out" 2>"$receipts/wallet-send.err"
)
send_tx="$(cat "$receipts/wallet-send.out")"
check "wallet send prints the identity of the transaction it sent" \
  grep -Eq '^[0-9a-f]{64}$' "$receipts/wallet-send.out"
view_tx wallet-send "$send_tx"
check "the chain holds the payment to the payee, for the amount asked" \
  paid_to "$chain_dir/wallet-send.tx.json" "$send_payee" "$send_amount"
control "a payment of another amount is not what the chain holds" \
  paid_to "$chain_dir/wallet-send.tx.json" "$send_payee" "$((send_amount + 1))"

# ------------------------------------------------------------------
# 2. Alice books three keys
# ------------------------------------------------------------------
leg="booking"
deposit=2100000
tip=1000000
printf '%s\n' '{"name":"alice"}' >"$work/actors/alice/cwd/payload.json"
payload_data='{"map":[[{"bytes":"6e616d65"},{"bytes":"616c696365"}]]}'
hex_of() { printf '%s' "$1" | od -An -tx1 | tr -d ' \n'; }
# The key to be folded is booked last: a fold has to land before the process
# deadline of its booking.
for kind in reclaim cleanup fold; do
  as alice "book-$kind" "$open_datum" insert --blueprint plutus.json \
    --state-token "$token" --key "journey-$kind" --payload payload.json \
    --deposit "$deposit" --tip "$tip"
done
fold_pending="$(field book-fold .pending)"
reclaim_pending="$(field book-reclaim .pending)"
cleanup_pending="$(field book-cleanup .pending)"
view_tx book-fold "${fold_pending%%#*}"
view_tx book-reclaim "${reclaim_pending%%#*}"
view_tx book-cleanup "${cleanup_pending%%#*}"
refund_address="$(field book-fold .refundAddress)"
controller="$(jq -r --arg r "$fold_pending" '.outputs[] | select(.ref == $r) | .datum.fields[0].fields[2].bytes' "$chain_dir/book-fold.tx.json")"
[[ "$controller" =~ ^[0-9a-f]{56}$ ]] || setup_fail "the booking names no controller"
booker_signers="$(jq -c '.signers' "$chain_dir/book-fold.tx.json")"
view_unspent after-booking
check "each booking puts its pending registration at the request address, with the deposit and the tip" \
  pendings_hold "$chain_dir/after-booking.unspent.json" "$((deposit + tip))" "$fold_pending" "$reclaim_pending" "$cleanup_pending"
control "a pending registration that held less than the deposit and the tip is not one of these" \
  pendings_hold "$chain_dir/after-booking.unspent.json" "$deposit" "$fold_pending" "$reclaim_pending" "$cleanup_pending"
check "the booker signs the booking and is the controller" signed_by_only "$chain_dir/book-fold.tx.json" "[\"$controller\"]"
control "another controller did not sign the booking" signed_by_only "$chain_dir/book-fold.tx.json" '["00000000000000000000000000000000000000000000000000000000"]'

# ------------------------------------------------------------------
# 3. Bob folds the first, from public data alone
# ------------------------------------------------------------------
leg="fold"
# What Bob finds on the chain: the unspent outputs at the request validator that
# hold an approval of the registry for the key he wants folded.
key_hex="$(hex_of journey-fold)"
settle
bob_pending="$(chain unspent | jq -r --arg app "$application_hash" --arg sp "$state_policy" --arg sn "$state_name" --arg key "$key_hex" '
  [.outputs[] | select(.credential == {type: "script", hash: $app})
    | select(.datum.constructor == 1 and .datum.fields[0].fields[0].fields == [{bytes: $sp}, {bytes: $sn}]
             and .datum.fields[0].fields[1] == {bytes: $key})][0].ref')"
check "the pending registration Bob finds on the chain is the one Alice booked" equal "$bob_pending" "$fold_pending"
control "another pending registration is not the one Alice booked" equal "$bob_pending" "$reclaim_pending"
# Bob's directories before the fold: his key and the release, and nothing else.
(cd "$work/actors/bob" && find cwd home -mindepth 1 | LC_ALL=C sort) >"$listings/bob-before-fold.txt"
check "before the fold Bob's directories hold his key and the release and nothing of anyone else's" \
  listing_is "$listings/bob-before-fold.txt" cwd/bob.skey cwd/plutus.json
{
  cat "$listings/bob-before-fold.txt"
  echo home/.local/state/singular/journal.jsonl
} >"$scratch/bob-listing-with-a-journal.txt"
control "a booker's journal in Bob's home would be seen" \
  listing_is "$scratch/bob-listing-with-a-journal.txt" cwd/bob.skey cwd/plutus.json
as bob fold "$open_datum" fold --blueprint plutus.json --state-token "$token" --pending "$bob_pending"
(cd "$work/actors/bob" && find cwd home -mindepth 1 | LC_ALL=C sort) >"$listings/bob-after-fold.txt"
fold_tx="$(tx_of fold fold)"
view_tx fold "$fold_tx"
view_unspent after-fold
payload_json="$payload_data"
check "the fold's signer is not the booker" signed_by_none_of "$chain_dir/fold.tx.json" "$booker_signers"
control "a fold signed by the booker would be seen" signed_by_none_of "$chain_dir/fold.tx.json" "$(jq -c '.signers' "$chain_dir/fold.tx.json")"
check "the fold is signed by one wallet" jq -e '.signers | length == 1' "$chain_dir/fold.tx.json"
check "the holding carries the key's token, the payload and exactly the deposit, at the committed address" \
  holding_is "$chain_dir/fold.tx.json" "$state_policy" "$state_name" "$key_hex" "$controller" "$deposit" "$payload_json"
control "a holding with one lovelace more than the deposit is not this one" \
  holding_is "$chain_dir/fold.tx.json" "$state_policy" "$state_name" "$key_hex" "$controller" "$((deposit + 1))" "$payload_json"
control "a holding of another payload is not this one" \
  holding_is "$chain_dir/fold.tx.json" "$state_policy" "$state_name" "$key_hex" "$controller" "$deposit" '{"map":[]}'
holding="$(holding_ref "$chain_dir/fold.tx.json" "$state_policy" "$state_name")"
check "the holding is still unspent" jq -e --arg r "$holding" 'any(.outputs[]; .ref == $r)' "$chain_dir/after-fold.unspent.json"
check "the registry's state carries the root the fold wrote" state_is "$chain_dir/after-fold.unspent.json" "$state_policy" "$state_name" "$(field fold .root)"
control "the empty root is not the root after a fold" state_is "$chain_dir/after-fold.unspent.json" "$state_policy" "$state_name" "0000000000000000000000000000000000000000000000000000000000000000"
fold_approval="$(field book-fold .approval)"
check "the fold burns the approval and no unspent output carries it" \
  burned_and_gone "$chain_dir/fold.tx.json" "$chain_dir/after-fold.unspent.json" "${fold_approval%%.*}" "${fold_approval##*.}"
control "an approval that was minted, not burned, is not this one" \
  mints "$chain_dir/fold.tx.json" "${fold_approval%%.*}" "${fold_approval##*.}" 1

say "the folder's listing before the fold:"
cat "$listings/bob-before-fold.txt"

# ------------------------------------------------------------------
# Every reclaim is tried as soon as its window opens. A window is 180 s long
# and opens about two minutes after its booking, so nothing stands between the
# fold and the reclaims but the bookings that need windows of their own: a
# slow machine must not close a window before the journey gets to it.
# ------------------------------------------------------------------
# Refunds to an address with a stake part, and to a pointer address
# ------------------------------------------------------------------
leg="booking for a stake part"
# A write staged for the staked address, signed elsewhere and submitted, run
# in Alice's directories with no key in the command that builds it.
staged_write() { # NAME COMMAND ARGS...
  local name="$1" command="$2"
  shift 2
  (
    cd "$work/actors/alice/cwd"
    build_status=0
    env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
      "$timeout_bin" 900 "$open_datum" "$command" --blueprint plutus.json \
      --state-token "$token" "$@" --wallet-address "$staked" --bundle "$name.bundle" "${node[@]}" \
      >"$receipts/$name-build.json" 2>"$receipts/$name-build.err" || build_status=$?
    [ "$build_status" = 19 ]
    env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
      "$timeout_bin" 900 "$singular" wallet sign "$name.bundle" --signing-key-vault bundle.vault \
      --out "$name-witnesses" --passphrase-fd 3 3<<<'journey bundle signer' \
      >"$receipts/$name-sign.out" 2>"$receipts/$name-sign.err"
    env -i HOME="$work/actors/alice/home" PATH=/nonexistent LC_ALL=C.UTF-8 \
      "$timeout_bin" 900 "$singular" wallet submit "$name.bundle" --witnesses "$name-witnesses" "${node[@]}" \
      >"$receipts/$name-submit.json" 2>"$receipts/$name-submit.err"
  )
}
staged_tx() { jq -er '.transactions[0].identity' "$work/actors/alice/cwd/$1.bundle"; }
# Every input the transaction spends is at this address.
spends_only_from() { jq -e --arg a "$2" '(.inputs | length) > 0 and all(.inputs[]; .address == $a)' "$1"; }
# The booking output aside, every output is at this address, and there is one.
returns_change_to() { # TX ADDRESS BOOKING-OUTPUT
  jq -e --arg a "$2" --arg r "$3" '([.outputs[] | select(.ref == $r)] | length) == 1
    and ([.outputs[] | select(.ref != $r)] | length > 0 and all(.[]; .address == $a))' "$1"
}
# A directory of this wallet name holds the journal line of the transaction.
journalled_under() { [ -n "$(find "$work/actors/alice/home" -type f -path "*/wallets/$1/journal.jsonl" -exec grep -l -- "$2" {} +)" ]; }

staged_write staked-book insert --key journey-staked --payload payload.json \
  --deposit "$deposit" --tip "$tip"
staked_book_tx="$(staged_tx staked-book)"
view_tx staked-book "$staked_book_tx"
staked_pending="$(jq -er '.expected.pending' "$receipts/staked-book-build.json")"
check "a write staged for an address with a stake part spends only that address's outputs" \
  spends_only_from "$chain_dir/staked-book.tx.json" "$staked"
control "another address of the same key did not fund it" \
  spends_only_from "$chain_dir/staked-book.tx.json" "$bundle_address"
check "all its change returns to the whole address" \
  returns_change_to "$chain_dir/staked-book.tx.json" "$staked" "$staked_pending"
# The same transaction with part of the change at another stake part.
jq --arg a "$(address_variant restaked "$bundle_address")" --arg r "$staked_pending" \
  '.outputs += [([.outputs[] | select(.ref != $r)][0]) | .ref = "altered#0" | .address = $a]' \
  "$chain_dir/staked-book.tx.json" >"$scratch/staked-book-split.tx.json"
control "change split with another stake part of the same key is not at the whole address" \
  returns_change_to "$scratch/staked-book-split.tx.json" "$staked" "$staked_pending"
bundle_key="$(jq -r '.signers[0]' "$chain_dir/staked-book.tx.json")"
check "it is journalled in the payment key's directory" journalled_under "$bundle_key" "$staked_book_tx"
control "another wallet's directory does not hold it" journalled_under "$controller" "$staked_book_tx"

as alice book-staked-cleanup "$open_datum" insert --blueprint plutus.json \
  --state-token "$token" --key journey-staked-2 --payload payload.json \
  --deposit "$deposit" --tip "$tip" --refund-address "$staked"
staked_cleanup_pending="$(field book-staked-cleanup .pending)"

if [ -n "$harness" ]; then
  pointer_address="$(address_variant pointer "$controller")"
  for kind in reclaim cleanup; do
    as alice "book-pointer-$kind" "$harness" book --blueprint plutus.json \
      --state-token "$token" --key "journey-pointer-$kind" --refund-address "$pointer_address" \
      --deposit "$deposit" --tip "$tip"
  done
else
  say "pointer refund addresses: not run, no harness program was given to make the bookings"
fi

# ------------------------------------------------------------------
# 4. Alice takes the second back inside its window
# ------------------------------------------------------------------
leg="reclaim"
wait_until_ms "$(field book-reclaim .processDeadline)"
as alice reclaim "$open_datum" reclaim --blueprint plutus.json --state-token "$token" --pending "$reclaim_pending"
reclaim_tx="$(tx_of reclaim reclaim)"
view_tx reclaim "$reclaim_tx"
reclaim_approval="$(field book-reclaim .approval)"
check "the reclaim spends the pending registration" spends_ref "$chain_dir/reclaim.tx.json" "$reclaim_pending"
check "everything the registration held returns to the refund address" paid_to "$chain_dir/reclaim.tx.json" "$refund_address" "$((deposit + tip))"
control "less than everything is not what returned" paid_to "$chain_dir/reclaim.tx.json" "$refund_address" "$deposit"
check "the reclaim is signed by the controller alone" signed_by_only "$chain_dir/reclaim.tx.json" "[\"$controller\"]"
check "the reclaim burns the approval" mints "$chain_dir/reclaim.tx.json" "${reclaim_approval%%.*}" "${reclaim_approval##*.}" -1

# ------------------------------------------------------------------
# The same reclaim where the refund address has a stake part or a pointer
# ------------------------------------------------------------------
leg="reclaim to a stake part"
# What a pending registration held, read from the transaction that made it: its
# minimum ada where that is more than the deposit and the tip.
held_by() { jq -er --argjson ix "${2##*#}" '.outputs[$ix].lovelace' "$1"; }
staked_held="$(held_by "$chain_dir/staked-book.tx.json" "$staked_pending")"
wait_until_ms "$(field book-staked-cleanup .processDeadline)"
# The owner of the refund address signs elsewhere: the next write of the
# wallet whose bundle went before.
staged_write staked-reclaim reclaim --pending "$staked_pending"
view_tx staked-reclaim "$(staged_tx staked-reclaim)"
check "the reclaim pays everything to the whole address, stake part included" \
  paid_to "$chain_dir/staked-reclaim.tx.json" "$staked" "$staked_held"
control "the address without the stake part is not paid" \
  paid_to "$chain_dir/staked-reclaim.tx.json" "$bundle_address" "$staked_held"
if [ -n "$harness" ]; then
  leg="reclaim to a pointer address"
  wait_until_ms "$(field book-pointer-reclaim .processDeadline)"
  as alice pointer-reclaim "$open_datum" reclaim --blueprint plutus.json \
    --state-token "$token" --pending "$(field book-pointer-reclaim .pending)"
  view_tx pointer-reclaim "$(tx_of pointer-reclaim reclaim)"
  pointer_pending="$(field book-pointer-reclaim .pending)"
  view_tx pointer-book "${pointer_pending%#*}"
  pointer_held="$(held_by "$chain_dir/pointer-book.tx.json" "$pointer_pending")"
  check "the reclaim of a booking with a pointer refund address pays everything to the whole pointer address" \
    paid_to "$chain_dir/pointer-reclaim.tx.json" "$pointer_address" "$pointer_held"
  control "less than everything is not what the pointer address got" \
    paid_to "$chain_dir/pointer-reclaim.tx.json" "$pointer_address" "$((pointer_held - 1))"
fi

# Both readers start from the address alone in empty, signer-free directories.
registry="$(field create-first .registry)"
read_command read-neutral-live "$singular" registry inspect --registry "$registry" --key journey-fold "${node[@]}"
read_command read-app-live "$open_datum" inspect --registry "$registry" --key journey-fold "${node[@]}"

# A different registry has a live holding at the same application address
# while the first key is read. Count that coexistence from the chain, and the
# lookup's operations and their entries from the provider's records.
leg="measured reading beside another registry"
as carol create-later "$open_datum" create --blueprint plutus.json \
  --process-time 60000 --reclaim-time 180000 --booking-width 60000
later_token="$(field create-later .stateToken)"
as alice book-other-registry "$open_datum" insert --blueprint plutus.json \
  --state-token "$later_token" --key journey-other-registry --payload payload.json \
  --deposit 3000000 --tip "$tip"
as bob fold-other-registry "$open_datum" fold --blueprint plutus.json \
  --state-token "$later_token" --pending "$(field book-other-registry .pending)"
view_unspent reading-with-other-holdings
read_command read-neutral-measured "$singular" registry inspect --registry "$registry" --key journey-fold "${node[@]}"
check "a known live key is read with one output operation beside another registry's holdings; further operations, repeated reads and foreign holdings fail" \
  reading_evidence measurement

# The live holding continues through the controller's two commands. The
# independent observer below follows input references, not command receipts.
leg="update and termination"
printf '%s\n' '{"name":"updated"}' >"$work/actors/alice/cwd/updated.json"
as alice update "$open_datum" update --blueprint plutus.json \
  --state-token "$token" --holding "$holding" --payload updated.json
view_tx update "$(tx_of update update)"
updated_holding="$(field update .holding)"
check "the updated holding carries the chosen payload with the same protected deposit" \
  holding_is "$chain_dir/update.tx.json" "$state_policy" "$state_name" "$key_hex" "$controller" "$deposit" \
  '{"map":[[{"bytes":"6e616d65"},{"bytes":"75706461746564"}]]}'
control "an updated holding that kept the booked payload is not this one" \
  holding_is "$chain_dir/update.tx.json" "$state_policy" "$state_name" "$key_hex" "$controller" "$deposit" "$payload_data"
as alice terminate "$open_datum" terminate --blueprint plutus.json \
  --state-token "$token" --holding "$updated_holding"
view_tx terminate "$(tx_of terminate terminate)"
view_unspent after-termination-booking
active_name="$(jq -r --arg r "$holding" '.outputs[] | select(.ref == $r) | .datum.fields[0].fields[1].fields[1].bytes' "$chain_dir/fold.tx.json")"
public_pending="$(jq -er --arg sp "$state_policy" --arg active "$active_name" --arg app "$application_hash" '
  [.outputs[] | select(.credential == {type: "script", hash: $app} and .datum == null)
    | select(any(.assets[]; .policy == $sp and .name == $active and .quantity == 1))]
  | if length == 1 then .[0].ref else error("no unique public termination request") end' "$chain_dir/after-termination-booking.unspent.json")"
check "the termination request found on chain is the one the controller booked" equal "$public_pending" "$(field terminate .pending)"
read_command read-app-pending "$open_datum" inspect --registry "$registry" --key journey-fold "${node[@]}"

# Bob uses a fresh process home and working directory with only copies of
# his own key and the public release. Neither Alice's files nor Bob's earlier
# command records are inputs to this fold.
mkdir -p "$work/actors/bob-public/cwd" "$work/actors/bob-public/home"
cp "$work/actors/bob/cwd/bob.skey" "$work/actors/bob-public/cwd/bob-public.skey"
cp "$work/release/plutus.json" "$work/actors/bob-public/cwd/plutus.json"
(cd "$work/actors/bob-public" && find cwd home -mindepth 1 | LC_ALL=C sort) >"$listings/bob-before-termination-fold.txt"
as bob-public termination-fold "$open_datum" fold --blueprint plutus.json \
  --state-token "$token" --pending "$public_pending"
view_tx termination-fold "$(tx_of termination-fold fold)"
view_unspent after-termination-fold
read_command read-neutral-terminal "$singular" registry inspect --registry "$registry" --key journey-fold "${node[@]}"
read_command read-app-terminal "$open_datum" inspect --registry "$registry" --key journey-fold "${node[@]}"
read_command read-neutral-never "$singular" registry inspect --registry "$registry" --key journey-never-registered "${node[@]}"
read_command read-app-never "$open_datum" inspect --registry "$registry" --key journey-never-registered "${node[@]}"
check "no unspent output carries the terminated key's active token" \
  none_unspent_with "$chain_dir/after-termination-fold.unspent.json" "$state_policy" "$active_name"
control "the live state token is not a burned active token" \
  none_unspent_with "$chain_dir/after-termination-fold.unspent.json" "$state_policy" "$state_name"
# Booking the terminated key again is refused before Alice is asked to sign.
run_as alice book-terminal "$open_datum" insert --blueprint plutus.json \
  --state-token "$token" --key journey-fold --payload payload.json --deposit "$deposit" --tip "$tip"

# ------------------------------------------------------------------
# 5. Dave cleans up the third after its window
# ------------------------------------------------------------------
leg="cleanup"
wait_until_ms "$(field book-cleanup .reclaimEnd)"
as dave cleanup "$open_datum" cleanup --blueprint plutus.json --state-token "$token" --pending "$cleanup_pending"
cleanup_tx="$(tx_of cleanup cleanup)"
view_tx cleanup "$cleanup_tx"
cleanup_approval="$(field book-cleanup .approval)"
view_unspent after-cleanup
check "the cleanup spends the pending registration" spends_ref "$chain_dir/cleanup.tx.json" "$cleanup_pending"
check "the deposit returns to the refund address" paid_to "$chain_dir/cleanup.tx.json" "$refund_address" "$deposit"
control "the whole request is not what returned" paid_to "$chain_dir/cleanup.tx.json" "$refund_address" "$((deposit + tip))"
check "the cleaner is not the refund address" signed_by_none_of "$chain_dir/cleanup.tx.json" "[\"$controller\"]"
control "a cleanup signed by the refund address would be seen" signed_by_none_of "$chain_dir/cleanup.tx.json" "$(jq -c '.signers' "$chain_dir/cleanup.tx.json")"
check "the cleanup burns the approval" mints "$chain_dir/cleanup.tx.json" "${cleanup_approval%%.*}" "${cleanup_approval##*.}" -1
check "no unspent output carries the reclaimed or the cleaned-up approval" \
  both_gone "$chain_dir/after-cleanup.unspent.json" "${reclaim_approval%%.*}" "${reclaim_approval##*.}" "${cleanup_approval%%.*}" "${cleanup_approval##*.}"
control "an unspent approval would be seen: the state token is unspent once" \
  both_gone "$chain_dir/after-cleanup.unspent.json" "$state_policy" "$state_name" "${cleanup_approval%%.*}" "${cleanup_approval##*.}"

leg="cleanup to a stake part"
wait_until_ms "$(field book-staked-cleanup .reclaimEnd)"
as dave staked-cleanup "$open_datum" cleanup --blueprint plutus.json \
  --state-token "$token" --pending "$staked_cleanup_pending"
view_tx staked-cleanup "$(tx_of staked-cleanup cleanup)"
check "another wallet's cleanup pays the deposit to the whole address, stake part included" \
  paid_to "$chain_dir/staked-cleanup.tx.json" "$staked" "$deposit"
control "the deposit did not go to the address without the stake part" \
  paid_to "$chain_dir/staked-cleanup.tx.json" "$bundle_address" "$deposit"
if [ -n "$harness" ]; then
  leg="cleanup to a pointer address"
  wait_until_ms "$(field book-pointer-cleanup .reclaimEnd)"
  as dave pointer-cleanup "$open_datum" cleanup --blueprint plutus.json \
    --state-token "$token" --pending "$(field book-pointer-cleanup .pending)"
  view_tx pointer-cleanup "$(tx_of pointer-cleanup cleanup)"
  check "the cleanup of a booking with a pointer refund address pays the deposit to the whole pointer address" \
    paid_to "$chain_dir/pointer-cleanup.tx.json" "$pointer_address" "$deposit"
  control "the whole request is not what the pointer address got" \
    paid_to "$chain_dir/pointer-cleanup.tx.json" "$pointer_address" "$((deposit + tip))"
fi

# ------------------------------------------------------------------
# 6. A later registry of the application
# ------------------------------------------------------------------
leg="scripts published once"
later_create_tx="$(tx_of create-later create)"
view_tx later-create "$later_create_tx"
# This complete source prefix bounds the two open-datum creations. The receipt
# cannot shrink it.
python3 -I "$(dirname "$chain_view")/creation-cost.py" journey \
  --work "$work" --source "$evidence" --program "$open_datum" \
  --blueprint "$work/release/plutus.json" --devnet "$devnet" \
  --reference "$(dirname "$chain_view")/creation-candidate.json"
view_unspent after-creations
check "a later registry sends the creation alone" receipt_steps_are "$receipts/create-later.json" '["create"]'
check "it publishes no script" scripts_published_are "$receipts/create-later.json" '[false,false]'
check "the chain shows it reading the live copies and creating no reference script" \
  reads_and_creates_no_script "$chain_dir/later-create.tx.json" "$live_copies"
control "the first registry's publication is not a creation that created no reference script" \
  reads_and_creates_no_script "$chain_dir/first-publish-state.tx.json" "$live_copies"
control "a later registry that read other outputs is not this one" \
  reads_and_creates_no_script "$chain_dir/later-create.tx.json" '["0000000000000000000000000000000000000000000000000000000000000000#0"]'
check "the two registries are two registries" \
  all_distinct "$token" "$(field create-later .stateToken)"
control "one registry named twice is not two registries" all_distinct "$token" "$token"
check "after two creations the chain holds the two reference scripts and no other" \
  jq -e --argjson live "$live_copies" '[.outputs[] | select(.script) | .ref] | sort == ($live | sort)' "$chain_dir/after-creations.unspent.json"
control "a chain that held a third reference script would be seen" \
  jq -e --argjson live "$live_copies" '[.outputs[] | select(.script) | .ref] + ["x#0"] | sort == ($live | sort)' "$chain_dir/after-creations.unspent.json"

# The creation measurement: what each registry's creation sent and locked,
# read from the chain's transactions, not from any receipt.
locked_of() { # STATE-NAME TX... : the creation transactions, as JSON
  jq -c -s --arg sp "$state_policy" --arg sn "$1" --arg app "$application_hash" '
    {transactions: [.[] | {id, fee}],
     transactionCount: length,
     lockedLovelace: {
       state: ([.[].outputs[] | select(any(.assets[]; .policy == $sp and .name == $sn)) | .lovelace] | add // 0),
       configuration: ([.[].outputs[] | select(.credential == {type: "script", hash: $app} and (.assets | length) > 0) | .lovelace] | add // 0),
       referenceScripts: ([.[].outputs[] | select(.script) | .lovelace] | add // 0)},
     publishesScripts: any(.[].outputs[]; .script)}
    | .lockedLovelace.total = (.lockedLovelace.state + .lockedLovelace.configuration + .lockedLovelace.referenceScripts)
    | .feesLovelace = ([.transactions[].fee] | add)' "${@:2}"
}
jq -n \
  --argjson first "$(locked_of "$state_name" "$chain_dir/first-publish-state.tx.json" "$chain_dir/first-publish-request.tx.json" "$chain_dir/first-create.tx.json")" \
  --argjson later "$(locked_of "$(field create-later .stateToken | sed 's/.*\.//')" "$chain_dir/later-create.tx.json")" \
  --arg app "$application_hash" --arg release "$release_hash" \
  '{application: $app, release: $release,
    registries: [
      ($first + {registry: "the first registry of the application", command: "open-datum create"}),
      ($later + {registry: "a later registry of the application", command: "open-datum create"})]}' \
  >"$work/creation-measurement.json"
say "creation measurement: $(jq -c '[.registries[] | {registry, transactions: .transactionCount, locked: .lockedLovelace.total}]' "$work/creation-measurement.json")"
check "the measurement counts three transactions for the first registry and one for a later one" \
  jq -e '[.registries[].transactionCount] == [3, 1]' "$work/creation-measurement.json"
check "only the first registry locked ADA in reference scripts" \
  jq -e '[.registries[].lockedLovelace.referenceScripts > 0] == [true, false]' "$work/creation-measurement.json"
control "a measurement that gave a later registry two transactions would be seen" \
  jq -e '[.registries[].transactionCount] == [2, 2]' "$work/creation-measurement.json"

leg="independent creator"
(
  cd "$work/actors/erin"
  find cwd home -mindepth 1 | LC_ALL=C sort
) >"$listings/erin-before-creation.txt"
check "the independent creator starts with only its own key and the release" \
  listing_is "$listings/erin-before-creation.txt" cwd/erin.skey cwd/plutus.json
check "the independent creator's state directory is fresh" \
  test ! -e "$work/actors/erin/cwd/state"
as erin create-independent "$open_datum" create --blueprint plutus.json --state-dir state \
  --process-time 60000 --reclaim-time 180000 --booking-width 60000
view_tx independent-create "$(tx_of create-independent create)"
check "a creator who never published reuses another wallet's live scripts" \
  check_shared_independent_creation "$receipts/create-independent.json" "$chain_dir/independent-create.tx.json" \
  "$chain_dir/first-publish-state.tx.json" "$live_copies"
control "a creation by the publisher that published scripts does not establish independent reuse" \
  check_shared_independent_creation "$receipts/create-first.json" "$chain_dir/first-create.tx.json" \
  "$chain_dir/first-publish-state.tx.json" "$live_copies"
jq '.scripts[0].outcome = "published"' "$receipts/create-independent.json" >"$scratch/independent-outcome.json"
control "an independent receipt that reports publication is refused" \
  check_shared_independent_creation "$scratch/independent-outcome.json" "$chain_dir/independent-create.tx.json" \
  "$chain_dir/first-publish-state.tx.json" "$live_copies"
jq '.scripts[0].published = true' "$receipts/create-independent.json" >"$scratch/independent-published.json"
control "the retained publication field cannot falsely report a new publication" \
  check_shared_independent_creation "$scratch/independent-published.json" "$chain_dir/independent-create.tx.json" \
  "$chain_dir/first-publish-state.tx.json" "$live_copies"
jq '.referenceInputs[0].ref += "-changed"' "$chain_dir/independent-create.tx.json" >"$scratch/independent-reference.json"
control "a creation reading another reference does not establish this reuse" \
  check_shared_independent_creation "$receipts/create-independent.json" "$scratch/independent-reference.json" \
  "$chain_dir/first-publish-state.tx.json" "$live_copies"
jq '.outputs[0].referenceScript = .referenceInputs[0].referenceScript' "$chain_dir/independent-create.tx.json" >"$scratch/independent-publication.json"
control "a creation that adds a reference output is refused by the reuse check" \
  check_shared_independent_creation "$receipts/create-independent.json" "$scratch/independent-publication.json" \
  "$chain_dir/first-publish-state.tx.json" "$live_copies"

# The registry identity and pending reference given to the new folder are
# public chain facts. It starts without even its own earlier command records.
leg="registration on shared publications"
independent_token="$(jq -er '.stateToken' "$receipts/create-independent.json")"
printf '%s\n' '{"name":"shared"}' >"$work/actors/alice/cwd/shared-payload.json"
as alice book-independent "$open_datum" insert --blueprint plutus.json \
  --state-token "$independent_token" --key journey-shared-registry --payload shared-payload.json \
  --deposit 3000000 --tip "$tip"
view_tx book-independent "$(field book-independent '.pending | split("#")[0]')"
view_unspent before-independent-fold
shared_pending="$(jq -er --arg app "$application_hash" --arg sp "${independent_token%%.*}" \
  --arg sn "${independent_token##*.}" --arg key "$(hex_of journey-shared-registry)" '
  [.outputs[] | select(.credential == {type:"script",hash:$app} and .datum.constructor == 1)
    | select(.datum.fields[0].fields[0].fields == [{bytes:$sp},{bytes:$sn}]
             and .datum.fields[0].fields[1] == {bytes:$key})]
  | if length == 1 then .[0].ref else error("no unique public registration for the independent registry") end' \
  "$chain_dir/before-independent-fold.unspent.json")"
mkdir -p "$work/actors/bob-shared/cwd" "$work/actors/bob-shared/home"
cp "$work/actors/bob/cwd/bob.skey" "$work/actors/bob-shared/cwd/bob-shared.skey"
cp "$work/release/plutus.json" "$work/actors/bob-shared/cwd/plutus.json"
(cd "$work/actors/bob-shared" && find cwd home -mindepth 1 | LC_ALL=C sort) >"$listings/bob-before-independent-fold.txt"
check "the independent registry's folder holds only its own key and the release" \
  listing_is "$listings/bob-before-independent-fold.txt" cwd/bob-shared.skey cwd/plutus.json
{
  cat "$listings/bob-before-independent-fold.txt"
  echo home/booker-journal.jsonl
} >"$scratch/shared-folder-with-booker-record.txt"
control "a booker's record in the independent registry's folder would be seen" \
  listing_is "$scratch/shared-folder-with-booker-record.txt" cwd/bob-shared.skey cwd/plutus.json
as bob-shared fold-independent "$open_datum" fold --blueprint plutus.json \
  --state-token "$independent_token" --pending "$shared_pending"
view_tx fold-independent "$(tx_of fold-independent fold)"
view_unspent after-independent-fold

# A fixture transaction spends the key-owned application reference output.
# The ledger prices its carried script even though it is spent, not read.
# The next application creation
# must publish the application script again, without republishing the state.
leg="a spent reference has no live copy"
run_as carol spend-application-reference "$devnet" spend-reference --tx-in "$application_reference"
[ "$(cat "$receipts/spend-application-reference.status")" = 0 ] || {
  cat "$receipts/spend-application-reference.err" >&2
  setup_fail "the reference spending control did not reach the chain"
}
spent_control_output="$(field spend-application-reference .control.output)"
view_tx spend-application-reference "${spent_control_output%#*}"
check "the ordinary builder prices the script carried by the spent input and the node accepts that exact transaction" \
  check_shared_spent_reference_fee "$receipts/spend-application-reference.json" "$chain_dir/spend-application-reference.tx.json"
jq '.builder.fee = (.requiredFee - 1) | .control.fee = .builder.fee' "$receipts/spend-application-reference.json" >"$scratch/underpriced-reference-spend.json"
jq --argjson fee "$(jq '.builder.fee' "$scratch/underpriced-reference-spend.json")" '.fee = $fee' \
  "$chain_dir/spend-application-reference.tx.json" >"$scratch/underpriced-reference-chain.json"
control "a spent-reference fee below the ledger minimum is refused by the same check" \
  check_shared_spent_reference_fee "$scratch/underpriced-reference-spend.json" "$scratch/underpriced-reference-chain.json"
view_unspent after-reference-spend
check "the reference output was spent on chain" \
  spends_ref "$chain_dir/spend-application-reference.tx.json" "$application_reference"
check "the spent reference is no longer unspent" \
  jq -e --arg r "$application_reference" 'all(.outputs[]; .ref != $r)' "$chain_dir/after-reference-spend.unspent.json"
as carol create-after-reference-spend "$open_datum" create --blueprint plutus.json \
  --process-time 60000 --reclaim-time 180000 --booking-width 60000
view_tx replacement-application-reference "$(tx_of create-after-reference-spend publish-application-script)"
view_tx create-after-reference-spend "$(tx_of create-after-reference-spend create)"
replacement_reference="$(field create-after-reference-spend '.scripts[] | select(.script == "application") | .reference')"
check "only the missing application script is published, then the registry is created" \
  receipt_steps_are "$receipts/create-after-reference-spend.json" '["publish-application-script","create"]'
check "the existing receipt fields say the state copy was reused and the application copy was published" \
  scripts_published_are "$receipts/create-after-reference-spend.json" '[false,true]'
control "republishing the live state script would fail the one-missing-script assertion" \
  scripts_published_are "$receipts/create-after-reference-spend.json" '[true,true]'
check "the receipt calls the spent script no live copy and says it was published again" \
  jq -e '[.scripts[].outcome] == ["reused","published"] and .scripts[1].discovery == {status:"no live copy",candidates:[]}' "$receipts/create-after-reference-spend.json"
check "the replacement publication holds only the application script" \
  refs_equal "$(script_outputs_of "$chain_dir/replacement-application-reference.tx.json")" "[\"$replacement_reference\"]"
check "the replacement script's hash is the application hash, read from the chain" \
  jq -e --arg app "$application_hash" '[.outputs[] | select(.referenceScript != null) | .referenceScript.hash] == [$app]' "$chain_dir/replacement-application-reference.tx.json"
check "the creation reads the retained state reference and the new application reference" \
  reads_and_creates_no_script "$chain_dir/create-after-reference-spend.tx.json" "[\"$state_reference\",\"$replacement_reference\"]"
control "a spent reference is not a live source for the new creation" \
  reads_and_creates_no_script "$chain_dir/create-after-reference-spend.tx.json" "$live_copies"

observe_termination() {
  python3 -I "$(dirname "$chain_view")/no_pin_termination_observations.py" "$chain_dir" "$state_policy" "$state_name" "$key_hex" \
    >"$work/termination-measurement.json" 2>"$work/termination-measurement.err"
}
leg="update and termination"
check "the connected update and termination route the deposit and the whole request value as ruled" \
  observe_termination
if [ -r "$listings/bob-before-termination-fold.txt" ]; then
  check "the termination folder holds only its own key and the release" \
    listing_is "$listings/bob-before-termination-fold.txt" cwd/bob-public.skey cwd/plutus.json
else
  record "$leg" "the termination folder holds only its own key and the release" "COULD-NOT-EVALUATE"
  failed=1
fi
if [ -s "$receipts/book-terminal.json" ]; then
  check "booking a new registration of the terminated key is refused before anything is signed" \
    jq -e '.outcome == "client-refusal" and (.reason | contains("is already registered and was terminated")) and (.submissions | length) == 0' "$receipts/book-terminal.json"
  check "the refused booking exits with the client refusal status" \
    test "$(cat "$receipts/book-terminal.status")" = 10
  control "a successful booking is not the refusal of a terminated key" \
    jq -e '.outcome == "client-refusal" and (.reason | contains("is already registered and was terminated"))' "$receipts/book-other-registry.json"
else
  record "$leg" "booking a new registration of the terminated key is refused" "COULD-NOT-EVALUATE"
  failed=1
fi

# ------------------------------------------------------------------
# The receipt
# ------------------------------------------------------------------
# Keep the earlier connected lifecycle and reading evidence intact; the batch
# scenarios use new registries after those measurements have finished.
# shellcheck source=tools/no_pin_batch_journey.sh
# shellcheck disable=SC1091
source "$(dirname "$0")/no_pin_batch_journey.sh"
leg="reading a key"
check "the packaged readers classify live custody, pending termination and authenticated absence; altered answers fail" \
  reading_evidence journey

chain transactions >"$chain_dir/all-transactions.json"
leg="a mixed batch found on chain"
# Count the request kinds from the chain's input datums and credentials, not
# from a command's folded list. The existing single-request route is a passing
# control for the registration classifier and cannot satisfy the mixed batch.
chain_batch_has_kinds() { # CHAIN-TRANSACTIONS MIN-REGISTRATIONS MIN-TERMINATIONS
  jq -e --arg app "$application_hash" --argjson registrations "$2" --argjson terminations "$3" '
    any(.transactions[];
      ([.inputs[] | select(.credential == {type:"script",hash:$app}
         and .datum.constructor == 1)] | length) >= $registrations
      and ([.inputs[] | select(.credential == {type:"script",hash:$app}
         and .datum == null and any(.assets[]; .policy == $app and .quantity == 1))]
         | length) >= $terminations)' "$1"
}
check "the chain's request classifier sees an included registration fold" \
  chain_batch_has_kinds "$chain_dir/all-transactions.json" 1 0
control "an altered registration count is refused by the same classifier" \
  chain_batch_has_kinds "$chain_dir/all-transactions.json" 1000000 0
check "one included transaction folds at least three registrations and one termination" \
  chain_batch_has_kinds "$chain_dir/all-transactions.json" 3 1
leg="registration on shared publications"
observe_shared_registration() {
  python3 -I "$(dirname "$chain_view")/shared_registration_observations.py" "$work" \
    >"$work/shared-registration.json" 2>"$work/shared-registration.err"
}
check "the independent creator's registry registers a key through a public-data fold; another registry and a missing deposit fail" \
  observe_shared_registration
leg="no witness publication"
check "no journey transaction publishes a witness policy or configures a witness pin" \
  check_shared_no_witness_publication "$chain_dir/all-transactions.json" "$state_policy" "$application_hash"
jq --arg foreign "$(jq -r '.signers[0]' "$chain_dir/first-publish-state.tx.json")" \
  '(.transactions[].outputs[] | select(.referenceScript != null) | .referenceScript.hash) = $foreign' \
  "$chain_dir/all-transactions.json" >"$scratch/foreign-publication.json"
control "a reference publication under another policy would be seen" \
  check_shared_no_witness_publication "$scratch/foreign-publication.json" "$state_policy" "$application_hash"
jq --arg app "$application_hash" --arg pin "$state_policy" \
  '(.transactions[].outputs[] | select(.credential.hash == $app and .datum.constructor == 0) | .datum.fields[0].fields) += [{bytes:$pin}]' \
  "$chain_dir/all-transactions.json" >"$scratch/witness-pin.json"
control "a witness pin added to a configuration would be seen" \
  check_shared_no_witness_publication "$scratch/witness-pin.json" "$state_policy" "$application_hash"
check "the chain conserves funding and never spends an input twice" \
  check_shared_funding_conserved "$chain_dir/all-transactions.json"
jq '.transactions[0].fee += 1' "$chain_dir/all-transactions.json" >"$scratch/altered-funding.json"
control "an altered chain funding amount is refused" \
  check_shared_funding_conserved "$scratch/altered-funding.json"
leg="harness appendix"
check "every discovered shared-publication check ran on passing and refusing input" shared_publication_checks_covered
# A temporary uncalled predicate falsifies the discovered-extent guard.
# shellcheck disable=SC2329 # intentionally uncalled negative control
check_shared_uncalled_control() { return 0; }
control "an uncalled predicate would fail the coverage guard" shared_publication_checks_covered
unset -f check_shared_uncalled_control
check "removing the temporary control restores predicate coverage" shared_publication_checks_covered

# The six verbs of the registry's life, each judged by this table: one clause
# that holds and, unless the clause itself states that its altered input fails,
# one control that fails on altered input. A verb whose clause leaves the table
# is seen here, not missed.
verb_clauses() { # one row per clause: verb, leg, clause, control
  printf '%s\t%s\t%s\t%s\n' \
    create creation "the creation mints the registry's state token" \
    "a creation that sent the creation alone is not the first registry's" \
    register fold "the holding carries the key's token, the payload and exactly the deposit, at the committed address" \
    "a holding with one lovelace more than the deposit is not this one" \
    update "update and termination" "the updated holding carries the chosen payload with the same protected deposit" \
    "an updated holding that kept the booked payload is not this one" \
    terminate "update and termination" "no unspent output carries the terminated key's active token" \
    "the live state token is not a burned active token" \
    read "reading a key" "the packaged readers classify live custody, pending termination and authenticated absence; altered answers fail" "" \
    batch "mixed batches and their controls" "a fresh nonbooker discovers mixed batches, skips foreign and duplicate requests, takes four then the rest, and receives the chain-derived surplus; altered observations fail" "" \
    batch "a mixed batch found on chain" "one included transaction folds at least three registrations and one termination" \
    "an altered registration count is refused by the same classifier"
}
verbs_are_judged() { # VERDICT-TABLE
  local verb leg clause altered rows=0
  while IFS=$'\t' read -r verb leg clause altered; do
    grep -qF "| $leg | $clause | holds |" "$1" || {
      echo "$verb: no holding clause in $leg" >&2
      return 1
    }
    [ -z "$altered" ] || grep -qF "| $leg | control: $altered | fails on altered input |" "$1" || {
      echo "$verb: no control failing on altered input in $leg" >&2
      return 1
    }
    rows=$((rows + 1))
  done < <(verb_clauses)
  [ "$rows" -gt 0 ]
}
leg="verbs"
check "create, register, update, terminate, read and the discovered batch fold are each judged by a clause that holds, with a control that fails on altered input" \
  verbs_are_judged "$verdicts"
grep -vF 'the updated holding carries' "$verdicts" >"$scratch/verdicts-without-update-clause.md" || true
control "a table without the update clause leaves update unjudged" verbs_are_judged "$scratch/verdicts-without-update-clause.md"
grep -vF 'control: an updated holding' "$verdicts" >"$scratch/verdicts-without-update-control.md" || true
control "a table without the update control leaves update unconfirmed" verbs_are_judged "$scratch/verdicts-without-update-control.md"

# What the journey showed, in the words of the story, from the files above.
{
  printf '# Registration, update and termination journey receipt\n\n'
  printf 'Release (sha256 of the validators every wallet ran against): `%s`\n' "$release_hash"
  printf 'Registry: `%s`\n\n' "$token"
  printf '## The folder had nothing of the booker'"'"'s\n\n'
  printf 'The directories of the second wallet, listed before the fold:\n\n```\n'
  cat "$listings/bob-before-fold.txt"
  printf '```\n\n'
  printf 'The fold was signed by `%s`; the booking was signed by `%s`.\n\n' \
    "$(jq -r '.signers | join(", ")' "$chain_dir/fold.tx.json")" "$(jq -r '.signers | join(", ")' "$chain_dir/book-fold.tx.json")"
  printf '## The holding the fold delivered\n\n```json\n'
  jq --arg sp "$state_policy" --arg sn "$state_name" '[.outputs[] | select(any(.assets[]; .policy == $sp and .name != $sn))][0]' "$chain_dir/fold.tx.json"
  printf '```\n\n'
  printf '## What the creations sent and locked\n\n'
  printf '| registry | command | transactions | state | configuration | reference scripts | total (lovelace) | fees (lovelace) |\n|---|---|---|---|---|---|---|---|\n'
  jq -r '.registries[] | "| \(.registry) | `\(.command)` | \(.transactionCount) | \(.lockedLovelace.state) | \(.lockedLovelace.configuration) | \(.lockedLovelace.referenceScripts) | \(.lockedLovelace.total) | \(.feesLovelace) |"' "$work/creation-measurement.json"
  printf '\n## Update and termination, read from the chain\n\n```json\n'
  cat "$work/termination-measurement.json"
  printf '\n```\n\nThe second wallet held these files before termination folding:\n\n```\n'
  cat "$listings/bob-before-termination-fold.txt"
  printf '```\n\nThe booking of a new registration of the terminated key reported:\n\n```json\n'
  cat "$receipts/book-terminal.json"
  printf '\n```\n\n'
  printf '## Reading from the registry address alone\n\n```json\n'
  cat "$work/reading-journey.json"
  printf '\n```\n\n## Known-key lookup beside another registry\n\n```json\n'
  cat "$work/reading-measurement.json"
  printf '\n```\n\n## A creator who never published\n\nThe fresh creator held these files before creation:\n\n```\n'
  cat "$listings/erin-before-creation.txt"
  printf '\n```\n\nIts creation receipt reports the shared sources:\n\n```json\n'
  cat "$receipts/create-independent.json"
  printf '\n```\n\n## Registration in that independent registry\n\nThe folder started with these files:\n\n```\n'
  cat "$listings/bob-before-independent-fold.txt"
  printf '\n```\n\nThe included transactions and altered-observation controls show:\n\n```json\n'
  cat "$work/shared-registration.json"
  printf '\n```\n\n## Public mixed batches, read from the chain\n\n```json\n'
  cat "$work/batch-journey.json"
  printf '\n```\n\nKey-address approval holders and malformed request datums remain unit-tested skips, not development-network claims. Valid configuration outputs are observed on this chain, absent from the skips, and checked to remain unspent.\n\n'
  printf '## Verdicts\n\n'
  cat "$verdicts"
} >"$work/receipt.md"

# ------------------------------------------------------------------
# The verdict
# ------------------------------------------------------------------
leg="journey"
[ "$(grep -c ' holds |' "$verdicts")" -gt 0 ] || {
  say "no clause was judged"
  failed=1
}
say "release $release_hash; $(grep -c ' holds |' "$verdicts") clauses hold, $(grep -c 'fails on altered input' "$verdicts") controls fail as they must"
if [ "$failed" -ne 0 ]; then
  say "NO-PIN-JOURNEY-FAILED"
  exit 1
fi
say "NO-PIN-JOURNEY-OK"
