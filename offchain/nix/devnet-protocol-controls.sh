#!/usr/bin/env bash
# The protocol version of the chain `devnet` starts, read through the provider it prints.
#   devnet-protocol-controls.sh DEVNET     DEVNET is the command (a launcher that sets the genesis directories)
# Controls: without the option the chain is at protocol 10 (the default stays as it was); with --protocol-version 11 it is at 11 and the
# settings are printed only then; a version that is neither is refused by name before a node starts; the restart experiment refuses 11.
set -uo pipefail
devnet=${1:?usage: devnet-protocol-controls.sh DEVNET}
failed=0
fail() { printf 'FAIL %s\n' "$*" >&2; failed=$((failed + 1)); }

# utxos <args...>: start the chain with the arguments (a funded address among them), read the outputs of that address over HTTP, stop the chain
utxos() {
    local address=$1 out home pid url i first
    shift
    out=$(mktemp) home=$(mktemp -d)
    ( cd "$home" && TMPDIR=$home exec "$devnet" "$@" ) >"$out" 2>/dev/null &
    pid=$!
    for i in $(seq 1 120); do
        [[ -s $out ]] && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 2
    done
    first=$(head -n 1 "$out")
    url=$(printf '%s' "$first" | jq -r '.providerUrl // empty' 2>/dev/null)
    if [[ -z $url ]]; then
        echo "first-line-is-not-the-settings"
    else
        curl -s -m 20 -X POST -H 'content-type: application/json' -d "{\"_addresses\":[\"$address\"]}" "$url/address_utxos" | jq -r 'length'
    fi
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    rm -rf "$out" "$home"
}

# major <args...>: start the chain, read the protocol major version the provider answers for the current epoch, stop the chain
major() {
    local out err pid url epoch answer i first home
    out=$(mktemp) err=$(mktemp)
    home=$(mktemp -d)
    # from an empty directory that has nothing to do with the program: nothing may be found by a path relative to where it is run
    ( cd "$home" && TMPDIR=$home exec "$devnet" "$@" ) >"$out" 2>"$err" &
    pid=$!
    for i in $(seq 1 90); do
        [[ -s $out ]] && break
        kill -0 "$pid" 2>/dev/null || break
        sleep 2
    done
    # the consumer contract, as written: the first line of standard output is the settings object
    first=$(head -n 1 "$out")
    url=$(printf '%s' "$first" | jq -r '.providerUrl // empty' 2>/dev/null)
    if [[ -z $url ]]; then
        echo "first-line-is-not-the-settings"
    else
        epoch=$(curl -s -m 20 "$url/tip" | jq -r '.[0].epoch_no')
        answer=$(curl -s -m 20 "$url/epoch_params?_epoch_no=$epoch" | jq -r '.[0] | "\(.protocol_major) \(.max_tx_ex_mem) \(.max_tx_ex_steps) \(.cost_models.PlutusV3 // [] | length)"')
        echo "$answer"
    fi
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    rm -f "$out" "$err"
    rm -rf "$home"
}

got=$(major)
[[ ${got%% *} == 10 ]] && echo "ok   the default chain is at protocol 10" || fail "the default chain: $got, want protocol 10"

got=$(major --protocol-version 10)
[[ ${got%% *} == 10 ]] && echo "ok   --protocol-version 10 is the default" || fail "--protocol-version 10: $got, want protocol 10"

# at 11: the major version, the enacted limits of a transaction (memory, steps) and the length of the PlutusV3 cost model
got=$(major --protocol-version 11)
[[ $got == "11 16500000 10000000000 350" ]] && echo "ok   --protocol-version 11 starts a chain at protocol 11 with the enacted cost model and limits" || fail "--protocol-version 11: $got, want 11 16500000 10000000000 350"

payer=addr_test1vz35vu6aqmdw6uuc34gkpdymrpsd3lsuh6ffq6d9vja0s6s67d0l4
got=$(utxos "$payer" --protocol-version 11 --fund-address "$payer:3:5000000")
[[ $got == 3 ]] && echo "ok   a funded address holds its outputs over HTTP at protocol 11" || fail "the funded address at protocol 11 holds $got outputs, want 3"

out=$(mktemp)
timeout 60 "$devnet" --protocol-version 12 >"$out" 2>&1
code=$?
if [[ $code -ne 0 ]] && grep -q "takes 10 or 11, not 12" "$out" && ! grep -q providerUrl "$out"; then
    echo "ok   another version is refused by name, before settings are printed"
else
    fail "--protocol-version 12: exit $code: $(head -c 200 "$out")"
fi
control=$(mktemp -d)
refused() {
    local label=$1 expect=$2
    shift 2
    timeout 60 "$devnet" "$@" >"$out" 2>&1
    code=$?
    if [[ $code -ne 0 ]] && grep -q -- "$expect" "$out" && ! grep -q providerUrl "$out"; then
        echo "ok   $label"
    else
        fail "$label: exit $code: $(head -c 200 "$out")"
    fi
}
refused "a bare --protocol-version at the end is refused before a node starts" "needs a value" --protocol-version
refused "an invalid version with a restart directory names the invalid value" "takes 10 or 11, not 12" --protocol-version 12 --restart-control-dir "$control/d"
refused "protocol 11 with --genesis-only is refused" "cannot be combined with --genesis-only" --protocol-version 11 --genesis-only
timeout 60 "$devnet" --protocol-version 11 --restart-control-dir "$control/c" >"$out" 2>&1
code=$?
if [[ $code -ne 0 ]] && grep -q "cannot be combined with --restart-control-dir" "$out"; then
    echo "ok   the restart experiment refuses protocol 11"
else
    fail "--protocol-version 11 with --restart-control-dir: exit $code: $(head -c 200 "$out")"
fi
rm -f "$out"
exit "$failed"
