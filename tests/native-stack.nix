# Boots the whole native stack in a VM (Postgres, the migration, the API, the
# worker, the web UI and the supervisor) and checks that every unit starts,
# the health checks answer and `rakazo-check` passes against the live systemd.
# The bot computer image is a stand-in tagged with the locked reference, so
# the module's load-and-inspect step runs for real.
{
  testers,
  dockerTools,
  busybox,
  rakazoModule,
  imageLock ? builtins.fromJSON (builtins.readFile ../image-lock.json),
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

  nodes.machine = {
    imports = [
      rakazoModule
      ./test-secrets.nix
    ];
    virtualisation = {
      memorySize = 6144;
      cores = 4;
      diskSize = 8192;
    };
    services.rakazo = {
      enable = true;
      images.computer = standin;
    };
  };

  testScript = ''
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

    # The asset archive is a writable folder, not the read-only package; the web
    # server would log this if it could not write there.
    machine.fail(
        "journalctl -u rakazo-web -u rakazo-api -u rakazo-worker -u rakazo-supervisor"
        " | grep -Ei 'asset_archive_failed|EROFS|EACCES'"
    )
    machine.succeed("test -d /var/lib/rakazo/webassets")
  '';
}
