#!/usr/bin/env bash
# Builds the proof program twice from the same source: natively and for wasm32-wasi.
# Run from this folder. usage: build.sh patch | native | wasm
#
# native  needs the application's dev shell:
#         nix develop ../../applications/open-datum/offchain -c ./build.sh native
# wasm    needs wasm32-wasi-ghc 9.12 and the wasm32 builds of libsodium, secp256k1 and blst, all from the
#         flake of https://github.com/lambdasistemi/cardano-ledger-wasm at 845877fde0907b58b150a2c8302033b4e73e9061.
#         WASM_LIBRARIES is a list of their install folders, separated by colons.
set -euo pipefail

lockness=.work/haskell-lockness
commit=e53b1be890f8d980b26065ea82b6a697a9ee9dc5

patch_provider() {
  [ -e "$lockness" ] && return
  git clone --quiet https://github.com/lambdasistemi/haskell-lockness "$lockness"
  git -C "$lockness" checkout --quiet "$commit"
  git -C "$lockness" apply "$PWD/patches/haskell-lockness-transport-seam.patch"
}

case "${1:-}" in
  patch) patch_provider ;;
  native)
    patch_provider
    cabal build --project-file=cabal.project --builddir=.work/native exe:browser-registry-proof
    ;;
  wasm)
    patch_provider
    folders=()
    IFS=: read -ra libraries <<<"${WASM_LIBRARIES:?the install folders of the wasm32 C libraries}"
    for library in "${libraries[@]}"; do
      folders+=("--extra-lib-dirs=$library/lib" "--extra-include-dirs=$library/include")
    done
    wasm32-wasi-cabal build --project-file=cabal-wasm.project --builddir=.work/wasm "${folders[@]}" exe:browser-registry-proof
    ;;
  *)
    echo "usage: build.sh patch | native | wasm" >&2
    exit 2
    ;;
esac
