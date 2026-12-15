# shellcheck shell=bash
# The release bundles (#695), in one place for the publisher and for
# verify-release.
#
# Every release after LAST_WITHOUT ships one bundle per platform in SYSTEMS,
# named singular-<version>-<system>.tar.gz and listed in the release's one
# SHA256SUMS. Releases up to LAST_WITHOUT were published before bundles
# existed and keep their old rule. The platforms are the ones the flake's
# release-bundle output and the release-bundles workflow's matrix build; a
# platform missing from either one fails the publisher, which refuses to
# publish a release without every bundle listed here.
#
# Every release after LAST_WITHOUT_DEVNET also carries the development node
# in each bundle (#707): the devnet launcher, cardano-node and the genesis
# files. The bundles of earlier releases do not, and stay valid as published.
#
# Every release after LAST_WITHOUT_CONTRACT_TABLE also carries the table from the
# hash of Singular's state contract to the releases that carry it (#728), under
# share/singular-registry/data/contracts, which the programs read to say which
# release made a registry they refuse. The bundles of the releases up to it do
# not, and stay valid as published: it is the newest release published without
# the table (0.15.0, published on 2026-10-21 before the table existed). A release
# published before the table merges moves it again, to that release.
# shellcheck disable=SC2034
SYSTEMS="x86_64-linux aarch64-darwin"
LAST_WITHOUT="0.12.0"
LAST_WITHOUT_DEVNET="0.13.1"
LAST_WITHOUT_CONTRACT_TABLE="0.15.0"

# version_after VERSION LIMIT: succeeds when VERSION is newer than LIMIT.
version_after() {
  [ "$1" != "$2" ] \
    && [ "$(printf '%s\n%s\n' "$1" "$2" | LC_ALL=C sort -V | tail -n 1)" = "$1" ]
}

# bundles_required VERSION: succeeds when a release of this version ships bundles.
bundles_required() {
  version_after "$1" "$LAST_WITHOUT"
}

# devnet_required VERSION: succeeds when its bundles carry the development node.
devnet_required() {
  version_after "$1" "$LAST_WITHOUT_DEVNET"
}

# contract_table_required VERSION: succeeds when its bundles carry the table of releases.
contract_table_required() {
  version_after "$1" "$LAST_WITHOUT_CONTRACT_TABLE"
}

# native_system: the bundle system name of the machine running this.
native_system() {
  case "$(uname -s)/$(uname -m)" in
    Linux/x86_64) echo x86_64-linux ;;
    Linux/aarch64 | Linux/arm64) echo aarch64-linux ;;
    Darwin/arm64) echo aarch64-darwin ;;
    Darwin/x86_64) echo x86_64-darwin ;;
    *) echo "unknown-$(uname -s)-$(uname -m)" ;;
  esac
}

# Every release after LAST_WITHOUT_WALLET_IDENTITY names the wallet library it
# embeds on a second line of --version, with the commit it was built from
# (#691). The programs of the releases up to it print their own line only,
# and stay valid as published.
# shellcheck disable=SC2034
LAST_WITHOUT_WALLET_IDENTITY="1.2.0"

# wallet_identity_required VERSION: succeeds when a release of this version names
# the wallet library in --version.
wallet_identity_required() {
  version_after "$1" "$LAST_WITHOUT_WALLET_IDENTITY"
}

# version_identity_ok PROGRAM RELEASE COMMIT PRINTED: succeeds when the whole of
# what `PROGRAM --version` printed is its own line, `PROGRAM RELEASE (commit
# COMMIT)`, then the wallet library's, `cardano-wallet-tools VERSION-commit-HEX`
# (a release number of three numbers and a stamped 40-character commit: never
# `-commit-unknown`, never absent, never a third line).
# The own line alone is accepted for the programs that do not embed the library
# (devnet) and for a release published before the line existed.
version_identity_ok() {
  local program=$1 release=$2 commit=$3 printed=$4 count
  count=$(printf '%s\n' "$printed" | wc -l)
  [ "$(printf '%s\n' "$printed" | sed -n 1p)" = "$program $release (commit $commit)" ] || return 1
  if [ "$count" -eq 1 ]; then
    [ "$program" = devnet ] || ! wallet_identity_required "$release"
    return
  fi
  [ "$program" != devnet ] && [ "$count" -eq 2 ] \
    && [[ "$(printf '%s\n' "$printed" | sed -n 2p)" =~ ^cardano-wallet-tools\ [0-9]+\.[0-9]+\.[0-9]+-commit-[0-9a-f]{40}$ ]]
}
