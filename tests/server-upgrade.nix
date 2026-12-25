# Upgrades a running server from the previous Rakazo release, then deploys a build whose
# migration commits damage and fails: the snapshot taken before it must put the database
# back, with the API and worker left down. Runs with computers.provider = "none", so also
# without Docker.
{
  testers,
  runCommand,
  server,
  nixosModules,
}:
let
  # An earlier release (v0.26.0), built by the same recipe: old enough that the way to the pin
  # has migrations in several batches.
  previous = server.override {
    upstream = builtins.fetchTree {
      type = "github";
      owner = "elie222";
      repo = "rakazo";
      rev = "7330162c68691d1fe9218af25ed8ec426d615e8d";
      narHash = "sha256-ZSVAz7WAuj/yng3H2ktuoMV5Fen61PoIHOE0foC8wB4=";
    };
    carriedPatches = [ ];
    harness = null;
  };

  # The pinned build plus a migration that commits before it fails, which no
  # transaction can undo.
  broken = runCommand "rakazo-server-broken-migration" { } ''
    cp -a ${server} $out
    migrations=$out/packages/db/prisma/migrations
    chmod u+w $migrations
    mkdir $migrations/99990101000000_broken
    cat >$migrations/99990101000000_broken/migration.sql <<'SQL'
    BEGIN;
    CREATE TABLE "rakazo_rollback_probe" (id int);
    DELETE FROM "user";
    COMMIT;
    SELECT 1/0;
    SQL
  '';
