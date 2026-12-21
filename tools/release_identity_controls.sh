#!/usr/bin/env bash
# The release identity rule (release_bundles.sh, version_identity_ok): what
# `--version` must print, by program and release. Every accepted and refused
# shape below is the real output format of the program (`singular --version`
# prints its own line and the wallet library's), a refusal is shown for each way
# the second line can be wrong, and the rule is shown to be the one rule for old
# and new releases.
#
# usage: release_identity_controls.sh RELEASE_BUNDLES_RULES
set -euo pipefail

rules=${1:?usage: release_identity_controls.sh RELEASE_BUNDLES_RULES}
# shellcheck source=/dev/null
. "$rules"

pinned=dc7d385e7a19ec35156cdae046c992c608dfbb76
commit=0123456789abcdef0123456789abcdef01234567
failures=0

accepts() { # accepts LABEL PROGRAM RELEASE PRINTED
  if ! version_identity_ok "$2" "$3" "$commit" "$4"; then
    echo "FAIL: not accepted: $1" >&2
    failures=$((failures + 1))
  fi
}
refuses() { # refuses LABEL PROGRAM RELEASE PRINTED
  if version_identity_ok "$2" "$3" "$commit" "$4"; then
    echo "FAIL: accepted: $1" >&2
    failures=$((failures + 1))
  fi
}

own() { printf '%s %s (commit %s)' "$1" "$2" "$commit"; }
wallet="cardano-wallet-tools 0.12.1-commit-$pinned"

new=1.3.0
accepts "singular, a release naming the wallet library" singular "$new" "$(own singular $new)"$'\n'"$wallet"
accepts "open-datum, a release naming the wallet library" open-datum "$new" "$(own open-datum $new)"$'\n'"$wallet"
accepts "devnet prints its own line only" devnet "$new" "$(own devnet $new)"
accepts "singular of a release published before the line" singular 1.2.0 "$(own singular 1.2.0)"
accepts "singular built from this tree at the last published version" singular 1.2.0 "$(own singular 1.2.0)"$'\n'"$wallet"

refuses "a new release without the wallet line" singular "$new" "$(own singular $new)"
refuses "a wallet line without a commit" singular "$new" "$(own singular $new)"$'\n'"cardano-wallet-tools 0.12.1"
refuses "a wallet line of an unstamped build" singular "$new" "$(own singular $new)"$'\n'"cardano-wallet-tools 0.12.1-commit-unknown"
refuses "a wallet line with a short commit" singular "$new" "$(own singular $new)"$'\n'"cardano-wallet-tools 0.12.1-commit-${pinned:0:7}"
refuses "a release number of dots only" singular "$new" "$(own singular $new)"$'\n'"cardano-wallet-tools 0..-commit-$pinned"
refuses "an empty release number" singular "$new" "$(own singular $new)"$'\n'"cardano-wallet-tools -commit-$pinned"
refuses "a release number of two parts" singular "$new" "$(own singular $new)"$'\n'"cardano-wallet-tools 0.1-commit-$pinned"
refuses "another library named" singular "$new" "$(own singular $new)"$'\n'"cardano-wallet 0.1.0-commit-$pinned"
refuses "a third line" singular "$new" "$(own singular $new)"$'\n'"$wallet"$'\n'"extra"
refuses "another commit on the first line" singular "$new" "singular $new (commit unknown)"$'\n'"$wallet"
refuses "another release on the first line" singular "$new" "$(own singular 9.9.9)"$'\n'"$wallet"
refuses "an old release with an unstamped wallet line" singular 1.2.0 "$(own singular 1.2.0)"$'\n'"cardano-wallet-tools 0.12.1-commit-unknown"
refuses "devnet naming a wallet library" devnet "$new" "$(own devnet $new)"$'\n'"$wallet"

# the output of the built programs, as printed by `singular --version` of an
# unstamped build, then the same output as a stamped build prints it
printed_unstamped=$'singular 1.2.0 (commit unknown)\ncardano-wallet-tools 0.12.1-commit-unknown'
version_identity_ok singular 1.2.0 unknown "$printed_unstamped" && {
  echo "FAIL: the printed form of an unstamped build is accepted" >&2
  failures=$((failures + 1))
}
printed_stamped=${printed_unstamped//commit unknown/commit $commit}
printed_stamped=${printed_stamped//commit-unknown/commit-$pinned}
accepts "the printed form of a stamped build" singular 1.2.0 "$printed_stamped"

# the rule changes at the release after the last one without the line
wallet_identity_required "$LAST_WITHOUT_WALLET_IDENTITY" && {
  echo "FAIL: $LAST_WITHOUT_WALLET_IDENTITY, published without the line, requires it" >&2
  failures=$((failures + 1))
}
wallet_identity_required 1.2.1 || {
  echo "FAIL: 1.2.1 does not require the line" >&2
  failures=$((failures + 1))
}

if [ "$failures" -ne 0 ]; then
  echo "release-identity-controls: $failures failure(s)" >&2
  exit 1
fi
echo "release-identity-controls: PASS — the identity rule accepts the real forms and refuses each wrong second line"
