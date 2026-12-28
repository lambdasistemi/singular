#!/usr/bin/env bash
# The controls of verify_release_bundles.sh (#695), against a real bundle
# built for this platform: every way a published bundle can be wrong is
# refused, for its own reason. The smoke script and its controls run a
# development node, so their starts are counted: each release that passes runs
# this platform's bundle once, and no refusal starts a run before every bundle
# has been checked.
#
# usage: verify_release_bundles.test.sh VERIFY CONF SMOKE CONTROLS TARBALL VERSION COMMIT
set -Eeuo pipefail
# a failing command names itself: a silent exit hides which control broke
trap 'echo "verify-release-bundles-controls: FAIL at line $LINENO: $BASH_COMMAND" >&2' ERR
[ "$#" -eq 7 ] || {
  echo "usage: verify_release_bundles.test.sh VERIFY CONF SMOKE CONTROLS TARBALL VERSION COMMIT" >&2
  exit 2
}
verify="$1"
conf="$2"
smoke="$3"
controls="$4"
tarball="$5"
version="$6"
commit="$7"
# shellcheck source=/dev/null
. "$conf"
work="$(mktemp -d "${TMPDIR:-/tmp}/verify-bundles-test.XXXXXX")"
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
native="$(native_system)"

# the smoke script and the controls, each recording its starts
for part in smoke controls; do
  real="$smoke"
  [ "$part" = smoke ] || real="$controls"
  printf 'echo start >>%q\nexec bash %q "$@"\n' "$work/$part.starts" "$real" >"$work/$part-counted.sh"
  : >"$work/$part.starts"
done
smoke="$work/smoke-counted.sh"
controls="$work/controls-counted.sh"
# the releases that passed and ran this platform's bundle
runs=0

# whether the stand-ins carry the development node (#707): they do when the
# release the rule is read from requires it
stand_in_programs="singular open-datum"
if devnet_required "$version"; then stand_in_programs="$stand_in_programs devnet cardano-node"; fi
# the blueprint the real bundle carries (#707), which the stand-ins and the
# on-chain archive stand-in carry too; a placeholder for a bundle without one
mkdir -p "$work/blueprint"
tar -xzf "$tarball" -C "$work/blueprint" --wildcards '*/share/plutus.json' 2>/dev/null || true
blueprint_file="$(find "$work/blueprint" -name plutus.json -type f | head -n 1)"
if [ -z "$blueprint_file" ]; then
  blueprint_file="$work/blueprint/plutus.json"
  printf '{"validators":[]}\n' >"$blueprint_file"
