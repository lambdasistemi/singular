#!/usr/bin/env bash
# The protocol version of the chain `devnet` starts, read through the provider it prints.
#   devnet-protocol-controls.sh DEVNET GENESIS_10 GENESIS_11
#     DEVNET      the command (a launcher that sets the genesis directories)
#     GENESIS_10  the genesis directory of the default chain
#     GENESIS_11  the genesis directory of the chain that starts at protocol 11
# Controls: without the option the chain is at protocol 10 (the default stays as it was); with --protocol-version 11 it starts at 11, with no
# governance upgrade; a genesis given in E2E_GENESIS_DIR_PROTOCOL_11 that starts at 10 is still upgraded; a version that is neither is refused by
# name before a node starts; the restart experiment refuses 11.
set -uo pipefail
usage="usage: devnet-protocol-controls.sh DEVNET GENESIS_10 GENESIS_11"
devnet=${1:?$usage}
genesis10=${2:?$usage}
genesis11=${3:?$usage}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failed=0
fail() {
  printf 'FAIL %s\n' "$*" >&2
  failed=$((failed + 1))
}

# chain READ <args...>: start the chain with the arguments, print what READ answers for its provider URL, stop the chain. The words that follow
# the answer are "upgraded" or "not-upgraded", by whether the governance upgrade was submitted, and the seconds until the settings were printed.
chain() {
  local read=$1 out err home pid url first started ready route
  shift
  out=$(mktemp -p "$work") err=$(mktemp -p "$work")
  # from an empty directory that has nothing to do with the program: nothing may be found by a path relative to where it is run
  home=$(mktemp -d -p "$work")
  started=$(date +%s)
  (cd "$home" && TMPDIR=$home exec "$devnet" "$@") >"$out" 2>"$err" &
  pid=$!
  for _ in $(seq 1 480); do
    [[ -s $out ]] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.5
  done
  ready=$(($(date +%s) - started))
  # the consumer contract, as written: the first line of standard output is the settings object
  first=$(head -n 1 "$out")
  url=$(printf '%s' "$first" | jq -r '.providerUrl // empty' 2>/dev/null)
  route=not-upgraded
  grep -q "enactPV11Transition: submitting" "$err" && route=upgraded
  if [[ -z $url ]]; then
    echo "first-line-is-not-the-settings: $(tail -c 300 "$err" | tr '\n' ' ')"
  else
    echo "$("$read" "$url") $route $ready"
  fi
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
}

# the protocol major version the provider answers for the current epoch, the limits of a transaction (memory, steps) and the length of the
# PlutusV3 cost model
# shellcheck disable=SC2329 # chain calls it by name
parameters() {
  local epoch
  epoch=$(curl -s -m 20 "$1/tip" | jq -r '.[0].epoch_no')
  curl -s -m 20 "$1/epoch_params?_epoch_no=$epoch" | jq -r '.[0] | "\(.protocol_major) \(.max_tx_ex_mem) \(.max_tx_ex_steps) \(.cost_models.PlutusV3 // [] | length)"'
}

payer=addr_test1vz35vu6aqmdw6uuc34gkpdymrpsd3lsuh6ffq6d9vja0s6s67d0l4
# how many outputs the funded address holds
# shellcheck disable=SC2329 # chain calls it by name
outputs() {
  curl -s -m 20 -X POST -H 'content-type: application/json' -d "{\"_addresses\":[\"$payer\"]}" "$1/address_utxos" | jq -r 'length'
}

# a genesis that starts at protocol 10 and can be upgraded, with longer epochs than ours, as a consumer may give one
given=$work/given-genesis
cp -rL "$genesis11" "$given"
chmod -R u+w "$given"
cp "$genesis10/alonzo-genesis.json" "$given/alonzo-genesis.json"
chmod u+w "$given/alonzo-genesis.json"
jq '.protocolParams.protocolVersion.major = 10 | .epochLength = 150' "$genesis11/shelley-genesis.json" >"$given/shelley-genesis.json"

# the chains are independent: each has its own node, directory and ports
chain parameters >"$work/default" &
chain parameters --protocol-version 10 >"$work/ten" &
chain parameters --protocol-version 11 >"$work/eleven" &
chain outputs --protocol-version 11 --fund-address "$payer:3:5000000" >"$work/funded" &
E2E_GENESIS_DIR_PROTOCOL_11=$given chain parameters --protocol-version 11 >"$work/given" &
wait

# answered LABEL FILE WANT: the chain answered WANT; the seconds that follow are printed, not judged
answered() {
  local label=$1 got
  got=$(cat "$work/$2")
  if [[ ${got% *} == "$3" ]]; then echo "ok   $label (settings after ${got##* } s)"; else fail "$label: $got, want $3"; fi
}
answered "the default chain is at protocol 10" default "10 140000000 10000000000 251 not-upgraded"
answered "--protocol-version 10 is the default" ten "10 140000000 10000000000 251 not-upgraded"
answered "--protocol-version 11 starts a chain at protocol 11 with its cost model and limits, and no upgrade" eleven "11 16500000 10000000000 350 not-upgraded"
answered "a funded address holds its outputs over HTTP at protocol 11" funded "3 not-upgraded"
answered "a given genesis that starts at protocol 10 is upgraded to 11" given "11 16500000 10000000000 350 upgraded"

out=$work/refusal
timeout 60 "$devnet" --protocol-version 12 >"$out" 2>&1
code=$?
if [[ $code -ne 0 ]] && grep -q "takes 10 or 11, not 12" "$out" && ! grep -q providerUrl "$out"; then
  echo "ok   another version is refused by name, before settings are printed"
else
  fail "--protocol-version 12: exit $code: $(head -c 200 "$out")"
fi
control=$work/control
mkdir "$control"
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
exit "$failed"
