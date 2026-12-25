# Rakazo's server half (the api, worker, web and sandbox supervisor), built from its
# pnpm lock and run in place, with no container.
#
# One derivation does what the production Dockerfile (infra/compose/Dockerfile) does, in
# the same order: install, prisma generate, the builds, then a production-only install.
# The lock is first pruned to the projects those four run (prune-lock.py) and installed
# offline. Every tarball is a fixed-output fetch whose hash the lock already records
# (nix-devops's pnpm plan, which is pnpm2nix's lockfile.nix). The pnpm store sits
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
  # patches/*.patch, applied to the upstream source before the build.
  carriedPatches,
  # harness/: our own entry points for the api and worker. null leaves upstream's.
  harness ? ../../harness,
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

  # Upstream's `engines.node`, such as "^24.24.0 || >=26.15.1". Not only for the build: the
  # units run this Node too.
  engines = (lib.importJSON (upstream + "/package.json")).engines.node;
  minimumNode = lib.head (builtins.match "\\^([0-9.]+).*" engines);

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
      lib.cleanSourceFilter path type && !(lib.any (d: rel == d || lib.hasPrefix "${d}/" rel) dropped);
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
assert lib.assertMsg
  (
    lib.versionAtLeast nodejs.version minimumNode
    && lib.versions.major nodejs.version == lib.versions.major minimumNode
  )
  "rakazo-nix: this Rakazo needs Node ${engines}, and this nixpkgs has ${nodejs.version}. Do not make rakazo-nix's nixpkgs follow one this old.";
stdenv.mkDerivation {
  pname = "rakazo-server";
  version = upstream.shortRev or "unknown";
  inherit src;
  patches = carriedPatches;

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

    ${lib.optionalString (harness != null) ''
      # The api and worker again, through the harness, in place of upstream's bundles. It names
      # upstream's own modules and private members, so a type error here means they changed.
      cp -r ${harness} apps/api/src/harness
      # Upstream's type checker is a prebuilt program, which needs this system's loader.
      find node_modules/.pnpm/@tsrs+*/node_modules/@tsrs -type f -name tsrs -exec \
        patchelf --set-interpreter "$(<"$NIX_CC/nix-support/dynamic-linker")" \
          --set-rpath ${lib.makeLibraryPath [ stdenv.cc.cc ]} {} +
      node_modules/.bin/tsrs --noEmit -p apps/api/src/harness/tsconfig.json
      node --input-type=module -e '
        import { build } from "esbuild";
        import { serverBuildOptions } from "./scripts/build-server.mjs";
        for (const app of ["api", "worker"])
          await build(serverBuildOptions(`apps/api/src/harness/''${app}.ts`, `apps/''${app}/dist/index.js`));
      '
      for app in api worker; do
        grep -q NixIncusSandbox "apps/$app/dist/index.js" ||
          { echo "the $app bundle is without the harness" >&2; exit 1; }
      done
    ''}
    # The module runs these by name: the account tools and the worker's health check.
    for js in apps/worker/dist/health-check.js apps/api/dist/cli/{migrate-database,first-account-link,bootstrap-owner,admin}.js; do
      test -f "$js" || { echo "the build did not produce $js" >&2; exit 1; }
    done

    # The production tree starts from nothing. A prod install only unlinks the dev packages:
    # their folders stay in node_modules/.pnpm, which is most of the dev tree (Biome, Turbo,
    # TypeScript, Vitest). Prisma's client is generated into packages/db/src, not here.
    find . -name node_modules -type d -prune -exec rm -rf {} +
    pnpm install --frozen-lockfile --prod --offline --ignore-scripts
    cp ${prunedLock} pnpm-lock.yaml

    # Every package a bundle loads from node_modules/.pnpm must survive the fresh install.
    for pkg in $(grep -rhoE 'node_modules/[.]pnpm/[A-Za-z0-9@_.+=-]+' apps/api/dist apps/worker/dist apps/web/dist-server | sed 's#node_modules/[.]pnpm/##' | sort -u); do
      test -d "node_modules/.pnpm/$pkg" || { echo "a bundle loads $pkg, which the production install lacks" >&2; exit 1; }
    done

    # pnpm writes each tarball's store path into these two files, which would pull all of
    # them (585 MiB) into the closure. Nothing at runtime reads them.
    rm -f node_modules/.pnpm/lock.yaml node_modules/.pnpm-workspace-state-v1.json
    # Declarations and source maps serve editors and debuggers. The server bundles keep
    # their own maps, which the units load with --enable-source-maps.
    find node_modules/.pnpm -type f \( -name '*.d.ts' -o -name '*.d.mts' -o -name '*.d.cts' -o -name '*.map' \) -delete
    # The browser bundle's maps are read only by devtools. Upstream's image also drops docs and examples.
    find apps/web/dist -name '*.map' -delete
    rm -rf docs examples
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
    inherit
      nodejs
      pruned
      kept
      plan
      ;
  };

  meta.license = lib.licenses.asl20;
}
