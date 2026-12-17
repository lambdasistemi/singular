{ pkgs, checks }:
let
  runnable = {
    inherit (checks.apps)
      cage-tests
      koios-tests
      lockness-provider-tests
      ;
    inherit (checks)
      cage-tests-e2e
      lint
      ;
  };
in
builtins.mapAttrs (name: check: {
  type = "app";
  meta.description = check.meta.description or "Run ${name}";
  program = pkgs.lib.getExe check;
}) runnable
