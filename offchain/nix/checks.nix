{
  pkgs,
  components,
  ledgerComponents,
  locknessComponents,
  shell,
  cardanoNode,
  ghc,
  cwt,
  stateBlueprint,
  stateScriptIdentity,
}:
let
  # Every Haskell source, package description and session-site table
  # (session-sites.tsv) of the repository, and nothing else: the source census
  # reads them at run time. A flake source holds the tracked files only, so
  # build output, worktree copies and untracked files are not in it.
  haskellSources = pkgs.lib.fileset.toSource {
    root = ../..;
    fileset = pkgs.lib.fileset.fileFilter (
      file: file.hasExt "hs" || file.hasExt "cabal" || file.name == "session-sites.tsv"
    ) ../..;
  };
  # Recorded tests read fixtures relative to cwd and copy them for mutation.
  # Stage writable copies so their corruption controls work from any cwd.
  cageTestsWrapped = pkgs.writeShellApplication {
    name = "cage-tests";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      fixture_dir=$(mktemp -d)
      trap 'rm -rf "$fixture_dir"' EXIT
      mkdir -p "$fixture_dir/test"
      cp -R ${../test/fixtures} "$fixture_dir/test/fixtures"
      chmod -R u+w "$fixture_dir/test/fixtures"
      export SINGULAR_READER_CORPUS=${../../models/singular-application-held/reader-corpus.json}
      export SINGULAR_RELEASE_HISTORY=${../../CHANGELOG.md}
      export SINGULAR_COMPATIBILITY_ROWS=${../../docs/compatibility.rows.json}
      export SINGULAR_STATE_BLUEPRINT=${stateBlueprint}
      export SINGULAR_STATE_SCRIPT_IDENTITY=${stateScriptIdentity}
      export SINGULAR_HASKELL_SOURCES=${haskellSources}
      cd "$fixture_dir"
      ${pkgs.lib.getExe components.tests.cage-tests} "$@"
    '';
  };
  # The adapter over haskell-lockness serves its recorded answers over a
  # local server; they are read relative to cwd.
  locknessTestsWrapped = pkgs.writeShellApplication {
    name = "lockness-provider-tests";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      fixture_dir=$(mktemp -d)
      trap 'rm -rf "$fixture_dir"' EXIT
      mkdir -p "$fixture_dir/test"
      cp -R ${../lockness-ledger-provider/test/fixtures} "$fixture_dir/test/fixtures"
      chmod -R u+w "$fixture_dir/test/fixtures"
      cd "$fixture_dir"
      ${pkgs.lib.getExe locknessComponents.tests.lockness-provider-tests} "$@"
    '';
  };
  # The devnet end-to-end spawns cardano-node as a subprocess via
  # System.Process.proc, which looks the binary up on PATH.
  # Wrap the test binary so it brings its own cardano-node —
  # pinned in the top-level flake.nix to match the devnet
  # Dockerfile.
  e2eTestsRaw = components.tests.e2e-tests;
  e2eTestsWrapped =
    pkgs.runCommand "cage-tests-e2e"
      {
        buildInputs = [ pkgs.makeWrapper ];
        meta = (e2eTestsRaw.meta or { }) // {
          mainProgram = "cage-tests-e2e";
        };
      }
      ''
        mkdir -p $out/bin
        makeWrapper ${pkgs.lib.getExe e2eTestsRaw} $out/bin/cage-tests-e2e \
          --prefix PATH : ${cardanoNode}/bin
      '';
  # A check executes the same binary as its app and retains its output.
  # No devnet process belongs in these sandboxed unit checks.
  unitCheck =
    name: app:
    pkgs.runCommand "${name}-check"
      {
        nativeBuildInputs = [ pkgs.glibcLocales ];
        LANG = "C.UTF-8";
        LC_ALL = "C.UTF-8";
      }
      ''
        ${pkgs.lib.getExe app} > "$out" 2>&1 || { cat "$out"; exit 1; }
      '';
  # #892: a bundle written by the staged-run code, checked offline by the
  # pinned wallet tools with the rule set package of the fixtures. The
  # command runs inside the Nix sandbox, which has no network. The control
  # is the same bundle with its producers removed: the same command refuses it.
  bundleOfflineApp = pkgs.writeShellApplication {
    name = "bundle-offline-check";
    runtimeInputs = [
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
      cwt
    ];
    text = ''
      work=$(mktemp -d)
      trap 'rm -rf "$work"' EXIT
      rules=${../test/fixtures/bundle-rules/input-ceiling-conforming}
      SINGULAR_BUNDLE_OFFLINE_DIR="$work" ${pkgs.lib.getExe cageTestsWrapped} \
        --fail-on=empty \
        --match "writes a version 2 bundle carrying exactly"
      bundle="$work/state-create.bundle"
      test -s "$bundle"
      echo "offline check: $bundle against the rule set package"
      cwt bundle check "$bundle" --rules "$rules"
      jq '.producers = []' "$bundle" > "$work/stripped.bundle"
      if cwt bundle check "$work/stripped.bundle" --rules "$rules" > "$work/control.out" 2>&1; then
        echo "control: the bundle without its producers was accepted" >&2
        exit 1
      fi
      grep -q "missing-producer" "$work/control.out"
      echo "control: the bundle without its producers is refused: $(grep -m1 missing-producer "$work/control.out")"
    '';
  };
  # GHC flags that expose exactly the interface package's own dependencies, as
  # Cabal does when it compiles one of its modules, with the default extensions
  # of its Cabal file.
  interfaceFlags = ''
    # Every library the interface package was built against: its propagated
    # build inputs, followed transitively.
    dbs=()
    declare -A seen=()
    queue=(${ledgerComponents.library})
    while [ ''${#queue[@]} -gt 0 ]; do
      p=''${queue[0]}
      queue=("''${queue[@]:1}")
      [ -n "''${seen[$p]:-}" ] && continue
      seen[$p]=1
      [ -d "$p/package.conf.d" ] && dbs+=(-package-db "$p/package.conf.d")
      if [ -f "$p/nix-support/propagated-build-inputs" ]; then
        read -r -a next < "$p/nix-support/propagated-build-inputs" || true
        queue+=("''${next[@]}")
      fi
    done
    for id in $(sed -n '/^depends:/,/^[a-z-]*:/p' \
        ${ledgerComponents.library}/package.conf.d/singular-ledger-provider-*.conf \
        | grep -v '^[a-z-]*:' ); do
      dbs+=(-package-id "$id")
    done
    dbs=(-hide-all-packages "''${dbs[@]}" -XDerivingStrategies
      -XDuplicateRecordFields -XOverloadedStrings -XRecordWildCards -XStrictData)
  '';
  # #326 R4: a SignedTx is constructible only by signing. The project's
  # GHC type-checks the fixtures under signed-tx-control against the
  # defining Signing module, with the interface package's
  # compiled dependencies: no cabal, no package index (D-011).
  signedTxControl =
    pkgs.runCommand "signed-tx-control"
      {
        nativeBuildInputs = [ ghc ];
        src = pkgs.lib.fileset.toSource {
          root = ../..;
          fileset = pkgs.lib.fileset.unions [
            ../../tools/signed_tx_control.sh
            ../../tools/signing-exports.allow
            ../signed-tx-control
            ../singular-ledger-provider/src/Singular/Registry/Signing.hs
            ../singular-ledger-provider/src/Singular/Registry/Wallet.hs
          ];
        };
      }
      ''
        ${interfaceFlags}
        bash $src/tools/signed_tx_control.sh "$src" -- "''${dbs[@]}" | tee $out
      '';
  # Another package cannot change what a provider address shows: the module is
  # compiled with outside modules that try.
  providerAddressSealed =
    pkgs.runCommand "provider-address-sealed"
      {
        nativeBuildInputs = [ ghc ];
        src = pkgs.lib.fileset.toSource {
          root = ../..;
          fileset = pkgs.lib.fileset.unions [
            ../../tools/provider_address_sealed.sh
            ../provider-address-control
            ../singular-ledger-provider/src/Singular/Registry/ProviderAddress.hs
          ];
        };
      }
      ''
        ${interfaceFlags}
        bash $src/tools/provider_address_sealed.sh "$src" -- "''${dbs[@]}" | tee $out
      '';
  # The shipped network data is found through the built package: the test runs
  # from an empty directory with an empty environment, so the only way to the
  # files is the lookup the package compiles in. The control points the same
  # lookup at an empty directory and requires the test to fail.
  packagedLookup = pkgs.runCommand "network-data-packaged-lookup" { } ''
    exe=${pkgs.lib.getExe ledgerComponents.tests.packaged-lookup}
    empty=$(mktemp -d)
    cd "$empty"
    env -i "$exe" > "$out"
    cat "$out"
    if env -i singular_ledger_provider_datadir="$empty" "$exe" > control.log 2>&1; then
      echo "packaged lookup control: the test passed against an empty data directory" >&2
      exit 1
    fi
    grep -q "not found" control.log
  '';
  # The primary registry library builds without the chain backend: its sources
  # are compiled by the project's GHC against exactly the packages the library
  # declares, which include the interface package and not the backend. The
  # control plants an import of a backend module in a primary-library module
  # and requires the same compilation to fail on that module.
  registryCoreWithoutBackend =
    pkgs.runCommand "registry-core-without-backend"
      {
        nativeBuildInputs = [ ghc ];
        src = pkgs.lib.fileset.toSource {
          root = ../..;
          fileset = pkgs.lib.fileset.unions [ ../lib ];
        };
      }
      ''
        dbs=()
        declare -A seen=()
        queue=(${components.library})
        while [ ''${#queue[@]} -gt 0 ]; do
          p=''${queue[0]}
          queue=("''${queue[@]:1}")
          [ -n "''${seen[$p]:-}" ] && continue
          seen[$p]=1
          [ -d "$p/package.conf.d" ] && dbs+=(-package-db "$p/package.conf.d")
          if [ -f "$p/nix-support/propagated-build-inputs" ]; then
            read -r -a next < "$p/nix-support/propagated-build-inputs" || true
            queue+=("''${next[@]}")
          fi
        done
        for id in $(sed -n '/^depends:/,/^[a-z-]*:/p' \
            ${components.library}/package.conf.d/singular-registry-*.conf \
            | grep -v '^[a-z-]*:' ); do
          dbs+=(-package-id "$id")
        done
        compile() {
          ghc -O0 -w -XGHC2021 -XDerivingStrategies -XDuplicateRecordFields \
            -XOverloadedStrings -XRecordWildCards -XStrictData \
            -i"$1" -outputdir "$2" --make $(find "$1" -name '*.hs') \
            -hide-all-packages "''${dbs[@]}"
        }
        work=$(mktemp -d)
        compile "$src/offchain/lib" "$work/plain" > "$out"
        cp -r "$src/offchain/lib" "$work/planted-lib"
        chmod -R u+w "$work/planted-lib"
        sed -i '0,/^import /s//import Lockness.Koios ()\nimport /' "$work/planted-lib/Singular/Reader.hs"
        grep -q '^import Lockness.Koios ()' "$work/planted-lib/Singular/Reader.hs"
        if compile "$work/planted-lib" "$work/planted" > "$work/planted.log" 2>&1; then
          echo "control: a backend import in the primary library compiled" >&2
          exit 1
        fi
        grep -q "Lockness.Koios" "$work/planted.log"
        echo "control: the planted backend import fails the build" >> "$out"
      '';
  # #528 slice 4 retired the application-boundary pair (the temporary
  # application sublibrary no longer exists); the root
  # application-separation pair replaces it.
in
{
  inherit (components) library;
  signed-tx-control = signedTxControl;
  provider-address-sealed = providerAddressSealed;
  network-data-packaged-lookup = packagedLookup;
  registry-core-without-backend = registryCoreWithoutBackend;
  apps = {
    cage-tests = cageTestsWrapped;
    lockness-provider-tests = locknessTestsWrapped;
  };
  cage-tests = unitCheck "cage-tests" cageTestsWrapped;
  bundle-offline-check = unitCheck "bundle-offline-check" bundleOfflineApp;
  lockness-provider-tests = unitCheck "lockness-provider-tests" locknessTestsWrapped;
  cage-tests-e2e = e2eTestsWrapped;
  lint = pkgs.writeShellApplication {
    name = "lint";
    # Strict runtime closure for every external tool the text execs. The
    # wrapper prepends these and then falls through to the host PATH, so a
    # missing tool passes on a dev host that happens to supply it and fails
    # on a clean CI runner — the exact-head Off-chain lint RED at e3b052e
    # (awk: command not found, then the fail-closed exclusion check
    # reporting an empty discovered extent). shell.nativeBuildInputs
    # already carries fourmolu and hlint; coreutils (sort/tr/wc), gawk,
    # gnugrep and findutils (find) close the rest, the same explicit
    # closure the component-inventory checker uses.
    runtimeInputs = shell.nativeBuildInputs ++ [
      pkgs.coreutils
      pkgs.gawk
      pkgs.gnugrep
      pkgs.findutils
    ];
    excludeShellChecks = [
      "SC2046"
      "SC2086"
    ];
    text = ''
      cd "${../. + "/"}"
      # Active Haskell source extent, discovered at run time: every
      # hs-source-dirs the Cabal package declares, plus the sealed-type probes
      # compiled outside a Cabal stanza. New Cabal components join the extent
      # without editing this app.
      # P2 (finding 024, verdict 025): the discovery step's own failure must
      # end the run here, with a discovery-specific reason. The assignment
      # carries awk's exit status, so a missing or unreadable Cabal file or a
      # broken awk program can no longer be swallowed by the trailing printf
      # of the control directory and resurface as an incidental
      # Fourmolu/HLint exclusion failure over a partial extent.
      # Empty discovery is refused directly too: a Cabal parse miss must not
      # degrade to the literal control directory.
      cabal_dirs=$(
        for cabal in singular-registry.cabal singular-ledger-provider/singular-ledger-provider.cabal lockness-ledger-provider/lockness-ledger-provider.cabal; do
          base=$(dirname "$cabal")
          awk -v base="$base" '/^[ \t]*hs-source-dirs:/ {
            sub(/^[ \t]*hs-source-dirs:[ \t]*/, "")
            for (i = 1; i <= NF; i++) print (base == "." ? $i : base "/" $i)
          }' "$cabal"
        done
      ) || { echo "lint: source discovery failed: cannot read singular-registry.cabal (awk exit $?)" >&2; exit 1; }
      [ -n "$cabal_dirs" ] || { echo "lint: source discovery found no hs-source-dirs in singular-registry.cabal" >&2; exit 1; }
      dirs=$(
        printf '%s\n' "$cabal_dirs" signed-tx-control provider-address-control
      )
      # Deduplicate nested declarations (journey contains journey/li01 and
      # friends, so every file must be listed once), then fail closed: a
      # Cabal parse miss or a renamed directory must never lint nothing
      # and exit 0.
      dirs=$(printf '%s\n' "$dirs" | sort -u)
      [ -n "$dirs" ] || { echo "lint: discovered no source directories" >&2; exit 1; }
      for d in $dirs; do
        [ -d "$d" ] || { echo "lint: declared source directory missing: $d" >&2; exit 1; }
      done
      files=$(find $dirs -name '*.hs' | sort -u)
      [ -n "$files" ] || { echo "lint: no Haskell sources in the discovered extent" >&2; exit 1; }
      # #278 terminal-attestation-permanent: Fourmolu covers the WHOLE discovered extent under the
      # house configuration — the committed fourmolu.yaml at the
      # repository root, passed explicitly so a missing configuration
      # fails loudly instead of silently falling back to Fourmolu
      # defaults. The #264 A-003 source fence (journey/verifier and
      # journey/retire-verify kept at their intake bytes) is removed by
      # #278 terminal-attestation-permanent: every discovered Haskell source is formatted and checked,
      # with no directory exclusions.
      # The GHC option only lets fourmolu parse the postpositive-qualified
      # imports of standalone control sources; sources without that
      # syntax format exactly as before (ruling A-002, configuration only).
      fourmolu --config ${../../fourmolu.yaml} --ghc-opt=-XImportQualifiedPost -m check $files
      # #278 supply-matches-leaf-state: HLint runs over the SAME discovered extent as Fourmolu,
      # with no directory exclusions: the #264 baseline hint debt in the
      # retained source trees is
      # resolved at the source. A newly added directory joins HLint
      # automatically through the Cabal manifest.
      echo "lint inventory: $(printf '%s\n' $files | wc -l) files in $(printf '%s\n' $dirs | wc -l) dirs; fourmolu and hlint over the same files, house fourmolu.yaml, no exclusions" >&2
      hlint $files
    '';
  };
}
