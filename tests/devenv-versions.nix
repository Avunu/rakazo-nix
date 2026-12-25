# The tools the dev shell takes from nixpkgs fit the pinned upstream source.
#
# Playwright only warns. Its browsers fit one release, nixpkgs has one release, and upstream
# moves on its own days, so holding them equal would hold back the server for a tool that only
# upstream's browser tests use.
{
  lib,
  pkgs,
  runCommand,
  upstream,
}:
let
  lines = lib.splitString "\n" (builtins.readFile (upstream + "/pnpm-lock.yaml"));
  # The versions the lock resolves a package to: its `  name@version:` keys.
  locked =
    name:
    lib.unique (
      lib.concatMap (
        line:
        let
          found = builtins.match "  '?${name}@([0-9][^:'(]*)'?:.*" line;
        in
        lib.optionals (found != null) found
      ) lines
    );
  manifest = lib.importJSON (upstream + "/package.json");
  pnpm = pkgs.callPackage ../pkgs/server/pnpm.nix { };

  # Browsers are tied to one Playwright release.
  playwright = locked "playwright-core";
  node = lib.head (builtins.match "\\^([0-9.]+).*" manifest.engines.node);
in
assert lib.assertMsg (
  manifest.packageManager == "pnpm@${pnpm.version}"
) "upstream names ${manifest.packageManager}; pkgs/server/pnpm.nix is ${pnpm.version}";
assert lib.assertMsg (
  lib.versionAtLeast pkgs.nodejs_24.version node && lib.versions.major node == "24"
) "upstream wants Node ${manifest.engines.node}; the shell has ${pkgs.nodejs_24.version}";
lib.warnIf (playwright != [ pkgs.playwright-driver.version ])
  "upstream locks Playwright ${toString playwright}; the dev shell has browsers for ${pkgs.playwright-driver.version}, so upstream's browser tests will not find them"
  (runCommand "devenv-versions" { } "touch $out")