in
testers.runNixOSTest {
  name = "rakazo-server-upgrade";

  nodes.machine =
    { lib, pkgs, ... }:
    {
      imports = [
        nixosModules.server
        ./support/test-secrets.nix
      ];
      virtualisation = {
        memorySize = 6144;
        cores = 4;
        diskSize = 8192;
      };
      environment.systemPackages = [
        pkgs.jq
        pkgs.e2fsprogs
      ];
      system.switch.enable = true;
      services.rakazo.server = {
        enable = true;
        computers.provider = "none";
        package = previous;
      };
      specialisation.upgraded.configuration.services.rakazo.server.package = lib.mkForce server;
      specialisation.broken.configuration.services.rakazo.server.package = lib.mkForce broken;
      # The same, to show what the rollback undoes.
      specialisation.unprotected.configuration.services.rakazo.server = {
        package = lib.mkForce broken;
        migrate.rollbackOnFailure = false;
      };
    };

  testScript = ''
    import json

    ${builtins.readFile ./support/accounts.py}

    EMAIL = "alice@example.com"
    PASSWORD = "owner-password-123456"

    def sql(query):
        return machine.succeed(
            f"runuser -u postgres -- psql -tAX -d rakazo -c '{query}'"
        ).strip()

    def snapshots():
        return machine.succeed("ls /var/lib/rakazo/premigrate").split()

    def applied(name):
        return sql(
            f"select count(*) from _prisma_migrations where migration_name = $${name}$$"
            " and finished_at is not null"
        ) == "1"

    def wait_stack():
        for unit in ["rakazo-api", "rakazo-worker", "rakazo-web"]:
            machine.wait_for_unit(f"{unit}.service", timeout=900)

    wait_stack()
    base = machine.succeed("readlink -f /run/current-system").strip()
    machine.fail("systemctl cat docker.service")
    machine.fail("systemctl cat rakazo-supervisor.service")

    with subtest("the previous release: an owner account from the first-account link"):
        assert not applied("20270312000000_routine_computer_allow_in_chat_watch")
        link = machine.succeed("rakazo first-account-link").strip()
        origin, token = link.split("/sign-up#setup=")
        assert origin == "http://127.0.0.1:5173", link
        body = json.dumps({"email": EMAIL, "password": PASSWORD, "token": token})
        code = machine.succeed(
            "curl -sS -o /dev/null -w '%{http_code}' -H 'Origin: http://127.0.0.1:5173'"
            f" -H 'Content-Type: application/json' -d '{body}'"
            " http://127.0.0.1:5173/api/auth/first-account"
        )
        assert code == "204", code
        sign_in(EMAIL, PASSWORD)

    with subtest("a restart with nothing to migrate takes no snapshot"):
        before = snapshots()
        machine.succeed("systemctl restart rakazo-migrate.service", timeout=600)
        wait_stack()
        assert snapshots() == before, (before, snapshots())

    with subtest("upgrading migrates behind a snapshot, with the api and worker stopped"):
        before = snapshots()
        machine.succeed(f"{base}/specialisation/upgraded/bin/switch-to-configuration test >&2", timeout=900)
        wait_stack()
        assert applied("20270312000000_routine_computer_allow_in_chat_watch")
        assert len(snapshots()) == len(before) + 1, (before, snapshots())
        # In the journal's order: api and worker stopped, then the migration ran.
        lines = machine.succeed(
            "journalctl -b -o cat _PID=1"
            " | grep -E \"(Stopped|Starting|Started|Finished).*(Rakazo API|Rakazo background worker|Migrate Rakazo)\""
        ).splitlines()
        start = max(i for i, line in enumerate(lines) if "Starting Migrate" in line)
        for name in ["Rakazo API", "Rakazo background worker"]:
            stopped = max(i for i, line in enumerate(lines) if f"Stopped {name}" in line)
            assert stopped < start, lines
        sign_in(EMAIL, PASSWORD)
        users = sql("select count(*) from \"user\"")

    with subtest("a failed migration is rolled back and the services stay down"):
        before = snapshots()
        machine.fail(f"{base}/specialisation/broken/bin/switch-to-configuration test >&2", timeout=900)
        machine.succeed("systemctl is-failed rakazo-migrate.service")
        machine.fail("systemctl is-active rakazo-api.service")
        machine.fail("systemctl is-active rakazo-worker.service")
        journal = machine.succeed("journalctl -u rakazo-migrate")
        assert "MIGRATION FAILED" in journal, journal[-3000:]
        assert "rollback complete" in journal, journal[-3000:]
        assert sql("select count(*) from \"user\"") == users
        assert sql("select to_regclass($$rakazo_rollback_probe$$) is null") == "t"
        assert sql(
            "select count(*) from _prisma_migrations where migration_name like $$9999%$$"
        ) == "0"
        # The snapshot it restored is kept.
        assert len(snapshots()) == len(before) + 1, (before, snapshots())

    with subtest("going back to the good build brings everything up on the restored data"):
        machine.succeed("systemctl reset-failed")
        machine.succeed(f"{base}/specialisation/upgraded/bin/switch-to-configuration test >&2", timeout=900)
        wait_stack()
        sign_in(EMAIL, PASSWORD)
        machine.succeed("curl -fsS http://127.0.0.1:3100/health | grep -q '\"ok\":true'")

    with subtest("without a snapshot the migration does not run"):
        machine.succeed("chattr +i /var/lib/rakazo/premigrate")
        machine.fail(f"{base}/specialisation/broken/bin/switch-to-configuration test >&2", timeout=900)
        machine.succeed("chattr -i /var/lib/rakazo/premigrate")
        journal = machine.succeed("journalctl -u rakazo-migrate -n 20 --no-pager")
        assert "no safety net" in journal, journal
        assert sql("select to_regclass($$rakazo_rollback_probe$$) is null") == "t"
        machine.fail("systemctl is-active rakazo-api.service")
        machine.succeed("systemctl reset-failed")

    with subtest("without the rollback the same migration leaves its damage"):
        machine.succeed(f"{base}/specialisation/upgraded/bin/switch-to-configuration test >&2", timeout=900)
        machine.fail(f"{base}/specialisation/unprotected/bin/switch-to-configuration test >&2", timeout=900)
        assert sql("select count(*) from \"user\"") == "0"
        assert sql("select to_regclass($$rakazo_rollback_probe$$) is null") == "f"
  '';
}
