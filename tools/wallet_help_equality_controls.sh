#!/usr/bin/env bash
# Controls for tools/wallet_help_equality.sh: the check refuses a program
# whose wallet page differs from the shared tree's by one word, and a program
# that does not answer a wallet command. Each control wraps the real
# `singular` and the real `cwt`, so a pass of the check is not an artifact of
# a fixture.
#
# Usage: tools/wallet_help_equality_controls.sh [repo-root]
set -euo pipefail

root=${1:-$PWD}
singular=${SINGULAR:-$(nix build --quiet --no-link --print-out-paths "$root/offchain#singular")/bin/singular}
cwt=${CWT:-$(nix build --quiet --no-link --print-out-paths "$root/offchain#cwt")/bin/cwt}
check=${WALLET_HELP_CHECK:-$(dirname "$0")/wallet_help_equality.sh}

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

# a singular whose pages carry one extra word
cat >"$scratch/altered" <<ALTERED
#!/usr/bin/env bash
"$singular" "\$@" | sed -e 's/^Usage:/Usage (altered):/'
ALTERED
# a singular that refuses every wallet page
cat >"$scratch/silent" <<SILENT
#!/usr/bin/env bash
exit 2
SILENT
chmod +x "$scratch/altered" "$scratch/silent"

for control in altered silent; do
  if SINGULAR="$scratch/$control" CWT="$cwt" bash "$check" "$root" >"$scratch/out" 2>&1; then
    echo "control failed: the check passed a $control program" >&2
    cat "$scratch/out" >&2
    exit 1
  fi
  echo "control: the $control program is refused"
done
