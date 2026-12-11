# The dev shell for working on an upstream Rakazo checkout. It lives in a workspace beside
# the checkout (templates/workspace), so the upstream tree gets no files of ours.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (import ../lib/devenv.nix) findRoot;
  cfg = config.rakazo-nix;
  pwd = builtins.getEnv "PWD";

  # The version upstream's `packageManager` names. nixpkgs' pnpm is another one, and the
  # binary pnpm would download to switch versions does not run on NixOS.
  pnpm =
    if pkgs.stdenv.hostPlatform.system == "x86_64-linux" then
      pkgs.callPackage ../pkgs/server/pnpm.nix { }
    else
      pkgs.pnpm;

  postgres = config.services.postgres;
  role = "rakazo";
  database = "rakazo";
  # `pnpm db:migrate` creates this login from DATABASE_URL: no schema changes, and subject
  # to row-level security, as in production.
  runtimeRole = "rakazo_app";
  url = user: name: "postgres://${user}:${user}@127.0.0.1:${toString postgres.port}/${name}";

  processCompose = config.process.managers.process-compose;
in
{
  options.rakazo-nix.checkout = lib.mkOption {
    type = lib.types.str;
    default = "rakazo";
    description = ''
      The upstream checkout the `dev` process runs, relative to the workspace.
      `RAKAZO_CHECKOUT` overrides it for one `devenv up`, for a git worktree.
    '';
  };

  config = {
    # Stronger than devenv's own default ($PWD), weaker than a definition by the consumer.
    devenv.root = lib.mkIf (pwd != "") (lib.mkOverride 900 (findRoot pwd));

    packages = [
      pkgs.nodejs_24
      pnpm
      pkgs.git
    ];

    services.postgres = {
      enable = true;
      package = lib.mkDefault pkgs.postgresql_18;
      listen_addresses = lib.mkDefault "127.0.0.1";
      port = lib.mkDefault 5433;
      initialDatabases = [
        {
          name = database;
          user = role;
          pass = role;
        }
      ];
      # Branch databases (`pnpm dev`), test copies and the runtime login are all created by
      # the owner. Runs once, when the cluster is made.
      initialScript = "ALTER ROLE ${role} CREATEDB CREATEROLE;";
      settings = {
        # Upstream compares timestamp columns, which hold UTC, with CURRENT_TIMESTAMP.
        timezone = lib.mkDefault "UTC";
        # Test files run in parallel, each with its own pools.
        max_connections = lib.mkDefault 500;
      };
    };

    env = {
      DATABASE_URL = lib.mkDefault (url runtimeRole database);
      DATABASE_MIGRATION_URL = lib.mkDefault (url role database);
      # Upstream's default is ./data inside the checkout.
      DATA_DIR = lib.mkDefault "${config.devenv.state}/rakazo-data";

      # nixpkgs' engine; the one Prisma downloads does not run on NixOS.
      PRISMA_SCHEMA_ENGINE_BINARY = "${pkgs.prisma-engines}/bin/schema-engine";
      PRISMA_ENGINES_CHECKSUM_IGNORE_MISSING = "1";

      pnpm_config_manage_package_manager_versions = "false";
      pnpm_config_pm_on_fail = "warn";
    }
    // lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
      PLAYWRIGHT_BROWSERS_PATH = "${pkgs.playwright-driver.browsers}";
      PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD = "1";
      PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "true";
      ELECTRON_SKIP_BINARY_DOWNLOAD = "1";
      # The folder holding nixpkgs' `electron`, whose wrapper sets up GTK.
      ELECTRON_OVERRIDE_DIST_PATH = "${pkgs.electron}/bin";
    };

    processes.dev = {
      exec = ''
        checkout="''${RAKAZO_CHECKOUT:-${cfg.checkout}}"
        case "$checkout" in
          /*) ;;
          *) checkout="$DEVENV_ROOT/$checkout" ;;
        esac
        if [ ! -f "$checkout/package.json" ]; then
          echo "No Rakazo checkout at $checkout. Clone it first:" >&2
          echo "  git clone https://github.com/elie222/rakazo $checkout" >&2
          exit 1
        fi
        cd "$checkout"
        pnpm install --frozen-lockfile
        # Lets upstream fall back to its development secrets without a .env. Set here, not
        # in the shell, where it would also reach tests and builds.
        export NODE_ENV="''${NODE_ENV:-development}"
        exec pnpm dev
      '';
      after = [ "devenv:processes:postgres@ready" ];
    };

    scripts.rk-stop = {
      description = "Stop what `devenv up` started";
      exec = ''
        exec ${lib.getExe processCompose.package} down --use-uds \
          --unix-socket ${lib.escapeShellArg processCompose.unixSocket.path}
      '';
    };

    scripts.rk-test-db = {
      description = "Run a command (default: the integration tests) against a throwaway database";
      exec = ''
        set -euo pipefail
        export PGHOST=127.0.0.1 PGPORT=${toString postgres.port} PGUSER=${role} PGPASSWORD=${role}
        psql() { command ${lib.getExe' postgres.package "psql"} --no-psqlrc --quiet --tuples-only --no-align --set ON_ERROR_STOP=1 --dbname postgres "$@"; }
        if ! psql --command 'SELECT 1' > /dev/null; then
          echo "PostgreSQL is not running on port ${toString postgres.port}. Run 'devenv up' first." >&2
          exit 1
        fi
        db="rakazo_test_$$"
        # Upstream's test runner copies the database once per test file and leaves the
        # copies to be thrown away with its container.
        drop() {
          psql --command "SELECT datname FROM pg_database WHERE datname = '$db' OR starts_with(datname, concat('$db', '_'))" |
            while read -r name; do
              psql --command "DROP DATABASE IF EXISTS \"$name\" WITH (FORCE)"
            done
        }
        trap drop EXIT
        psql --command "CREATE DATABASE \"$db\""
        [ "$#" -gt 0 ] || set -- pnpm test:integration
        # CI_POSTGRES_URL is what upstream's test runner takes in place of a container.
        url="${url role "$db"}"
        CI_POSTGRES_URL="$url" DATABASE_URL="$url" DATABASE_MIGRATION_URL="$url" \
          REALTIME_DATABASE_URL="$url" "$@"
      '';
    };
  };
}
