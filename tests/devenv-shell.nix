# templates/workspace as a consumer gets it: its flake evaluates, its shell builds, and
# what the shell starts works. Everything but the upstream checkout, which needs a network.
{
  lib,
  nixpkgs,
  rakazoNix,
  system,
  upstream,
}:
let
  inherit (rakazoNix) self;
  # The sandbox's build directory. A pure evaluation has no $PWD to find the workspace by.
  root = "/build/workspace";

  # The flake under test, with the two things only a check needs.
  rakazo-nix = self // {
    lib = self.lib // {
      mkFlake =
        args: module:
        self.lib.mkFlake args {
          imports = [ module ];
          perSystem = _: {
            devenv.shells.default = {
              devenv.root = lib.mkForce root;
              # There is no terminal for process-compose to draw on.
              process.managers.process-compose.tui.enable = false;
            };
          };
        };
    };
  };
  inputs = {
    inherit nixpkgs rakazo-nix;
    self = {
      outPath = ../templates/workspace;
      inherit inputs;
    };
  };
  advertised = self.templates.workspace;
  outputs = (import ../templates/workspace/flake.nix).outputs inputs;
  shell = outputs.devShells.${system}.default;

  packageManager = (lib.importJSON (upstream + "/package.json")).packageManager;
in
assert lib.assertMsg (
  advertised.description == (import ../templates/workspace/flake.nix).description
) "templates.workspace does not describe itself";
shell.overrideAttrs {
  name = "devenv-shell";
  buildCommand = ''
    # The shell's own setup drops these.
    top="$NIX_BUILD_TOP"
    result="$out"
    fail() { echo "FAIL: $*" >&2; cat "$top/up.log" >&2 || true; exit 1; }
    export HOME="$top/home"
    mkdir -p "$HOME" ${root}
    cp -r ${../templates/workspace}/. ${root}/
    chmod -R u+w ${root}
    cd ${root}
    set +u
    eval "$shellHook"

    echo "tools"
    [[ "$(node --version)" == v24.* ]] || fail "node $(node --version)"
    [ "pnpm@$(pnpm --version)" = ${lib.escapeShellArg packageManager} ] || fail "pnpm $(pnpm --version)"
    "$PRISMA_SCHEMA_ENGINE_BINARY" --version
    "$ELECTRON_OVERRIDE_DIST_PATH/electron" --version
    ls "$PLAYWRIGHT_BROWSERS_PATH" | grep -q chromium || fail "no chromium for Playwright"
    [ "$DEVENV_ROOT" = ${root} ] || fail "root is $DEVENV_ROOT"
    [[ "$DATA_DIR" == ${root}/.devenv/* ]] || fail "DATA_DIR is $DATA_DIR"
    [ ! -e .pre-commit-config.yaml ] || fail "the shell installed git hooks"
    # What keeps the upstream checkout and its worktrees out of the workspace's repository.
    grep -qx '/rakazo/' .gitignore && grep -qx '/worktrees/' .gitignore || fail ".gitignore"

    echo "devenv up, with no checkout yet"
    devenv-flake-up > "$top/up.log" 2>&1 &
    up=$!
    for _ in $(seq 120); do pg_isready --quiet && break; sleep 1; done
    pg_isready || fail "PostgreSQL did not come up"
    for _ in $(seq 60); do grep -q "No Rakazo checkout at ${root}/rakazo" "$top/up.log" && break; sleep 1; done
    grep -q "No Rakazo checkout at ${root}/rakazo" "$top/up.log" || fail "dev does not say what is missing"

    echo "roles and databases"
    owner="$(psql "$DATABASE_MIGRATION_URL" -Atc "SELECT current_user, rolsuper, rolcreatedb, rolcreaterole FROM pg_roles WHERE rolname = current_user")"
    [ "$owner" = "rakazo|f|t|t" ] || fail "owner role is $owner"
    [ "$(psql "$DATABASE_MIGRATION_URL" -Atc "SHOW server_version_num" | cut -c1-2)" = 18 ] || fail "not PostgreSQL 18"
    [[ "$DATABASE_URL" == postgres://rakazo_app:*/rakazo ]] || fail "DATABASE_URL is $DATABASE_URL"

    echo "rk-test-db"
    databases() { psql "$DATABASE_MIGRATION_URL" -Atc "SELECT datname FROM pg_database WHERE datname LIKE 'rakazo%' ORDER BY 1" | tr '\n' ' '; }
    rk-test-db bash -ec '
      test "$CI_POSTGRES_URL" = "$DATABASE_MIGRATION_URL"
      case "$DATABASE_URL" in */rakazo_test_*) ;; *) exit 1 ;; esac
      db=''${DATABASE_URL##*/}
      # A copy per test file, as upstream'"'"'s tests make.
      psql "$DATABASE_URL" -Atc "CREATE DATABASE ''${db}_copy TEMPLATE template0" > /dev/null
    ' || fail "rk-test-db did not hand its database to the command"
    [ "$(databases)" = "rakazo " ] || fail "rk-test-db left $(databases)"
    if rk-test-db false; then fail "rk-test-db hid the command's failure"; fi

    echo "rk-stop"
    rk-stop
    for _ in $(seq 60); do kill -0 "$up" 2> /dev/null || break; sleep 1; done
    ! kill -0 "$up" 2> /dev/null || fail "devenv up is still running"
    ! pg_isready --quiet || fail "PostgreSQL is still running"

    touch "$result"
  '';
}