fi
# a downloaded release: the real bundle for this platform, a structural
# stand-in for every other platform (the other platform's own job runs it),
# and the on-chain archive's blueprint
download() {
  local system name top program
  rm -rf "$work/download" "$work/onchain-stand-in"
  mkdir -p "$work/download" "$work/onchain-stand-in/onchain"
  cp "$blueprint_file" "$work/onchain-stand-in/onchain/plutus.json"
  printf '%s\n' "$version" >"$work/onchain-stand-in/onchain/version.txt"
  tar -czf "$work/download/singular-onchain-$version.tar.gz" -C "$work/onchain-stand-in" .
  for system in $SYSTEMS; do
    name="singular-$version-$system.tar.gz"
    if [ "$system" = "$native" ]; then
      cp "$tarball" "$work/download/$name"
      # a bundle copied from the read-only store is writable for the plants
      chmod u+w "$work/download/$name"
    else
      top="singular-$version-$system"
      rm -rf "$work/stand-in"
      mkdir -p "$work/stand-in/$top/bin" "$work/stand-in/$top/libexec"
      for program in $stand_in_programs; do
        printf '#!/bin/sh\n' >"$work/stand-in/$top/bin/$program"
        printf 'stand-in' >"$work/stand-in/$top/libexec/$program"
      done
      if devnet_required "$version"; then
        mkdir -p "$work/stand-in/$top/share/devnet/genesis"
        printf '{}' >"$work/stand-in/$top/share/devnet/genesis/node-config.json"
        cp "$blueprint_file" "$work/stand-in/$top/share/plutus.json"
        printf '%s\n' "$version" >"$work/stand-in/$top/share/version.txt"
      fi
      printf '%s\n' "$version" >"$work/stand-in/$top/VERSION"
      printf '%s\n' "$commit" >"$work/stand-in/$top/COMMIT"
      tar -czf "$work/download/$name" -C "$work/stand-in" "$top"
    fi
  done
  (cd "$work/download" && sha256sum ./*.tar.gz | sed 's|  \./|  |' >SHA256SUMS)
}
# change one byte of FILE to a different value (writing a fixed byte could
# write the byte already there)
flip_byte() {
  local original replacement
  original="$(dd if="$1" bs=1 skip=100 count=1 2>/dev/null | od -An -tu1 | tr -d ' ')"
  replacement=$(((original + 1) % 256))
  # shellcheck disable=SC2059
  printf "\\$(printf '%03o' "$replacement")" | dd of="$1" bs=1 seek=100 conv=notrunc 2>/dev/null
}
run_verify() { bash "$verify" "$conf" "$smoke" "$controls" "$work/download" "$version" "$1"; }
must_refuse() {
  local label name
  label="$1"
  name="$2"
  shift 2
  if "$@" >"$work/out" 2>&1; then
    echo "verify-release-bundles-controls: FAIL $label was accepted"
    exit 1
  fi
  grep -q "REFUSED $name:" "$work/out" || {
    echo "verify-release-bundles-controls: FAIL $label was refused for another reason: $(tail -n 1 "$work/out")"
    exit 1
  }
  echo "verify-release-bundles-controls: $label refused as $name"
}

download
run_verify "$commit" >"$work/out" 2>&1 \
  || {
    echo "verify-release-bundles-controls: FAIL the good release is refused: $(tail -n 1 "$work/out")"
    exit 1
  }
echo "verify-release-bundles-controls: the good release passes: $(tail -n 1 "$work/out" | cut -c1-100)"
runs=$((runs + 1))

# a bundle that fails its run, by the smoke script or by its controls
printf 'echo "stand-in: FAIL"\nexit 1\n' >"$work/fails.sh"
printf 'exit 0\n' >"$work/succeeds.sh"
download
must_refuse "a bundle that fails its smoke run" bundle-run-failed \
  bash "$verify" "$conf" "$work/fails.sh" "$work/succeeds.sh" "$work/download" "$version" "$commit"
must_refuse "a bundle whose controls fail" bundle-run-failed \
  bash "$verify" "$conf" "$work/succeeds.sh" "$work/fails.sh" "$work/download" "$version" "$commit"
grep -q 'the controls on ' "$work/out" \
  || {
    echo "verify-release-bundles-controls: FAIL the failing controls are not named: $(tail -n 1 "$work/out")"
    exit 1
  }
# a wrong bundle of another platform is refused before this platform's is run
printf 'echo start >>%q\necho "stand-in: FAIL"\nexit 1\n' "$work/started" >"$work/would-fail.sh"
for system in $SYSTEMS; do
  [ "$system" != "$native" ] || continue
  name="singular-$version-$system.tar.gz"
  download
  rm -f "$work/started"
  flip_byte "$work/download/$name"
  must_refuse "a wrong $system bundle beside one that would fail its run" bundle-sum-mismatch \
    bash "$verify" "$conf" "$work/would-fail.sh" "$work/would-fail.sh" "$work/download" "$version" "$commit"
  grep -qF "REFUSED bundle-sum-mismatch: $name " "$work/out" \
    || {
      echo "verify-release-bundles-controls: FAIL the refusal does not name $name: $(tail -n 1 "$work/out")"
      exit 1
    }
  [ ! -e "$work/started" ] \
    || {
      echo "verify-release-bundles-controls: FAIL a run was started before every bundle was checked"
      exit 1
    }
done

for system in $SYSTEMS; do
  name="singular-$version-$system.tar.gz"
  # the checksum file not updated after a byte of the bundle changed
  download
  flip_byte "$work/download/$name"
  must_refuse "a changed byte in the $system bundle" bundle-sum-mismatch run_verify "$commit"
  # the bundle not listed
  download
  grep -v " $name\$" "$work/download/SHA256SUMS" >"$work/sums" || true
  mv "$work/sums" "$work/download/SHA256SUMS"
  must_refuse "the $system bundle missing from the sums" bundle-missing run_verify "$commit"
  # the bundle not downloaded
  download
  rm "$work/download/$name"
  must_refuse "the $system bundle not downloaded" bundle-missing run_verify "$commit"
done

# a release whose tag names another commit than the bundles were built from
download
other="$(printf '%s' "$commit" | tr '0-9a-f' '1-9a-f0')"
must_refuse "a tag naming another commit" bundle-commit-mismatch run_verify "$other"
# a stand-in bundle for another platform without its executable
for system in $SYSTEMS; do
  [ "$system" != "$native" ] || continue
  download
  name="singular-$version-$system.tar.gz"
  rm -rf "$work/open"
  mkdir -p "$work/open"
  tar -xzf "$work/download/$name" -C "$work/open"
  rm "$work/open/singular-$version-$system/libexec/singular"
  tar -czf "$work/download/$name" -C "$work/open" "singular-$version-$system"
  (cd "$work/download" && sha256sum ./*.tar.gz | sed 's|  \./|  |' >SHA256SUMS)
  must_refuse "the $system bundle without its executable" bundle-layout run_verify "$commit"
done

# no macOS bundle built here (a pull request or a push to main): the Linux
# bundle alone passes only when the check is told so, and being told is refused
# when a macOS bundle is there or listed
run_told() { bash "$verify" --without-macos-bundle "$conf" "$smoke" "$controls" "$work/download" "$version" "$1"; }
for system in $SYSTEMS; do
  case "$system" in *-darwin) ;; *) continue ;; esac
  name="singular-$version-$system.tar.gz"
  download
  rm "$work/download/$name"
  grep -v " $name\$" "$work/download/SHA256SUMS" >"$work/sums"
  mv "$work/sums" "$work/download/SHA256SUMS"
  must_refuse "no $system bundle, and the check not told" bundle-missing run_verify "$commit"
  run_told "$commit" >"$work/out" 2>&1 \
    || {
      echo "verify-release-bundles-controls: FAIL the Linux bundle alone is refused when told: $(tail -n 1 "$work/out")"
      exit 1
    }
  grep -q 'no macOS bundle was built here' "$work/out" \
    || {
      echo "verify-release-bundles-controls: FAIL the check does not say that no macOS bundle was built"
      exit 1
    }
  echo "verify-release-bundles-controls: the Linux bundle alone passes when told, and says so"
  # on macOS the bundle left out is this platform's own: nothing is run
  case "$native" in *-darwin) ;; *) runs=$((runs + 1)) ;; esac
  download
  must_refuse "told of no $system bundle, one there and listed" bundle-unexpected run_told "$commit"
  download
  grep -v " $name\$" "$work/download/SHA256SUMS" >"$work/sums"
  mv "$work/sums" "$work/download/SHA256SUMS"
  must_refuse "told of no $system bundle, one there and not listed" bundle-unexpected run_told "$commit"
  download
  rm "$work/download/$name"
  must_refuse "told of no $system bundle, one listed and not there" bundle-unexpected run_told "$commit"
done

# the development node (#707): a release after the limit must carry it in every
# bundle. The rule is read again with the limit moved below this version, so it
# applies whatever version this build has; this runs last, because it changes
# the rule for the rest of the script.
listing="$(tar -tzf "$tarball")"
if [[ "$listing" == */bin/devnet* ]]; then
  strict="$work/release_bundles_strict.sh"
  sed 's/^LAST_WITHOUT_DEVNET=.*/LAST_WITHOUT_DEVNET="0.0.1"/' "$conf" >"$strict"
  grep -q '^LAST_WITHOUT_DEVNET="0.0.1"$' "$strict" \
    || {
      echo "verify-release-bundles-controls: FAIL the stricter rule was not written"
      exit 1
    }
  conf="$strict"
  # shellcheck source=/dev/null
  . "$strict"
  stand_in_programs="singular open-datum devnet cardano-node"
  download
  run_verify "$commit" >"$work/out" 2>&1 \
    || {
      echo "verify-release-bundles-controls: FAIL a release carrying the development node is refused: $(tail -n 1 "$work/out")"
      exit 1
    }
  echo "verify-release-bundles-controls: a release whose bundles carry the development node passes"
  runs=$((runs + 1))
  for system in $SYSTEMS; do
    [ "$system" != "$native" ] || continue
    for missing in libexec/cardano-node bin/devnet share/devnet/genesis/node-config.json share/plutus.json; do
      download
      name="singular-$version-$system.tar.gz"
      rm -rf "$work/open"
      mkdir -p "$work/open"
      tar -xzf "$work/download/$name" -C "$work/open"
      rm "$work/open/singular-$version-$system/$missing"
      tar -czf "$work/download/$name" -C "$work/open" "singular-$version-$system"
      (cd "$work/download" && sha256sum ./*.tar.gz | sed 's|  \./|  |' >SHA256SUMS)
      must_refuse "the $system bundle without $missing in a release that requires the node" bundle-layout run_verify "$commit"
    done
  done
  # the on-chain archive ships another blueprint than the bundles carry
  download
  rm -rf "$work/onchain-other"
  mkdir -p "$work/onchain-other/onchain"
  printf '{"validators":["another"]}\n' >"$work/onchain-other/onchain/plutus.json"
  printf '%s\n' "$version" >"$work/onchain-other/onchain/version.txt"
  tar -czf "$work/download/singular-onchain-$version.tar.gz" -C "$work/onchain-other" .
  (cd "$work/download" && sha256sum ./*.tar.gz | sed 's|  \./|  |' >SHA256SUMS)
  must_refuse "bundles whose blueprint is not the on-chain archive's" bundle-blueprint-mismatch run_verify "$commit"
fi
for part in smoke controls; do
  started="$(wc -l <"$work/$part.starts")"
  [ "$started" -eq "$runs" ] \
    || {
      echo "verify-release-bundles-controls: FAIL the $part script was started $started times, not once for each of the $runs releases that passed and ran"
      exit 1
    }
  echo "verify-release-bundles-controls: the $part script was started $runs times, once for each release that passed and ran"
done
echo "verify-release-bundles-controls: PASS"
