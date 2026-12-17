{
  CHaP,
  pkgs,
  testHarness ? false,
  # The interface package alone: a source tree that holds only its directory
  # and the licence, and a project file naming only it, so the build proves the
  # package needs neither the Koios backend nor the registry library.
  standalone ? false,
  ...
}:

let
  fix-libs =
    { lib, pkgs, ... }:
    {
      packages.cardano-crypto-praos.components.library.pkgconfig = lib.mkForce [ [ pkgs.libsodium-vrf ] ];
      packages.cardano-crypto-class.components.library.pkgconfig = lib.mkForce [
        [
          pkgs.libsodium-vrf
          pkgs.secp256k1
          pkgs.libblst
        ]
      ];
    };
  shell =
    { pkgs, ... }:
    {
      tools = {
        cabal = { };
        fourmolu = { };
        hlint = { };
      };
      buildInputs = [
        pkgs.aiken
        pkgs.just
        pkgs.lean4
        # D-009: cabal's solver consults the pkg-config database inside this
        # shell. cardano-lmdb 0.4.0.3 needs pkg-config lmdb >=0.9 && <0.10;
        # without it the solver rejects 0.4.0.3, and GHC 9.12's base excludes
        # every older version, so solving fails before the node can start.
        pkgs.lmdb
        # D-009 (second addition, e2e-run-2.log): with lmdb visible the solver
        # advanced into ouroboros-consensus 1.0.0.0 → blockio → blockio-uring,
        # which needs pkg-config liburing >=2.0; absent, all three
        # blockio-uring versions were rejected and solving failed again.
        pkgs.liburing
        pkgs.pkg-config
      ];
    };

  standaloneProject =
    pkgs.lib.replaceStrings
      [
        "packages:\n  .\n  singular-ledger-provider\n  koios-ledger-provider\n  lockness-ledger-provider\n"
      ]
      [ "packages:\n  singular-ledger-provider\n" ]
      (builtins.readFile ../cabal.project);

  project = pkgs.haskell-nix.cabalProject' (
    { pkgs, ... }:
    {
      name = if standalone then "singular-ledger-provider-standalone" else "singular-registry";
      src =
        if standalone then
          pkgs.lib.fileset.toSource {
            root = ./..;
            fileset = pkgs.lib.fileset.unions [
              ../singular-ledger-provider
              ../LICENSE
            ];
          }
        else
          ./..;
      compiler-nix-name = "ghc9123";
      shell = shell { inherit pkgs; };
      inputMap = {
        "https://chap.intersectmbo.org/" = CHaP;
      };
    }
    // (
      if standalone then
        {
          cabalProject = standaloneProject;
          modules = [ fix-libs ];
        }
      else
        {
          # One explicit flag controls the whole registry package in this
          # project, including every executable's registry-cli dependency.
          cabalProjectLocal = ''
            package singular-registry
              flags: ${if testHarness then "+" else "-"}test-harness
          '';
          modules = [
            fix-libs
            { packages.singular-registry.flags.test-harness = testHarness; }
          ];
        }
    )
  );

in
{
  devShells.default = project.shell;
  inherit project;
}
