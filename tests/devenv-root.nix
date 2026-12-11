# Where the dev shell puts .devenv/: the workspace, wherever below it the shell is entered.
{ lib, runCommand }:
let
  inherit (import ../lib/devenv.nix) findRoot;
  workspace = toString ../templates/workspace;
  failures = lib.runTests {
    testWorkspace = {
      expr = findRoot workspace;
      expected = workspace;
    };
    testFromCheckout = {
      expr = findRoot "${workspace}/rakazo/apps/web";
      expected = workspace;
    };
    testPure = {
      expr = findRoot "";
      expected = "";
    };
  };
in
assert lib.assertMsg (failures == [ ]) (builtins.toJSON failures);
runCommand "devenv-root" { } "touch $out"
