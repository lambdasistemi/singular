#!/usr/bin/env bash
# The protocol version of the chain `devnet` starts, read through the provider it prints.
#   devnet-protocol-controls.sh DEVNET     DEVNET is the command (a launcher that sets the genesis directories)
# Controls: without the option the chain is at protocol 10 (the default stays as it was); with --protocol-version 11 it is at 11 and the
# settings are printed only then; a version that is neither is refused by name before a node starts; the restart experiment refuses 11.
set -uo pipefail
devnet=${1:?usage: devnet-protocol-controls.sh DEVNET}
failed=0
fail() { printf 'FAIL %s\n' "$*" >&2; failed=$((failed + 1)); }

# major <args...>: start the chain, read the protocol major version the provider answers for the current epoch, stop the chain
major() {
    local out err pid url epoch answer i first
    out=$(mktemp) err=$(mktemp)
    "$devnet" "$@" >"$out" 2>"$err" &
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
        answer=$(curl -s -m 20 "$url/epoch_params?_epoch_no=$epoch" | jq -r '.[0].protocol_major')
        echo "$answer"
    fi
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    rm -f "$out" "$err"
}

got=$(major)
[[ $got == 10 ]] && echo "ok   the default chain is at protocol 10" || fail "the default chain: protocol $got, want 10"

got=$(major --protocol-version 10)
[[ $got == 10 ]] && echo "ok   --protocol-version 10 is the default" || fail "--protocol-version 10: protocol $got, want 10"

got=$(major --protocol-version 11)
[[ $got == 11 ]] && echo "ok   --protocol-version 11 starts a chain at protocol 11" || fail "--protocol-version 11: protocol $got, want 11"

out=$(mktemp)
timeout 60 "$devnet" --protocol-version 12 >"$out" 2>&1
code=$?
if [[ $code -ne 0 ]] && grep -q "takes 10 or 11, not 12" "$out" && ! grep -q providerUrl "$out"; then
    echo "ok   another version is refused by name, before settings are printed"
else
    fail "--protocol-version 12: exit $code: $(head -c 200 "$out")"
fi
control=$(mktemp -d)
timeout 60 "$devnet" --protocol-version 11 --restart-control-dir "$control/c" >"$out" 2>&1
code=$?
if [[ $code -ne 0 ]] && grep -q "cannot be combined with --restart-control-dir" "$out"; then
    echo "ok   the restart experiment refuses protocol 11"
else
    fail "--protocol-version 11 with --restart-control-dir: exit $code: $(head -c 200 "$out")"
fi
rm -f "$out"
exit "$failed"
