# Upstream's tests for the projects the carried patches touch, run on the pinned source and
# again with the patches and the harness, whose own tests run too, in one install. The second run
# has upstream's Incus tests make the harness's provider in place of upstream's. Some upstream tests cannot pass in the Nix
# sandbox (they run apt-get or expect an FHS), so the bar is the comparison: with the patches,
# nothing that passed fails or goes missing, and nothing new fails.
{
  lib,
  coreutils,
  openssl,
  python3,
  writeText,
  server,
  upstream,
  carriedPatches,
}:
let
  # The server's install, plus testkit, which upstream's vitest setup imports.
  full = server.override {
    roots = [
      "."
      "apps/api"
      "apps/worker"
      "apps/web"
      "infra/sandboxes/supervisor"
      "packages/testkit"
    ];
  };
  tarballs = writeText "rakazo-test-tarballs" (
    lib.concatMapStringsSep "\n" toString (lib.unique full.plan.dependencyTarballs)
  );
  patchedLock = writeText "pnpm-lock.yaml" (builtins.toJSON full.plan.patchedLockfile);

  compare = writeText "compare.py" ''
    import json, os, sys

    def results(path):
        report = json.load(open(path))
        out = {}
        for suite in report["testResults"]:
            file = os.path.relpath(suite["name"])
            if not suite["assertionResults"]:
                out[(file, "")] = suite["status"]
            for test in suite["assertionResults"]:
                key = (file, test["fullName"])
                # Parametrised tests can share a name: any failure counts.
                if out.get(key) != "failed":
                    out[key] = test["status"]
        return out

    base, patched = results("base.json"), results("patched.json")
    failed = lambda r: {k for k, status in r.items() if status == "failed"}
    new_failures = sorted(failed(patched) - failed(base))
    lost = sorted(k for k, status in base.items() if status == "passed" and patched.get(k) != "passed")
    added = [k for k in patched if k not in base]
    for label, r in (("upstream", base), ("patched", patched)):
        print(f"{label}: {sum(s == 'passed' for s in r.values())} passed, {len(failed(r))} failed")
    for file, name in sorted(failed(base)):
        print(f"fails without the patches too: {file}: {name}")
    print(f"tests added by the patches: {len(added)}")
    problems = [f"new failure: {f}: {n}" for f, n in new_failures]
    problems += [f"passed upstream, not with the patches: {f}: {n}" for f, n in lost]
    # Guards the comparison itself: a broken environment would make it vacuous.
    if sum(s == "passed" for s in base.values()) < 15000 or len(failed(base)) > 60:
        problems.append("too little of upstream's suite ran for the comparison to mean anything")
    if not added:
        problems.append("the patches' own tests did not run")
    if not any("/harness/" in file for file, _ in patched):
        problems.append("the harness's tests did not run")
    if problems:
        sys.exit("\n".join(problems))
  '';
in
full.overrideAttrs (old: {
  name = "rakazo-patches-vitest";
  # Applied by hand, after the run without them.
  patches = [ ];
  nativeBuildInputs = old.nativeBuildInputs ++ [
    openssl
    python3
  ];
  buildPhase = ''
    export HOME="$NIX_BUILD_TOP/home"
    mkdir -p "$HOME"
    cp ${patchedLock} pnpm-lock.yaml
    pnpm store add --silent $(cat ${tarballs})
    pnpm install --frozen-lockfile --force --ignore-scripts
    (cd packages/db && pnpm run generate)
    # Sources of the projects the server leaves out: some tests read them.
    cp -r --update=none --no-preserve=mode ${upstream}/. .
    # The programs the tests write and run: the sandbox has no /usr/bin/env.
    grep -rlZ '#!/usr/bin/env' packages/adapters/src --include='*.test.ts' --include='*.test-support.ts' |
      xargs -0 sed -i 's,#!/usr/bin/env,#!${coreutils}/bin/env,'

    run() {
      node node_modules/vitest/vitest.mjs run packages/adapters packages/db apps/api apps/worker \
        --maxWorkers="$NIX_BUILD_CORES" --reporter=dot --reporter=json --outputFile.json="$1" \
        > "$1.log" 2>&1 || true
      test -s "$1" || { cat "$1.log"; exit 1; }
    }
    run base.json
    for p in ${
      lib.concatMapStringsSep " " (patch: "${patch}") carriedPatches
    }; do patch -p1 < "$p"; done
    cp -r ${../harness} apps/api/src/harness
    support=packages/adapters/src/providers/computer/incus/incus-sandbox.test-support.ts
    sed -i \
      -e 's/return new IncusSandboxProvider(/return new NixIncusSandbox(/' \
      -e '1i import { NixIncusSandbox } from "../../../../../../apps/api/src/harness/incus.js";' $support
    grep -q 'return new NixIncusSandbox(' $support
    run patched.json
    python3 ${compare} | tee summary.txt || { grep -A30 ' FAIL ' patched.json.log | head -300; exit 1; }
  '';
  installPhase = "install -Dm644 summary.txt $out/summary.txt";
  passthru = { };
})
