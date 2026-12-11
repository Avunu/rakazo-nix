# Boots the whole native stack in a VM (Postgres, the migration, the API, the
# worker, the web UI and the supervisor) and checks that every unit starts,
# the health checks answer and `rakazo-check` passes against the live systemd.
# Then the account tools, the sandboxing's edges, the worker's health check and
# stop, and a backup. The bot computer image is a stand-in tagged with the
# locked reference, so the module's load-and-inspect step runs for real.
# tests/server-upgrade.nix covers upgrades and rollback.
{
  testers,
  dockerTools,
  busybox,
  nixosModules,
  imageLock,
}:
let
  computer = imageLock.images.computer;
  standin = dockerTools.buildImage {
    name = computer.name;
    tag = computer.tag;
    copyToRoot = busybox;
    config.Cmd = [ "sh" ];
  };
in
testers.runNixOSTest {
  name = "rakazo-native-stack";

  nodes.machine =
    { pkgs, ... }:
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
      environment.systemPackages = [ pkgs.jq ];
      services.rakazo-nix = {
        enable = true;
        images.computer = standin;
      };
    };

  testScript = ''
    import json

    ${builtins.readFile ./support/accounts.py}

    machine.wait_for_unit("postgresql.service", timeout=300)
    # The migration exits once it has run, so it stays "active" via RemainAfterExit.
    machine.wait_for_unit("rakazo-migrate.service", timeout=900)
    for unit in ["rakazo-api", "rakazo-worker", "rakazo-web", "rakazo-supervisor"]:
        machine.wait_for_unit(f"{unit}.service", timeout=900)
    machine.wait_for_unit("rakazo.target", timeout=60)

    machine.succeed("curl -fsS http://127.0.0.1:3100/health | grep -q '\"ok\":true'")
    # The web UI reaches the API through its own proxy, by the same path the users take.
    machine.succeed("curl -fsS http://127.0.0.1:5173/api/auth/ok | grep -q '\"ok\":true'")
    machine.succeed("docker image inspect ${computer.name}:${computer.tag} >/dev/null")

    # Every check that needs the live stack: units, loopback-only ports, health and images.
    machine.succeed("rakazo-check >/tmp/rakazo-check.out 2>&1 || (cat /tmp/rakazo-check.out; exit 1)")
    machine.succeed("grep -q '^ok    stack' /tmp/rakazo-check.out")

    with subtest("signups are closed, and an owner made on the host signs in"):
        machine.fail(
            "curl -fsS -H 'Origin: http://127.0.0.1:5173' -H 'Content-Type: application/json'"
            " -d '{\"email\":\"mallory@example.com\",\"password\":\"mallory-password-123\",\"name\":\"Mallory\"}'"
            " http://127.0.0.1:5173/api/auth/sign-up/email"
        )
        machine.succeed(
            "echo 'owner-password-123456' | rakazo bootstrap-owner alice@example.com"
        )
        sign_in("alice@example.com", "owner-password-123456")
        # Once an account exists, there is no first-account link any more.
        machine.fail("rakazo first-account-link")
        status = machine.succeed("rakazo admin messaging status --json")
        json.loads(status)

    with subtest("the api and worker cannot become the database owner"):
        for user in ["rakazo", "rakazo-web", "nobody"]:
            machine.fail(
                f"runuser -u {user} -- psql -w -h /run/postgresql -U rakazo -d rakazo -c 'select 1'"
            )
            machine.fail(
                f"runuser -u {user} -- psql -w -h /run/postgresql -U rakazo -d postgres -c 'select 1'"
            )
            machine.fail(
                f"runuser -u {user} -- psql -w -h 127.0.0.1 -U rakazo -d rakazo -c 'select 1'"
            )
        assert "rakazo_app" in machine.succeed(
            "runuser -u postgres -- psql -tAc \"select distinct usename from pg_stat_activity where datname = 'rakazo'\""
        )

    with subtest("units run sandboxed, as their own users"):
        for unit, user in [("api", "rakazo"), ("worker", "rakazo"), ("web", "rakazo-web")]:
            pid = machine.succeed(f"systemctl show -P MainPID rakazo-{unit}").strip()
            assert machine.succeed(f"ps -o user:32= -p {pid}").strip() == user
            assert machine.succeed(f"grep NoNewPrivs /proc/{pid}/status").split()[1] == "1"
        # The asset archive is a writable folder, not the read-only package; the web
        # server would log this if it could not write there.
        machine.fail(
            "journalctl -u rakazo-web -u rakazo-api -u rakazo-worker -u rakazo-supervisor"
            " | grep -Ei 'asset_archive_failed|EROFS|EACCES|EPERM'"
        )
        machine.succeed("test -n \"$(ls -A /var/lib/rakazo/webassets)\"")
        machine.fail("journalctl -b | grep -i 'ordering cycle'")
        machine.succeed("systemctl is-active rakazo-computer-firewall rakazo-tcp-mitigation")

    with subtest("the worker's health check runs beside the worker"):
        machine.succeed("systemctl start rakazo-worker-health.service")
        machine.fail("journalctl -u rakazo-worker-health | grep -q 'health check failed'")
        # A stopped worker writes no heartbeat. Once it is stale, the third failure in a row
        # (the timer's runs count too) restarts the worker; systemd's SIGCONT lets it exit.
        pid = machine.succeed("systemctl show -P MainPID rakazo-worker").strip()
        machine.succeed(f"kill -STOP {pid}")
        machine.sleep(100)
        for _ in range(3):
            machine.execute("systemctl start rakazo-worker-health.service")
        machine.wait_until_succeeds(
            "journalctl -u rakazo-worker-restart | grep -q 'Finished'", timeout=60
        )
        machine.wait_until_succeeds(
            f"systemctl is-active rakazo-worker && test \"$(systemctl show -P MainPID rakazo-worker)\" != {pid}",
            timeout=400,
        )

    with subtest("stopping the worker lets it exit by itself"):
        machine.succeed("systemctl stop rakazo-worker.service", timeout=120)
        result = machine.succeed(
            "systemctl show -p Result -p ExecMainCode -p ExecMainStatus rakazo-worker"
        )
        # ExecMainCode 1 is CLD_EXITED: not killed by the signal.
        assert "Result=success" in result and "ExecMainCode=1" in result, result
        assert "ExecMainStatus=0" in result, result
        machine.succeed("systemctl start rakazo-worker.service", timeout=400)

    with subtest("a backup holds the database dump and the app data"):
        machine.succeed("systemctl start rakazo-backup.service")
        machine.succeed("cd /var/backups/rakazo/2*/ && sha256sum -c SHA256SUMS")
        machine.succeed(
            "runuser -u postgres -- pg_restore --list < /var/backups/rakazo/2*/rakazo.dump | grep 'TABLE DATA public user ' >/dev/null"
        )
        machine.succeed("rakazo-check | grep -q '^ok    backups'")
  '';
}
