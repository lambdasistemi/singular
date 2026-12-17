# Issue #264 (epic answer A-005): the classified component inventory.
#
# Every Cabal component the package declares is classified here against the
# live required workflow commands and the shipped registry commands:
#
#   built-here       the carrier builds it (required-workflow consumers,
#                    shipped registry commands, the library, the tests)
#   covered-elsewhere
#                    another required CI job builds it (none today)
#   unverified       declared and exported but not buildable here; the row
#                    names the owning issue and the reason
#
# `component-build` in flake.nix builds exactly the built-here rows; its
# inventory gate (below) re-derives the declared set from the Cabal file at
# build time and fails the carrier on an unclassified new component, a stale
# row naming no declared component, a missing issue/reason, or an empty set.
# A green carrier therefore covers exactly the classified members — never the
# whole package.
{
  pkgs,
  components,
  ledgerComponents,
  koiosComponents,
  locknessComponents,
}:
let
  inherit (pkgs) lib;

  # Retained commands, shared libraries and test suites are built here.
  # Every declared component must still have exactly one classification.
  builtHere = {
    library = [ "singular-registry" ];
    exes = [
      "local-services-record"
      "devnet"
      # #299: the packaged `singular registry` commands the release
      # archive documents and the demo1-cli-check CI step runs.
      "singular"
      # The wallet page of the documentation, from the mounted tree.
      "wallet-docs"
    ];
    tests = [
      "cage-tests"
      "e2e-tests"
      # #326: the backend contract suite; registry.yml job `contract` runs
      # nix run .#contract-tests and nix run .#contract-external.
      "contract-tests"
      # #828: the built devnet launcher run as a process; it starts no chain
      # for a help flag or an argument no reader reads. It runs under the
      # launcher process cap (MemoryMax, RuntimeMaxSec), never in a check
      # that may start a node.
      "devnet-argument-tests"
    ];
    # #389: the Koios backend and the ledger-provider interface are packages of
    # their own (rows below). Shipping composition links the koios-http
    # boundary library; the old process-global node/indexer runtime is deleted.
    sublibs = [
      "koios-http"
      # #528 slice 4: the application lives in its own tree; the entry
      # commands moved there and this library names no application.
      "registry-cli"
    ];
  };

  # The interface package and the backend package carry their own rows; every
  # declared component of every package must still have exactly one row, and
  # component names are unique across the three packages.
  ledgerBuiltHere = {
    library = [ "singular-ledger-provider" ];
    exes = [ ];
    # The shipped network data is found through the built package.
    tests = [ "packaged-lookup" ];
    sublibs = [ ];
  };
  koiosBuiltHere = {
    library = [ "koios-ledger-provider" ];
    # #389: the read-only Koios probe and fixture recorder.
    exes = [ "singular-koios" ];
    # The backend's own suite, run by its own app and check.
    tests = [ "koios-tests" ];
    # The loopback server and scripted transport the registry's command specs
    # and the application link.
    sublibs = [ "test-support" ];
  };
  locknessBuiltHere = {
    library = [ "lockness-ledger-provider" ];
    exes = [ ];
    # The adapter's suite over recorded answers, run by its own app and
    # check.
    tests = [ "lockness-provider-tests" ];
    sublibs = [ ];
  };
  packages = [
    {
      inherit components;
      set = builtHere;
    }
    {
      components = ledgerComponents;
      set = ledgerBuiltHere;
    }
    {
      components = koiosComponents;
      set = koiosBuiltHere;
    }
    {
      components = locknessComponents;
      set = locknessBuiltHere;
    }
  ];

  # Each entry carries its own kind and names the job and its verbatim
  # command: a covered-elsewhere component is by definition not in builtHere,
  # so it cannot borrow builtHere's kind lookup.
  coveredElsewhere = [ ];

  unverified = [ ];

  kindOf =
    set: name:
    if lib.elem name set.library then
      "library"
    else if lib.elem name set.exes then
      "exe"
    else if lib.elem name set.tests then
      "test"
    else if lib.elem name set.sublibs then
      "sublib"
    else
      throw "component-inventory: unknown kind for ${name}";

  rows =
    lib.concatMap (
      p:
      map (name: {
        class = "built-here";
        kind = kindOf p.set name;
        inherit name;
        detail = "";
      }) (p.set.library ++ p.set.exes ++ p.set.tests ++ p.set.sublibs)
    ) packages
    ++ map (row: {
      class = "covered-elsewhere";
      inherit (row) kind name;
      detail = "${row.job} :: ${row.command}";
    }) coveredElsewhere
    ++ map (row: {
      class = "unverified";
      inherit (row) kind name;
      detail = "${row.issue} ${row.reason}";
    }) unverified;

  renderRow =
    row:
    lib.concatStringsSep "\t" (
      [
        row.class
        row.kind
        row.name
      ]
      ++ lib.optional (row.detail != "") row.detail
    );

  manifest = pkgs.writeText "component-build-manifest" (
    lib.concatStringsSep "\n" (map renderRow rows) + "\n"
  );

  # The executable inventory gate. Quantified: the declared set is awk-extracted
  # from the Cabal file itself, so a newly declared component is caught without
  # anyone editing this file; the guard set (every declared component classified,
  # every row naming a declared component, unverified rows carrying issue and
  # reason, non-empty declared/built-here sets) is asserted at carrier build
  # time, not by inspection.
  checker = pkgs.writeShellApplication {
    name = "component-inventory-check";
    runtimeInputs = with pkgs; [
      coreutils
      gawk
      gnugrep
      diffutils
    ];
    text = ''
      usage() { echo "usage: component-inventory-check <manifest> <package.cabal>..." >&2; exit 2; }
      [ "$#" -ge 2 ] || usage
      manifestFile="$1"; shift
      cabalFiles=("$@")

      # Declared components, straight from the Cabal authority: EVERY
      # column-0 line is examined. Top-level package fields (name:, version:,
      # …) are skipped by their colon; component stanza kinds (case-#
      # insensitive) map to classification kinds — an unnamed `library` is
      # the package library, a named `library` or `sublibrary` is a sublib,
      # plus executable, test-suite, benchmark and foreign-library — and a
      # non-component stanza (common, flag, source-repository, custom-setup,
      # if, else) is skipped. Anything else fails the gate: a stanza kind
      # this parser does not know can never silently join no class.
      declared=$(for cabalFile in "''${cabalFiles[@]}"; do awk '
        /^[ \t]/ || /^$/ || /^--/ { next }
        /^name:/ { package = $2; next }
        /^[a-zA-Z0-9-]+:/ { next }
        {
          keyword = tolower($1)
          if (keyword == "library") {
            if (NF == 1) print "library\t" package
            else { sub(/^[^ \t]+[ \t]+/, ""); print "sublib\t" $1 }
          } else if (keyword == "sublibrary" || keyword == "executable" ||
                     keyword == "test-suite" || keyword == "benchmark" ||
                     keyword == "foreign-library") {
            if (keyword == "sublibrary") kind = "sublib"
            else if (keyword == "executable") kind = "exe"
            else if (keyword == "test-suite") kind = "test"
            else if (keyword == "benchmark") kind = "benchmark"
            else kind = "foreign-lib"
            sub(/^[^ \t]+[ \t]+/, "")
            print kind "\t" $1
          } else if (keyword == "common" || keyword == "flag" ||
                     keyword == "source-repository" || keyword == "custom-setup" ||
                     keyword == "if" || keyword == "else") {
            next
          } else {
            print "UNRECOGNIZED-STANZA\t" $0
          }
        }
      ' "$cabalFile"; done | sort)
      if printf '%s\n' "$declared" | grep -q "^UNRECOGNIZED-STANZA"; then
        echo "component-inventory: unrecognized column-0 stanza header(s) in the cabal files — extend the recognition set or classify them:" >&2
        printf '%s\n' "$declared" | grep "^UNRECOGNIZED-STANZA" >&2
        exit 1
      fi
      [ -n "$declared" ] || { echo "component-inventory: no components declared in the cabal files — refusing an empty derivation" >&2; exit 1; }
      declaredCount=$(printf '%s\n' "$declared" | wc -l)

      [ -s "$manifestFile" ] || { echo "component-inventory: classification manifest is empty — refusing an empty derivation" >&2; exit 1; }
      classified=$(cut -f2-3 "$manifestFile" | sort)
      classifiedCount=$(printf '%s\n' "$classified" | wc -l)

      # Fail closed both ways: a newly declared component with no row, and a
      # row naming nothing declared.
      unclassified=$(comm -23 <(printf '%s\n' "$declared") <(printf '%s\n' "$classified"))
      [ -z "$unclassified" ] || { echo "component-inventory: declared component(s) without a classification row — classify or remove them:" >&2; printf '%s\n' "$unclassified" >&2; exit 1; }
      stale=$(comm -13 <(printf '%s\n' "$declared") <(printf '%s\n' "$classified"))
      [ -z "$stale" ] || { echo "component-inventory: classification row(s) naming no declared component:" >&2; printf '%s\n' "$stale" >&2; exit 1; }

      # The carrier must build a non-empty supported set, and every unverified
      # row must name its issue and reason.
      builtHereRows=$(awk -F'\t' '$1 == "built-here" { print $2 "\t" $3 }' "$manifestFile")
      [ -n "$builtHereRows" ] || { echo "component-inventory: no built-here member — refusing an empty derivation" >&2; exit 1; }
      badRows=$(awk -F'\t' '$1 == "unverified" && ($4 == "" || $4 !~ /#/) { print $2 "\t" $3 }' "$manifestFile")
      [ -z "$badRows" ] || { echo "component-inventory: unverified row(s) missing an issue/reason:" >&2; printf '%s\n' "$badRows" >&2; exit 1; }
      unknownClass=$(cut -f1 "$manifestFile" | grep -vxE 'built-here|covered-elsewhere|unverified' || true)
      [ -z "$unknownClass" ] || { echo "component-inventory: unknown classification class(es): $unknownClass" >&2; exit 1; }
      unknownKind=$(cut -f2 "$manifestFile" | grep -vxE 'library|sublib|exe|test|benchmark|foreign-lib' || true)
      [ -z "$unknownKind" ] || { echo "component-inventory: unknown component kind(s) in classification rows: $unknownKind" >&2; exit 1; }

      builtCount=$(printf '%s\n' "$builtHereRows" | wc -l)
      echo "component-inventory: $declaredCount declared, $builtCount built here, $((classifiedCount - builtCount)) not built by this carrier (unverified rows carry issue+reason)"
    '';
  };

  # Runs the gate against the Cabal file and the rendered manifest as part of
  # the component-build closure: a failure here fails `nix build
  # .#component-build` itself. The manifest ships in the carrier output so
  # the published classification travels with the artifact.
  inventoryGate = pkgs.runCommand "component-inventory-gate" { } ''
    ${lib.getExe checker} ${manifest} ${../singular-registry.cabal} ${../singular-ledger-provider/singular-ledger-provider.cabal} ${../koios-ledger-provider/koios-ledger-provider.cabal} ${../lockness-ledger-provider/lockness-ledger-provider.cabal}
    mkdir -p "$out/share"
    install -m 0444 ${manifest} "$out/share/component-build-manifest"
  '';

  memberPaths = lib.concatMap (
    p:
    [ p.components.library ]
    ++ map (name: p.components.exes.${name}) p.set.exes
    ++ map (name: p.components.tests.${name}) p.set.tests
    ++ map (name: p.components.sublibs.${name}) p.set.sublibs
  ) packages;
in
{
  inherit memberPaths manifest inventoryGate;
}
