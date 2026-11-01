# Boots the whole container stack on a VM with tiny stand-in images, so the
# behaviour an operator sees — a target that comes up, secrets read only
# from secretsFile, volumes and networks that hold their shape, images only
# ever loaded from the store — is tested without the multi-GB real images.
# The VM has no registry access, so every start here also proves that
# `pull = "never"` holds: nothing can come from a registry.
{
  lib,
  pkgs,
  testers,
  dockerTools,
  busybox,
  rakazoModule,
  imageLock ? builtins.fromJSON (builtins.readFile ../image-lock.json),
}:
let
  # A docroot whose /health file answers 200, and an index for the web probe.
  webroot = pkgs.runCommand "rakazo-standin-webroot" { } ''
    mkdir -p $out/srv
    echo ok > $out/srv/health
    echo ok > $out/srv/index.html
  '';

  # Stands in for the real `node`. Health checks call it as
  # `node -e "fetch('<url>')..."`: fish out the URL and fetch it with wget,
  # whose non-zero exit on a non-200 matches the script's process.exit(1).
  # api and worker start as `node … dist/index.js` in their own working
  # directory, and the worker's health check runs `dist/health-check.js`.
  fakeNode = pkgs.writeShellScriptBin "node" ''
    case " $* " in
      *" -e "*)
        url=$(printf '%s\n' "$@" | sed -n "s/.*'\\(http[^']*\\)'.*/\\1/p" | head -n 1)
        [ -n "$url" ] || { echo "node stand-in: no URL in the arguments" >&2; exit 1; }
        exec ${busybox}/bin/wget -q -O /dev/null "$url"
        ;;
      *" dist/health-check.js "*) exit 0 ;;
      *" dist/index.js "*) ;;
      *) echo "node stand-in: unexpected arguments: $*" >&2; exit 1 ;;
    esac
    # Like the real app: without the app's own database login it exits, and
    # the unit fails. The owner login is migrate's alone.
    case ''${DATABASE_URL:-} in
      postgres://rakazo_app:?*@postgres:5432/rakazo) ;;
      *) echo "$PWD stand-in: DATABASE_URL is not the rakazo_app login" >&2; exit 1 ;;
    esac
    [ -z "''${DATABASE_MIGRATION_URL:-}" ] || { echo "$PWD stand-in: got the owner login" >&2; exit 1; }
    ${busybox}/bin/nslookup postgres >/dev/null 2>&1 || {
      echo "$PWD stand-in: cannot resolve postgres" >&2
      exit 1
    }
    case $PWD in
      /app/apps/api) exec ${busybox}/bin/httpd -f -p 3100 -h ${webroot}/srv ;;
      /app/apps/worker) exec ${busybox}/bin/sh -c "while :; do sleep 3600; done" ;;
      *) echo "node stand-in: dist/index.js in unknown directory $PWD" >&2; exit 1 ;;
    esac
  '';

  # web starts as `node_modules/.bin/vite preview … --port 5173` in
  # /app/apps/web.
  fakeVite = pkgs.runCommand "standin-vite" { } ''
    mkdir -p $out/app/apps/web/node_modules/.bin
    cat > $out/app/apps/web/node_modules/.bin/vite <<'EOF'
    #!/bin/sh
    port=5173; prev=""
    for a in "$@"; do [ "$prev" = --port ] && port=$a; prev=$a; done
    exec httpd -f -p "$port" -h ${webroot}/srv
    EOF
    chmod +x $out/app/apps/web/node_modules/.bin/vite
  '';

  # The supervisor starts as `pnpm --filter @rakazo/sandbox-supervisor start`
  # and migrate as `pnpm db:deploy` in /app/apps/api.
  fakePnpm = pkgs.writeShellScriptBin "pnpm" ''
    case "$*" in
      "--filter @rakazo/sandbox-supervisor start")
        exec ${busybox}/bin/httpd -f -p 7091 -h ${webroot}/srv
        ;;
      "db:deploy")
        [ "$PWD" = /app/apps/api ] || { echo "migrate stand-in: run in $PWD" >&2; exit 1; }
        case ''${DATABASE_MIGRATION_URL:-} in
          postgres://rakazo:?*@postgres:5432/rakazo) ;;
          *) echo "migrate stand-in: no owner login" >&2; exit 1 ;;
        esac
        case ''${DATABASE_URL:-} in
          postgres://rakazo_app:?*@postgres:5432/rakazo) ;;
          *) echo "migrate stand-in: no rakazo_app login to create" >&2; exit 1 ;;
        esac
        ${busybox}/bin/nslookup postgres >/dev/null 2>&1 || { echo "migrate stand-in: cannot resolve postgres" >&2; exit 1; }
        if [ -e /fail-migration ]; then
          echo "migrate stand-in: migration failed" >&2
          exit 1
        fi
        echo "migrate stand-in: applied"
        ;;
      *) echo "pnpm stand-in: unexpected arguments: $*" >&2; exit 1 ;;
    esac
  '';

  fakeBash = pkgs.writeShellScriptBin "bash" ''
    case ''${1:-} in
      -lc) exec ${busybox}/bin/sh -c "$2" ;;
      *) echo "bash stand-in: only -lc is used" >&2; exit 1 ;;
    esac
  '';

  fakePgIsready = pkgs.writeShellScriptBin "pg_isready" ''
    # Pretend Postgres accepts connections; the real health check is in the
    # manifest and this stand-in only has to answer it.
    exit 0
  '';

  # Takes a few seconds to accept its first health check, so the api stand-in
  # can prove it starts only after postgres is healthy.
  slowPgIsready = pkgs.writeShellScriptBin "pg_isready" ''
    stamp=/tmp/first-check
    if [ ! -e "$stamp" ]; then
      date +%s > "$stamp"
      exit 1
    fi
    [ $(( $(date +%s) - $(cat "$stamp") )) -ge 8 ] || exit 1
    exit 0
  '';

  # The backup runs pg_dump and pg_restore --list inside the postgres
  # container; these answer like the real tools without a database.
  fakePgDump = pkgs.writeShellScriptBin "pg_dump" "echo PGDMP-standin";
  fakePgRestore = pkgs.writeShellScriptBin "pg_restore" "head -c 6 | grep -q PGDMP-";

  # Never becomes healthy: its unit must fail within startTimeout.
  brokenPgIsready = pkgs.writeShellScriptBin "pg_isready" "exit 1";

  sleepCmd = [
    "sh"
    "-c"
    "while :; do sleep 3600; done"
  ];

  # The stand-ins keep the real images' names and tags, so `docker load`
  # yields exactly the image reference the containers ask for.
  standin =
    key: copyToRoot: cmd:
    dockerTools.buildImage {
      name = imageLock.images.${key}.name;
      tag = imageLock.images.${key}.tag;
      copyToRoot = copyToRoot;
      # The minimal root has no /tmp; slowPgIsready needs a writable path to
      # remember its first check.
      extraCommands = "mkdir -m 1777 -p tmp";
      config.Cmd = cmd;
    };

  commonRoot = [
    busybox
    fakeNode
    fakePnpm
    fakeBash
    fakeVite
    webroot
  ];

  # The same app stand-in, but its migration fails.
  failMarker = pkgs.runCommand "standin-fail-migration" { } "mkdir $out; touch $out/fail-migration";

  # Docker refuses to start a container with `-u root` when the image has no
  # /etc/passwd to resolve the name, so the stand-in carries one entry.
  rootPasswd = pkgs.runCommand "standin-passwd" { } ''
    mkdir -p $out/etc
    printf 'root:x:0:0:root:/root:/bin/sh\n' > $out/etc/passwd
  '';
