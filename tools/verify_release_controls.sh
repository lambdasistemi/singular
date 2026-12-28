#!/usr/bin/env bash
# verify-release-controls (#326): every refusal of `verify-release`, each
# produced by the verifier itself, by its own failure, and matched by its
# name.
#
# usage: verify_release_controls.sh RELEASE-DIR
#          [--bundles BUNDLES-DIR [--without-macos-bundle]]
#
# RELEASE-DIR holds a release as the pipeline assembles it (`nix run
# .#release-artifacts -- RELEASE-DIR`): the documentation archive, the
# on-chain archive and SHA256SUMS. It is never modified. With --bundles,
# BUNDLES-DIR holds the release's bundles, one per platform (the Linux one alone
# with --without-macos-bundle, which the verifier is then told), and only the
# control of the bundle path runs (see its comment below).
#
#   enabled test build      compiled hooks refused as harness-code-present
#   published v0.7.0         the real release, downloaded unauthenticated
#                            from GitHub; it predates the stated model
#                            revision and must be refused as
#                            model-revision-missing after its sums pass
#   sum-mismatch, three ways one byte appended to the documentation
#                            archive; one byte appended to the on-chain
#                            archive; a file inside the on-chain archive
#                            changed with the archive's own SHA256SUMS left
#                            as it was (the release's sums recomputed)
#   model-revision-missing   the on-chain archive without MODEL-REVISION
#   model-revision-mismatch  MODEL-REVISION naming another commit
#   member-missing, three ways the on-chain archive without its flake lock;
#                            without its open-datum entry point;
#                            without its singular entry point
#   command-failed, two ways the archive's offchain flake made unevaluable
#                            (the build fails, nothing runs); and the
#                            archive's compiled blueprint replaced by an
#                            empty code, retaining titles and hashes for rig
#                            setup, so the build passes and the journey's
#                            first creation command itself refuses
#   bundles, three ways      a release of a version that ships bundles, read
#                            without them and not said to have none, refused as
#                            download-failed naming the first bundle; the same
#                            release said to have none (`--without-bundles`)
#                            passing every check up to the archive build and
#                            refused only there, at the identity of its version;
#                            a release said to have none but carrying a bundle
#                            refused as sum-mismatch. The flag without `--assets`
#                            is a usage refusal (exit 2): a published release
#                            is never read without its bundles
#   macOS bundle, three ways a release with the Linux bundle alone, not said to
#                            have no macOS one, refused as download-failed
#                            naming it; a release said to have none but
#                            carrying one refused as bundle-unexpected;
#                            `--without-macos-bundle` without `--assets` a
#                            usage refusal (exit 2), and so is the flag
#                            together with `--without-bundles`
#   release without bundles, two ways
#                            a release of v0.12.0, which shipped none, read the
#                            ordinary way, passing its sums and refused at its
#                            model revision; and `--without-macos-bundle` for it
#                            a usage refusal (exit 2) that says why, before
#                            anything is announced
#
# Each variant is a copy of RELEASE-DIR, mutated, with the checksum
# manifests recomputed so that only the intended check can refuse it, and
# each must be refused only after every check before its own reported
# PASS: the variants that pass up to the build or the journey are the
# accepting control for every check before it. The variants are presented
# to the verifier as its download input (`--assets`, with `--without-bundles`
# because an assembled release carries none); only the published control
# downloads. Exit 0 iff every control refuses by its own name.
set -euo pipefail

bundles=""
bundle_flags=()
if [ "$#" -eq 4 ] && [ "$2" = --bundles ] && [ "$4" = --without-macos-bundle ]; then
  bundle_flags=("$4")
  set -- "$1" "$2" "$3"
fi
if [ "$#" -eq 3 ] && [ "$2" = --bundles ]; then
  bundles="$3"
  set -- "$1"
fi
[ "$#" -eq 1 ] || {
  echo "usage: $0 RELEASE-DIR [--bundles BUNDLES-DIR [--without-macos-bundle]]" >&2
  exit 2
}
release="$(cd "$1" && pwd)"
verify="${VERIFY_RELEASE:-verify-release}"
command -v "$verify" >/dev/null || {
  echo "verify-release-controls: FAIL: no verifier at $verify" >&2
  exit 1
}
onchain="$(cd "$release" && echo singular-onchain-*.tar.gz)"
[ -f "$release/$onchain" ] || {
  echo "verify-release-controls: FAIL: no on-chain archive in $release" >&2
  exit 1
}
version="${onchain#singular-onchain-}"
version="${version%.tar.gz}"
docs="singular-docs-$version.tar.gz"
scratch="$(mktemp -d "${RUNNER_TEMP:-/tmp}/verify-release-controls.XXXXXX")"
trap 'chmod -R u+w "$scratch"; rm -rf "$scratch"' EXIT
fail() {
  echo "verify-release-controls: FAIL: $*" >&2
  exit 1
}
before="$(sha256sum "$release"/* | sha256sum)"

