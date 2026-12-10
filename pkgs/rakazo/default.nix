# Rakazo's server half (the api, worker, web and sandbox supervisor), built from its
# pnpm lock and run in place, with no container.
#
# One derivation does what the production Dockerfile (infra/compose/Dockerfile) does, in
# the same order: install, prisma generate, the builds, then a production-only install.
# The lock is first pruned to the projects those four run (prune-lock.py) and installed
# offline. Every tarball is a fixed-output fetch whose hash the lock already records
# (python-devops-nix's pnpm plan, which is pnpm2nix's lockfile.nix). The pnpm store sits
# in the build directory beside node_modules, so each package is stored once.
#
# Bundles keep the relative path from each file to its dependencies, so node_modules must
# be a real directory inside the tree, not a link into the store. The tree runs where it
# was built.
{
  lib,
  pkgs,
  nodeLib,
  pnpm2nix,
  upstream,
  roots ? [
    "."
    "apps/api"
    "apps/worker"
    "apps/web"
    "infra/sandboxes/supervisor"
  ],
}:

let
  inherit (pkgs) stdenv;
  nodejs = pkgs.nodejs_24;
  pnpm = pkgs.callPackage ./pnpm.nix { };

  lockFile = upstream + "/pnpm-lock.yaml";

  pruned = stdenv.mkDerivation {
    name = "rakazo-server-lock";
    dontUnpack = true;
    dontInstall = true;
    nativeBuildInputs = [ (pkgs.python3.withPackages (ps: [ ps.pyyaml ])) ];
    buildPhase = ''
      runHook preBuild
      python3 ${./prune-lock.py} ${lockFile} $out ${lib.escapeShellArgs roots}
      runHook postBuild
    '';
  };
  prunedLock = "${pruned}/pnpm-lock.yaml";
  kept = lib.importJSON "${pruned}/importers.json";

  # Projects the lock lists that the server does not run. Their folders are left out.
  dropped = lib.subtractLists kept (nodeLib.pnpmLock.importers lockFile);

  plan = nodeLib.pnpmLock.plan {
    inherit pkgs pnpm2nix;
    lockFile = prunedLock;
    registry = nodeLib.pnpmLock.registryOf upstream;
  };
  tarballs = pkgs.writeText "rakazo-server-tarballs" (
    lib.concatMapStringsSep "\n" toString (lib.unique plan.dependencyTarballs)
  );
  patchedLock = pkgs.writeText "pnpm-lock.yaml" (builtins.toJSON plan.patchedLockfile);

  src = lib.cleanSourceWith {
    name = "rakazo-server-src";
    src = upstream;
    filter =
      path: type:
      let
        rel = lib.removePrefix "${toString upstream}/" (toString path);
      in
      lib.cleanSourceFilter path type
      && !(lib.any (d: rel == d || lib.hasPrefix "${d}/" rel) dropped);
  };

  # What every pnpm run in the build gets. The version switch is off: pnpm would
  # download the version package.json names, which a sandbox cannot do. The check
  # before a run is off: it would reinstall. trust-lockfile skips pnpm's supply-chain
  # check, which reads the registry; the lock's integrity hashes already pin each
  # tarball, and the fetches above are fixed-output derivations.
  sandboxEnv = {
    # Prisma's CLI downloads its schema engine on first use; the sandbox has no network,
    # so it uses nixpkgs' copy (the same engine the migrations run with).
    PRISMA_SCHEMA_ENGINE_BINARY = "${pkgs.prisma-engines}/bin/schema-engine";
    PRISMA_ENGINES_CHECKSUM_IGNORE_MISSING = "1";
    pnpm_config_manage_package_manager_versions = "false";
    pnpm_config_pm_on_fail = "ignore";
    pnpm_config_verify_deps_before_run = "false";
    pnpm_config_trust_lockfile = "true";
    pnpm_config_update_notifier = "false";
    npm_config_update_notifier = "false";
    npm_config_fund = "false";
    npm_config_audit = "false";
  };
in
stdenv.mkDerivation {
  pname = "rakazo-server";
  version = upstream.shortRev or "unknown";
  inherit src;

  nativeBuildInputs = [
    nodejs
    pnpm
  ];
  env = sandboxEnv;
  dontConfigure = true;
  # The bundles and the .bin links run on this system's node, not through a shebang
  # rewrite of every file in node_modules.
  dontFixup = true;

  buildPhase = ''
    runHook preBuild
    export HOME="$NIX_BUILD_TOP/home"
    mkdir -p "$HOME"

    cp ${patchedLock} pnpm-lock.yaml
    pnpm store add --silent $(cat ${tarballs})
    pnpm install --frozen-lockfile --force --ignore-scripts

    (cd packages/db && pnpm run generate)
    (cd apps/api && pnpm run build)
    (cd apps/worker && pnpm run build)
    (cd apps/web && RAKAZO_ALLOW_DEV_SECRETS=1 pnpm run build)
    # The web server (no Vite at runtime), as the server bundle builds it.
    node --input-type=module -e '
      import { build } from "esbuild";
      import { serverBuildOptions } from "./scripts/build-server.mjs";
      await build(serverBuildOptions("apps/web/server/standalone-server.ts", "apps/web/dist-server/index.js"));
    '

    pnpm install --frozen-lockfile --prod --offline --ignore-scripts
    cp ${prunedLock} pnpm-lock.yaml
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp -R . $out/
    # The web server archives recent builds' assets here. The store is read-only, so
    # the module binds a writable folder over this empty directory.
    mkdir -p $out/apps/web/asset-archive
    runHook postInstall
  '';

  passthru = {
    inherit pruned kept plan;
  };
}