in
testers.runNixOSTest {
  name = "rakazo-stack";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        rakazoModule
        ./test-secrets.nix
      ];
      services.rakazo = {
        enable = true;
        images = {
          app = standin "app" (commonRoot ++ [ rootPasswd ]) sleepCmd;
          computer = standin "computer" commonRoot sleepCmd;
          postgres = standin "postgres" (commonRoot ++ [ slowPgIsready fakePgDump fakePgRestore ]) sleepCmd;
        };
      };
      # Only the api and worker containers read extraSettings, so switching to
      # this specialisation restarts exactly those two.
      specialisation."app-setting" = {
        inheritParentConfig = true;
        configuration.services.rakazo.extraSettings.SANDBOX_IDLE_MS = "300000";
      };
      # An app image whose migration fails: api must not start on it.
      specialisation."bad-migration" = {
        inheritParentConfig = true;
        configuration.services.rakazo.images.app = lib.mkForce (
          standin "app" (commonRoot ++ [ rootPasswd failMarker ]) sleepCmd
        );
      };
      virtualisation.memorySize = 2048;
    };

  # A second VM whose postgres never becomes healthy: its unit must fail
  # within startTimeout and the target must not report active.
  nodes.sick =
    { lib, ... }:
    {
      imports = [
        rakazoModule
        ./test-secrets.nix
      ];
      services.rakazo = {
        enable = true;
        startTimeout = 20;
        images = {
          app = standin "app" (commonRoot ++ [ rootPasswd ]) sleepCmd;
          computer = standin "computer" commonRoot sleepCmd;
          postgres = standin "postgres" (commonRoot ++ [ brokenPgIsready ]) sleepCmd;
        };
      };
      virtualisation.memorySize = 2048;
    };

  testScript =
    { nodes, ... }:
    let
      vmIp = nodes.machine.networking.primaryIPAddress;
      secrets = nodes.machine.services.rakazo.secretsFile;
      computerRef = "${imageLock.images.computer.name}:${imageLock.images.computer.tag}";
      appRef = "${imageLock.images.app.name}:${imageLock.images.app.tag}";
    in
    ''
      # Rebooting is part of the test (the stack must come back), so the VM
      # must be allowed to reboot.
      machine.start(allow_reboot = True)
      import json
      secrets = "${secrets}"

      machine.wait_for_unit("docker.service")

      with subtest("rakazo.target becomes active, web answers on loopback only"):
          machine.wait_for_unit("rakazo.target")
          machine.wait_until_succeeds("curl -f http://127.0.0.1:5173/")
          for name in ["rakazo-postgres", "rakazo-supervisor", "rakazo-api", "rakazo-worker", "rakazo-web"]:
              machine.succeed(f"docker inspect -f {{{{.State.Running}}}} {name} | grep true")
          machine.fail("curl -m 5 -f http://${vmIp}:5173/")
          machine.fail("curl -m 5 -f http://${vmIp}:3100/health")

      with subtest("containers resolve each other by service name"):
          # Upstream's URLs use service names (http://api:3100, postgres...).
          # The alias lands on the first network a container lists, so a
          # wrong order breaks the UI's proxy to the API while the API itself
          # still answers on its published port.
          for src, dst in [
              ("web", "api"), ("worker", "api"), ("web", "supervisor"),
              ("worker", "supervisor"), ("api", "supervisor"), ("api", "postgres"),
              ("worker", "postgres"),
          ]:
              machine.succeed(f"docker exec rakazo-{src} nslookup {dst}")

      with subtest("migrate ran once, as the owner, and exited before api started"):
          assert machine.succeed("systemctl show -p ActiveState --value docker-rakazo-migrate").strip() == "active"
          assert machine.succeed("systemctl show -p SubState --value docker-rakazo-migrate").strip() == "exited"
          runs = machine.succeed("journalctl -b -u docker-rakazo-migrate -o cat | grep -c 'migrate stand-in: applied'").strip()
          assert runs == "1", f"migrate ran {runs} times"
          migrated = machine.succeed("systemctl show -p ExecMainExitTimestampMonotonic --value docker-rakazo-migrate").strip()
          api_at = machine.succeed("systemctl show -p ExecMainStartTimestampMonotonic --value docker-rakazo-api").strip()
          assert int(api_at) >= int(migrated), "api started before migrate finished"

      with subtest("each container gets only the secrets upstream gives it"):
          def env(name):
              out = machine.succeed(f"docker inspect -f '{{{{json .Config.Env}}}}' rakazo-{name}")
              return dict(e.split("=", 1) for e in json.loads(out))
          for name in ["api", "worker", "web", "supervisor", "postgres"]:
              assert env(name).get("DATABASE_MIGRATION_URL", "") == "", f"{name} has the owner login"
              assert env(name).get("POSTGRES_APP_PASSWORD", "") == "", f"{name} has POSTGRES_APP_PASSWORD"
          assert env("api")["DATABASE_URL"].startswith("postgres://rakazo_app:")
          assert env("api")["BETTER_AUTH_SECRET"] != "" and env("worker").get("BETTER_AUTH_SECRET", "") == ""
          assert env("postgres")["POSTGRES_PASSWORD"] != "" and env("api").get("POSTGRES_PASSWORD", "") == ""
          assert env("web")["SCREEN_PROXY_SECRET"] != "" and env("worker").get("SCREEN_PROXY_SECRET", "") == ""

      with subtest("api starts only after postgres is healthy, with no api restarts"):
          # The postgres stand-in needs a few health-check rounds before it
          # accepts connections; the api unit may not start (or restart)
          # before then.
          def first_healthy_at():
              logs = machine.succeed(
                  "docker inspect -f '{{json .State.Health.Log}}' rakazo-postgres"
              )
              entries = json.loads(logs)
              ok = [e["End"] for e in entries if e["ExitCode"] == 0]
              assert ok, f"no successful postgres health check yet: {logs}"
              return min(ok)

          healthy_at = first_healthy_at()
          api_started = machine.succeed(
              "systemctl show -p ExecMainStartTimestamp --value docker-rakazo-api"
          ).strip()
          assert api_started >= healthy_at, f"api started {api_started}, before postgres was healthy at {healthy_at}"
          restarts = int(machine.succeed("systemctl show -p NRestarts --value docker-rakazo-api"))
          assert restarts == 0, f"api restarted {restarts} times"

      with subtest("secrets come only from secretsFile, and none is in the store"):
          password = machine.succeed(f"sed -n 's/^POSTGRES_PASSWORD=//p' {secrets}").strip()
          assert password != "", "the test secrets file has no POSTGRES_PASSWORD"
          # The module derives nothing at boot any more.
          machine.fail("test -e /run/rakazo/derived.env")
          machine.fail("test -e /var/lib/rakazo/secrets.env")
          app_password = machine.succeed(f"sed -n 's/^POSTGRES_APP_PASSWORD=//p' {secrets}").strip()
          machine.succeed(
              f"docker exec rakazo-api sh -c 'test \"$DATABASE_URL\" = postgres://rakazo_app:{app_password}@postgres:5432/rakazo'"
          )
          machine.fail(f"grep -rI {app_password} /nix/store")
          machine.fail(f"grep -rI {password} /nix/store")

      with subtest("a bad secrets file stops a container and is left as it was"):
          machine.succeed(f"cp -p {secrets} /tmp/secrets.good && sed -i '/^ENCRYPTION_KEY=/d' {secrets}")
          machine.succeed(f"sha256sum {secrets} > /tmp/secrets.bad.sum")
          machine.fail("systemctl restart docker-rakazo-worker.service")
          journal = machine.succeed("journalctl -u docker-rakazo-worker -n 30 --no-pager")
          assert "ENCRYPTION_KEY is missing" in journal, journal
          machine.succeed("sha256sum -c /tmp/secrets.bad.sum")
          machine.succeed(f"cp -p /tmp/secrets.good {secrets}")
          machine.succeed("systemctl restart docker-rakazo-worker.service")

      with subtest("app data is a config-owned host folder, and each bot sees only its own home"):
          # No Docker volume and no chown container any more: tmpfiles owns it.
          machine.fail("docker volume inspect rakazo_appdata")
          assert machine.succeed("stat -c %u:%g:%a /var/lib/rakazo/appdata").strip() == "1000:1000:700"
          # /data is a bind mount in every app container. That's what makes
          # upstream's supervisor bind each bot's homes/<id> (computerHomeStorage).
          for name in ["supervisor", "api", "worker"]:
              mount = machine.succeed(
                  f"docker inspect -f '{{{{range .Mounts}}}}{{{{if eq .Destination \"/data\"}}}}{{{{.Type}}}}:{{{{.Source}}}}{{{{end}}}}{{{{end}}}}' rakazo-{name}"
              ).strip()
              assert mount == "bind:/var/lib/rakazo/appdata", f"{name} mounts /data as {mount}"
          # The API makes bot homes as uid 1000; the supervisor then starts
          # each computer with only that home bound, as uid 1000.
          machine.succeed("docker exec -u 1000:1000 rakazo-api sh -c 'mkdir -p /data/homes/a /data/homes/b'")
          bot = "docker run --rm --network none -u 1000:1000 -v /var/lib/rakazo/appdata/homes/{0}:/home/rakazo ${computerRef} sh -c '{1}'"
          machine.succeed(bot.format("a", "echo from-a > /home/rakazo/note"))
          machine.succeed(bot.format("b", "echo from-b > /home/rakazo/note"))
          assert machine.succeed(bot.format("a", "cat /home/rakazo/note; ls /home/rakazo")).split() == ["from-a", "note"]
          assert machine.succeed(bot.format("b", "cat /home/rakazo/note; ls /home/rakazo")).split() == ["from-b", "note"]
          # A file a bot left with another owner is fixed on the next switch,
          # as the old `chown -R` did.
          machine.succeed("chown 0:0 /var/lib/rakazo/appdata/homes/a/note")
          machine.succeed("systemd-tmpfiles --create")
          assert machine.succeed("stat -c %u /var/lib/rakazo/appdata/homes/a/note").strip() == "1000"

      with subtest("rakazo-backup writes a verified dump and appdata archive"):
          machine.succeed("systemctl start rakazo-backup.service")
          machine.succeed("ls -d /var/backups/rakazo/2* | wc -l | grep -qx 1")
          machine.succeed("cd /var/backups/rakazo/2* && sha256sum -c SHA256SUMS && grep -q PGDMP-standin rakazo.dump && tar -tzf appdata.tgz >/tmp/appdata.list && grep -q homes/a/note /tmp/appdata.list")

      with subtest("the stack comes back after a reboot"):
          machine.reboot()
          machine.wait_for_unit("rakazo.target")
          machine.wait_until_succeeds("curl -f http://127.0.0.1:5173/")

      with subtest("volumes survive a stop/start and the networks are fixed"):
          machine.succeed("docker exec rakazo-postgres sh -c 'echo db-marker > /var/lib/postgresql/data/marker'")
          machine.succeed("docker exec -u 1000:1000 rakazo-api sh -c 'echo app-marker > /data/marker'")
          machine.execute("systemctl stop rakazo.target")
          machine.succeed("docker volume inspect rakazo_pgdata")
          machine.succeed("test \"$(cat /var/lib/rakazo/appdata/marker)\" = app-marker")
          subnet = machine.succeed(
              "docker network inspect rakazo_app -f '{{range .IPAM.Config}}{{.Subnet}}{{end}}'"
          ).strip()
          assert subnet == "172.29.0.0/24", f"app network got subnet {subnet}"
          internal = machine.succeed("docker network inspect rakazo_data -f '{{.Internal}}'").strip()
          assert internal == "true", f"data network internal={internal}"
          machine.execute("systemctl start rakazo.target")
          machine.wait_until_succeeds(
              "docker exec rakazo-postgres sh -c 'test \"$(cat /var/lib/postgresql/data/marker)\" = db-marker'"
          )
          machine.wait_until_succeeds("docker exec -u 1000:1000 rakazo-api sh -c 'test \"$(cat /data/marker)\" = app-marker'")

      with subtest("a Compose-made rakazo_app with the right subnet is reused"):
          machine.execute("systemctl stop rakazo.target")
          # Stopping the target removes the containers asynchronously; the
          # network can only be removed once its endpoints are gone.
          machine.wait_until_succeeds("docker network rm rakazo_app")
          machine.execute("docker network create --subnet 172.29.0.0/24 rakazo_app")
          machine.succeed("docker network inspect rakazo_app -f '{{.Id}}' > /tmp/net-id-before")
          machine.execute("systemctl start rakazo.target")
          machine.wait_until_succeeds("docker inspect rakazo-postgres")
          before = machine.succeed("cat /tmp/net-id-before").strip()
          now = machine.succeed("docker network inspect rakazo_app -f '{{.Id}}'").strip()
          assert now == before, "rakazo-networks recreated the network instead of reusing it"

      with subtest("a network with the wrong subnet is refused with a message"):
          machine.execute("systemctl stop rakazo.target")
          machine.wait_until_succeeds("docker network rm rakazo_app")
          machine.succeed("docker network create --subnet 172.29.9.0/24 rakazo_app")
          # Wait until the network unit is fully stopped, so the start below
          # actually runs it instead of merging into the deactivation.
          machine.wait_until_succeeds(
              "systemctl show -p ActiveState --value rakazo-networks.service | grep -qx inactive"
          )
          out = machine.fail("systemctl start rakazo-networks.service")
          # The message goes to the journal, not to systemctl's output.
          msg = machine.succeed("journalctl -u rakazo-networks.service -n 20 --no-pager")
          assert "172.29.9.0/24" in msg and "172.29.0.0/24" in msg, msg
          machine.execute("docker network rm rakazo_app")

      with subtest("after a prune the computer image is back and a cold Docker loads the stack once per image"):
          # The stack is stopped, so every image is unused: a prune with --all
          # deletes them all, including the computer image. The loader unit is
          # wanted by the prune, so it runs again right after.
          machine.succeed("systemctl start docker-prune.service")
          # The loader unit runs after the prune; give it a moment.
          machine.wait_until_succeeds("docker image inspect ${computerRef}")
          # Starting the stack loads every image from the store alone; the VM
          # has no registry access, so this also proves pull = "never" holds.
          cold_since = machine.succeed("date -u +%Y-%m-%dT%H:%M:%S").strip()
          machine.execute("systemctl start rakazo.target")
          machine.wait_until_succeeds("curl -f http://127.0.0.1:5173/")
          # The app image is shared by four containers; only the supervisor
          # loads it, so loads never race over the same layers.
          # Docker keys each layer in its store by digest (tar-<digest>/layer.tar),
          # so only loads of the same image fight over one. Two different images
          # loading at once can briefly wait on the tarball's `repositories`
          # entry; dockerd retries that and both loads succeed.
          dockerd = machine.succeed(f"journalctl -u docker.service --since '{cold_since}' --no-pager")
          assert "layer.tar locked" not in dockerd, "concurrent loads of one image raced"
          loaders = machine.succeed(f"journalctl --since '{cold_since}' --no-pager -o cat | grep -c 'Loaded image: ${appRef}' || true").strip()
          assert loaders == "1", f"the app image was loaded {loaders} times"

      with subtest("an api/worker-only setting restarts api and worker, not postgres"):
          before = {
              name: machine.succeed(
                  f"systemctl show -p ExecMainStartTimestamp --value docker-{name}"
                ).strip()
              for name in ["rakazo-postgres", "rakazo-api", "rakazo-worker"]
          }
          switch_since = machine.succeed("date -u +%Y-%m-%dT%H:%M:%S").strip()
          machine.succeed(
              "/run/current-system/specialisation/app-setting/bin/switch-to-configuration switch"
          )
          machine.wait_until_succeeds("curl -f http://127.0.0.1:5173/")
          after = {
              name: machine.succeed(
                  f"systemctl show -p ExecMainStartTimestamp --value docker-{name}"
                ).strip()
              for name in ["rakazo-postgres", "rakazo-api", "rakazo-worker"]
          }
          assert after["rakazo-postgres"] == before["rakazo-postgres"], \
              "postgres restarted for an app-only setting"
          assert after["rakazo-api"] != before["rakazo-api"], "api did not restart"
          assert after["rakazo-worker"] != before["rakazo-worker"], "worker did not restart"
          # The loaders' units didn't change, so the switch reloaded nothing.
          switched = machine.succeed(f"journalctl --since '{switch_since}' --no-pager -o cat")
          assert "Loaded image" not in switched, "an unchanged image was reloaded"

      with subtest("data left in the old Docker volume stops the supervisor until it's moved"):
          machine.execute("systemctl stop rakazo.target")
          machine.succeed("mv /var/lib/rakazo/appdata /var/lib/rakazo/appdata.real && install -d -o 1000 -g 1000 -m 700 /var/lib/rakazo/appdata")
          machine.succeed("docker volume create rakazo_appdata")
          machine.wait_until_succeeds(
              "systemctl show -p ActiveState --value docker-rakazo-supervisor | grep -qxE 'inactive|failed'"
          )
          machine.fail("systemctl start docker-rakazo-supervisor.service")
          journal = machine.succeed("journalctl -u docker-rakazo-supervisor -n 20 --no-pager")
          assert "still in the Docker volume rakazo_appdata" in journal, journal
          machine.succeed("docker volume rm rakazo_appdata && rmdir /var/lib/rakazo/appdata && mv /var/lib/rakazo/appdata.real /var/lib/rakazo/appdata")

      with subtest("a failed migration keeps api from starting"):
          # The subtest before this one leaves the stack stopped.
          # An earlier subtest switched to app-setting, so start from the base
          # system's path. The switch itself fails (migrate does), hence `|| true`.
          bad = "${nodes.machine.system.build.toplevel}/specialisation/bad-migration/bin/switch-to-configuration"
          machine.succeed(f"test -x {bad}")
          machine.succeed(f"{bad} test || true")
          machine.execute("systemctl start rakazo.target")
          machine.wait_until_succeeds(
              "systemctl show -p ActiveState --value docker-rakazo-migrate | grep -qx failed"
          )
          machine.fail("systemctl is-active docker-rakazo-api")
          machine.fail("curl -m 5 -f http://127.0.0.1:3100/health")
          journal = machine.succeed("journalctl -u docker-rakazo-migrate -n 20 --no-pager")
          assert "migration failed" in journal, journal
          machine.succeed("${nodes.machine.system.build.toplevel}/bin/switch-to-configuration test")
          machine.execute("systemctl start rakazo.target")
          machine.wait_until_succeeds("curl -f http://127.0.0.1:5173/")
          assert machine.succeed("systemctl show -p SubState --value docker-rakazo-migrate").strip() == "exited"

      # The second VM: postgres never becomes healthy, so its unit must fail
      # within startTimeout (set to 20s on that node) and rakazo.target must
      # not report active.
      sick.start()
      sick.wait_for_unit("docker.service")
      with subtest("a container whose health check never passes fails within startTimeout"):
          sick.wait_until_succeeds(
              "[ $(systemctl show -p NRestarts --value docker-rakazo-postgres) -ge 1 ]"
          )
          sick.fail("systemctl is-active rakazo.target")
          journal = sick.succeed("journalctl -u docker-rakazo-postgres -n 20 --no-pager")
          assert "did not become healthy within 20s" in journal, journal
    '';
}