# What the variants are read as: a release assembled and not published has no
# bundles, so the verifier is told so; the bundle controls change these.
staged_flags=(--without-bundles)
staged_version="$version"

# check LABEL NAME FRAGMENT PASSED NOT-PASSED — run the verifier over the
# variant LABEL (`published` downloads instead); it must exit 1, refused by
# NAME with FRAGMENT in its detail, after every stage in PASSED (a
# space-separated list) reported PASS and no stage in NOT-PASSED did.
check() {
  local label="$1" name="$2" fragment="$3" passed="$4" unpassed="$5"
  local log="$scratch/$label.log" status=0 stage line
  if [ "$label" = published ]; then
    "$verify" v0.7.0 >"$log" 2>&1 || status=$?
  else
    "$verify" --assets "$scratch/$label" ${staged_flags[@]+"${staged_flags[@]}"} "v$staged_version" >"$log" 2>&1 || status=$?
  fi
  [ "$status" -eq 1 ] \
    || fail "$label: the verifier exited $status, not 1: $(tail -n 3 "$log" | tr '\n' ' ')"
  # A refusal may quote a multi-line `--version`: take it whole, on one line.
  line="$(sed -n '/^verify-release: REFUSED /,$p' "$log" | tr '\n' ' ')"
  case "$line" in
    "verify-release: REFUSED $name: "*"$fragment"*) ;;
    *) fail "$label: not refused as $name ($fragment): ${line:-no refusal line}" ;;
  esac
  for stage in $passed; do
    grep -q "^verify-release: ${stage//_/ }: PASS" "$log" \
      || fail "$label: refused before its ${stage//_/ } check passed"
  done
  for stage in $unpassed; do
    ! grep -q "^verify-release: ${stage//_/ }: PASS" "$log" \
      || fail "$label: its ${stage//_/ } check passed"
  done
  echo "control: $label -> $line"
}

