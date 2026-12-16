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
# a singular whose wallet library carries no commit stamp
cat >"$scratch/unstamped" <<UNSTAMPED
#!/usr/bin/env bash
"$singular" "\$@" | sed -e 's/-commit-[0-9a-f]*/-commit-unknown/'
UNSTAMPED
# a singular whose send page carries one more version paragraph
cat >"$scratch/extraversion" <<EXTRAVERSION
#!/usr/bin/env bash
"$singular" "\$@"
case "\$*" in
  "wallet send --help") printf '\n  Output version information: 0\n  switch: --version\n' ;;
esac
EXTRAVERSION
# a reference whose bundle page cannot be read
cat >"$scratch/partial" <<PARTIAL
#!/usr/bin/env bash
case "\$*" in "bundle --help") exit 3 ;; esac
exec "$cwt" "\$@"
PARTIAL
chmod +x "$scratch/altered" "$scratch/silent" "$scratch/unstamped" "$scratch/partial" "$scratch/extraversion"
# a singular whose wallet library names a malformed release number, an empty one,
# or a commit that is not the whole one
for variant in "badversion:0.." "emptyversion:" "shortcommit"; do
  name=${variant%%:*}
  cat >"$scratch/$name" <<VARIANT
#!/usr/bin/env bash
"$singular" "\$@" | sed -e '$(case $name in
    shortcommit) printf 's/-commit-\\([0-9a-f]\\{7\\}\\)[0-9a-f]*/-commit-\\1/' ;;
    *) printf 's/^cardano-wallet-tools [0-9.]*-commit-/cardano-wallet-tools %s-commit-/' "${variant#*:}" ;;
  esac)'
VARIANT
  chmod +x "$scratch/$name"
done

for control in altered silent unstamped extraversion badversion emptyversion shortcommit; do
  if SINGULAR="$scratch/$control" CWT="$cwt" bash "$check" "$root" >"$scratch/out" 2>&1; then
    echo "control failed: the check passed a $control program" >&2
    cat "$scratch/out" >&2
    exit 1
  fi
  echo "control: the $control program is refused"
done
if SINGULAR="$singular" CWT="$scratch/partial" bash "$check" "$root" >"$scratch/out" 2>&1; then
  echo "control failed: the check passed a reference whose bundle page cannot be read" >&2
  exit 1
fi
echo "control: a reference whose bundle page cannot be read is refused"