# copy LABEL — the release as assembled, under $scratch/LABEL.
copy() {
  mkdir -p "$scratch/$1"
  cp "$release"/* "$scratch/$1/"
}

# variant LABEL MUTATOR [keep-inner] — a copy of the release whose
# extracted on-chain archive MUTATOR edits, its own SHA256SUMS recomputed
# in the assembler's format unless keep-inner, repacked, and the release's
# SHA256SUMS recomputed over both archives.
variant() {
  local label="$1" mutator="$2" keep="${3:-}" tree="$scratch/$1-tree"
  copy "$label"
  mkdir -p "$tree"
  tar -xzf "$release/$onchain" -C "$tree"
  "$mutator" "$tree"
  if [ "$keep" != keep-inner ]; then
    (cd "$tree" && find . -type f ! -name SHA256SUMS | sed 's|^\./||' | LC_ALL=C sort \
      | while IFS= read -r path; do sha256sum "$path"; done) >"$scratch/$label.sums"
    mv "$scratch/$label.sums" "$tree/SHA256SUMS"
  fi
  tar --sort=name --mtime=@1 --owner=0 --group=0 --numeric-owner -C "$tree" -cf - . \
    | gzip -n >"$scratch/$label/$onchain"
  (cd "$scratch/$label" && sha256sum "$docs" "$onchain" >SHA256SUMS)
}

no_model_revision() { rm "$1/MODEL-REVISION"; }
other_model_revision() { printf '%040d\n' 0 >"$1/MODEL-REVISION"; }
no_flake_lock() { rm "$1/offchain/flake.lock"; }
# #528 slice 4: the release ships both executables. Removing either entry
# point must refuse as member-missing naming that member.
no_open_datum() { rm "$1/applications/open-datum/offchain/app/Main.hs"; }
no_singular() { rm "$1/offchain/cli/Main.hs"; }
changed_readme() { printf '\n' >>"$1/README.md"; }
broken_flake() { printf '\n}\n' >>"$1/offchain/flake.nix"; }
empty_blueprint() {
  jq '.validators |= map(.compiledCode = "")' "$1/onchain/plutus.json" >"$1/onchain/empty.json"
  mv "$1/onchain/empty.json" "$1/onchain/plutus.json"
}
# This deliberately builds ordinary-named outputs with the real test flag
# enabled. The same compiled checker must reject that hook-bearing artifact.
test_build_enabled() {
  sed -i 's/testHarness ? false/testHarness ? true/' "$1/offchain/nix/project.nix"
}

# The bundle path (#747): a release with its bundles plays the downloaded bundle
# of this platform. A bundle that names its release and passes every bundle
# check, but whose open-datum starts only to name itself, is refused by the
# journey after every check before it passed. The bundles are built by their own
# workflow, so this runs, and nothing else does, where that workflow has built
# them: BUNDLES-DIR holds the release's bundles, one per platform.
if [ -n "$bundles" ]; then
  bundles="$(cd "$bundles" && pwd)"
  bundles_before="$(sha256sum "$bundles"/* | sha256sum)"
  # shellcheck source=/dev/null
  native="$(. "${VERIFY_RELEASE_BUNDLES_CONF:?the bundle rule is not named}" && native_system)"
  top="singular-$version-$native"
  [ -f "$bundles/$top.tar.gz" ] || fail "no bundle of $native in $bundles"
  # the commit the assembled release states is the one every bundle must state
  VERIFY_RELEASE_TAG_COMMIT="$(tar -xzOf "$release/$onchain" ./RELEASE-COMMIT | tr -d '\n')"
  export VERIFY_RELEASE_TAG_COMMIT
  copy bundle-journey-fails
  cp --no-preserve=mode "$bundles"/singular-"$version"-*.tar.gz "$scratch/bundle-journey-fails/"
  tree="$scratch/bundle-journey-fails-tree"
  mkdir -p "$tree"
  tar -xzf "$bundles/$top.tar.gz" -C "$tree"
  chmod -R u+w "$tree"
  sed -i 's/^set -eu$/set -eu\ncase ${1-} in --version | --help | -h) ;; *) echo "open-datum: unavailable" >\&2; exit 1 ;; esac/' "$tree/$top/bin/open-datum"
  grep -qF 'open-datum: unavailable' "$tree/$top/bin/open-datum" || fail "the bundle mutation did not apply"
  tar --sort=name --mtime=@1 --owner=0 --group=0 --numeric-owner -C "$tree" -cf - "$top" \
    | gzip -n >"$scratch/bundle-journey-fails/$top.tar.gz"
  (cd "$scratch/bundle-journey-fails" && sha256sum "$docs" "$onchain" singular-"$version"-*.tar.gz >SHA256SUMS)
  staged_flags=(${bundle_flags[@]+"${bundle_flags[@]}"})
  check bundle-journey-fails command-failed "the journey exited" "sums model_revision members bundles build release_build" "journey"
  [ "$(sha256sum "$bundles"/* | sha256sum)" = "$bundles_before" ] || fail "the bundles were modified"
  [ "$(sha256sum "$release"/* | sha256sum)" = "$before" ] || fail "the assembled release was modified"
  echo "verify-release-controls: PASS — the v$version release with its bundles, one of which names its release and whose open-datum then fails every command, refused as command-failed by the journey after the sums, the model revision, the members, the bundle checks, the build and the release build passed; the assembled release and the bundles unmodified"
  exit 0
fi

check published model-revision-missing "states no MODEL-REVISION" "sums" "model_revision"

copy docs-byte
printf 'x' >>"$scratch/docs-byte/$docs"
check docs-byte sum-mismatch "$docs" "" "sums"

copy onchain-byte
printf 'x' >>"$scratch/onchain-byte/$onchain"
check onchain-byte sum-mismatch "$onchain" "" "sums"

variant inner-file changed_readme keep-inner
check inner-file sum-mismatch "README.md" "" "sums"

variant no-revision no_model_revision
check no-revision model-revision-missing "states no MODEL-REVISION" "sums" "model_revision"

variant other-revision other_model_revision
check other-revision model-revision-mismatch "states 0000000000000000000000000000000000000000" "sums" "model_revision"

variant no-flake-lock no_flake_lock
check no-flake-lock member-missing "offchain/flake.lock" "sums model_revision" "members"

variant no-open-datum no_open_datum
check no-open-datum member-missing "applications/open-datum/offchain/app/Main.hs" "sums model_revision" "members"

variant no-singular no_singular
check no-singular member-missing "offchain/cli/Main.hs" "sums model_revision" "members"

variant broken-flake broken_flake
check broken-flake command-failed "nix build .#singular" "sums model_revision members" "build"

variant empty-blueprint empty_blueprint
check empty-blueprint command-failed "the journey exited" "sums model_revision members build" "journey"
grep -F 'journey: create-first: client-refusal/' "$scratch/empty-blueprint.log" >/dev/null \
  || fail "empty-blueprint: the first creation command did not report its own refusal: $(tail -n 8 "$scratch/empty-blueprint.log" | tr '\n' ' ')"

variant test-build-enabled test_build_enabled
check test-build-enabled harness-code-present "release-binary: REFUSED" "sums model_revision members build" "release_build journey"

# the bundle rule, at a version that ships bundles whatever the current one is
mkdir -p "$scratch/bundles-missing"
cp "$release/$onchain" "$scratch/bundles-missing/singular-onchain-99.0.0.tar.gz"
cp "$release/$docs" "$scratch/bundles-missing/singular-docs-99.0.0.tar.gz"
(cd "$scratch/bundles-missing" && sha256sum singular-docs-99.0.0.tar.gz singular-onchain-99.0.0.tar.gz >SHA256SUMS)
cp -r "$scratch/bundles-missing" "$scratch/bundles-waived"
staged_version=99.0.0
staged_flags=()
check bundles-missing download-failed "singular-99.0.0-x86_64-linux.tar.gz" "" "sums"
staged_flags=(--without-bundles)
check bundles-waived command-failed "not its own line (singular 99.0.0 (commit" "sums model_revision members build" "release_build journey"
staged_version="$version"

copy with-bundle
printf 'x' >"$scratch/with-bundle/singular-$version-x86_64-linux.tar.gz"
(cd "$scratch/with-bundle" && sha256sum "$docs" "$onchain" "singular-$version-x86_64-linux.tar.gz" >SHA256SUMS)
check with-bundle sum-mismatch "singular-$version-x86_64-linux.tar.gz" "" "sums"

for flag in --without-bundles --without-macos-bundle; do
  status=0
  "$verify" "$flag" "v$version" >"$scratch/flag-alone.log" 2>&1 || status=$?
  [ "$status" -eq 2 ] \
    || fail "$flag without --assets exited $status, not 2: $(tail -n 3 "$scratch/flag-alone.log" | tr '\n' ' ')"
  echo "control: flag-alone $flag -> usage refusal (exit 2)"
done

# a release with the Linux bundle alone: refused unless said to have no macOS
# bundle, and said to have none it must carry none
mkdir -p "$scratch/macos-missing"
cp "$scratch/bundles-missing"/* "$scratch/macos-missing/"
printf 'x' >"$scratch/macos-missing/singular-99.0.0-x86_64-linux.tar.gz"
(cd "$scratch/macos-missing" && sha256sum singular-docs-99.0.0.tar.gz singular-onchain-99.0.0.tar.gz singular-99.0.0-x86_64-linux.tar.gz >SHA256SUMS)
staged_version=99.0.0
staged_flags=()
check macos-missing download-failed "singular-99.0.0-aarch64-darwin.tar.gz" "" "sums"
staged_version="$version"

# no bundles at all and no macOS bundle are two different things to be told
status=0
"$verify" --assets "$release" --without-bundles --without-macos-bundle "v$version" \
  >"$scratch/both-flags.log" 2>&1 || status=$?
[ "$status" -eq 2 ] \
  || fail "--without-bundles with --without-macos-bundle exited $status, not 2: $(tail -n 3 "$scratch/both-flags.log" | tr '\n' ' ')"
echo "control: both-flags -> usage refusal (exit 2)"

copy with-macos-bundle
printf 'x' >"$scratch/with-macos-bundle/singular-$version-aarch64-darwin.tar.gz"
staged_flags=(--without-macos-bundle)
check with-macos-bundle bundle-unexpected "singular-$version-aarch64-darwin.tar.gz" "" "sums"

# a release up to the last without bundles keeps its old rule, and has no Linux
# bundle of its own to check alone
mkdir -p "$scratch/old-release"
cp "$scratch/no-revision/$onchain" "$scratch/old-release/singular-onchain-0.12.0.tar.gz"
cp "$scratch/no-revision/$docs" "$scratch/old-release/singular-docs-0.12.0.tar.gz"
(cd "$scratch/old-release" && sha256sum singular-docs-0.12.0.tar.gz singular-onchain-0.12.0.tar.gz >SHA256SUMS)
staged_version=0.12.0
staged_flags=()
check old-release model-revision-missing "states no MODEL-REVISION" "sums" "model_revision"
staged_version="$version"
status=0
"$verify" --assets "$scratch/old-release" --without-macos-bundle v0.12.0 \
  >"$scratch/old-release-flag.log" 2>&1 || status=$?
[ "$status" -eq 2 ] \
  || fail "--without-macos-bundle for v0.12.0 exited $status, not 2: $(tail -n 3 "$scratch/old-release-flag.log" | tr '\n' ' ')"
grep -qF 'v0.12.0 ships no bundles' "$scratch/old-release-flag.log" \
  || fail "--without-macos-bundle for v0.12.0 did not say why: $(tail -n 3 "$scratch/old-release-flag.log" | tr '\n' ' ')"
! grep -qF 'no macOS bundle was built here' "$scratch/old-release-flag.log" \
  || fail "--without-macos-bundle for v0.12.0 announced a Linux bundle before refusing"
echo "control: old-release --without-macos-bundle -> usage refusal (exit 2)"

[ "$(sha256sum "$release"/* | sha256sum)" = "$before" ] || fail "the assembled release was modified"
echo "verify-release-controls: PASS — the published v0.7.0 and seventeen mutated copies of the v$version assets each refused by name, after every check before its own passed; each of the two flags refused without --assets, both together, and the macOS one for a release without bundles; the assembled release unmodified"
