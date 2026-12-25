# INCUS_SANDBOX_HOME_MOUNT against a real Incus: the harness's provider starts a computer from an
# OCI image in a restricted project (the setup the home mount has to work in), and the files it
# writes land in the server's copy of its home, owned by uid 1000, and survive the instance.
# The image is a stand-in with the tools the provider's commands need.
{
  testers,
  runCommand,
  openssl,
  dockerTools,
  pkgs,
  lib,
  server,
  nixosModules,
}:
let
  nodejs = pkgs.nodejs_24;
  registry = "registry.example.test:5000";
  image = "${registry}/rakazo/computer:test";

  tls = runCommand "rakazo-test-tls" { nativeBuildInputs = [ openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=test-ca \
      -keyout ca.key -out $out/ca.pem
    openssl req -newkey rsa:2048 -nodes -subj /CN=registry -keyout $out/registry.key -out r.csr
    printf 'subjectAltName=DNS:registry.example.test' > san.ext
    openssl x509 -req -in r.csr -CA $out/ca.pem -CAkey ca.key -CAcreateserial -days 3650 \
      -extfile san.ext -out $out/registry.pem
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=rakazo \
      -keyout $out/client.key -out $out/client.pem
  '';

  # What the provider runs in a computer: bash, coreutils' env and timeout, setpriv, and the
  # screen gateway's port answering.
  rootfs = pkgs.buildEnv {
    name = "computer-rootfs";
    paths = with pkgs; [
      bashInteractive
      coreutils
      util-linux
      busybox
      findutils
      gnugrep
      gnused
    ];
    pathsToLink = [ "/bin" ];
  };
  standin = dockerTools.buildImage {
    name = "rakazo/computer";
    tag = "test";
    copyToRoot = rootfs;
    extraCommands = ''
      mkdir -p usr/bin usr/local/bin home/rakazo tmp
      ln -s /bin/env usr/bin/env
      chmod 0777 home/rakazo
      chmod 1777 tmp
      cat > usr/local/bin/rakazo-computer <<'SCRIPT'
      #!/bin/bash
      while true; do busybox nc -l -p 6080 </dev/null >/dev/null 2>&1; done
      SCRIPT
      chmod 0755 usr/local/bin/rakazo-computer
    '';
    config = {
      Env = [
        "PATH=/bin:/usr/bin"
        "HOME=/home/rakazo"
      ];
      Cmd = [ "/usr/local/bin/rakazo-computer" ];
    };
  };

  # The server's bundler, run on the e2e script, so it is the code the server runs: the
  # same source and harness, the pinned dependencies, the same esbuild options.
  marker = "# The production tree starts from nothing.";
  e2e =
    assert lib.assertMsg (lib.hasInfix marker
      server.buildPhase or ""
    ) "pkgs/server changed its build phases";
    server.overrideAttrs (old: {
      name = "rakazo-incus-e2e";
      buildPhase =
        builtins.replaceStrings
          [ marker ]
          [
            ''
              cp ${./support/harness-incus-e2e.ts} apps/api/src/incus-e2e.ts
              node --input-type=module -e '
                import { build } from "esbuild";
                import { serverBuildOptions } from "./scripts/build-server.mjs";
                await build(serverBuildOptions("apps/api/src/incus-e2e.ts", "apps/api/dist/incus-e2e.js"));
              '

              ${marker}''
          ]
          old.buildPhase;
    });
in
testers.runNixOSTest {
  name = "rakazo-harness-incus-home-mount";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ nixosModules.server ];
      virtualisation = {
        memorySize = 4096;
        cores = 2;
        diskSize = 12288;
        incus = {
          enable = true;
          preseed = {
            config."core.https_address" = "127.0.0.1:8443";
            networks = [
              {
                name = "incusbr0";
                type = "bridge";
                config = {
                  "ipv4.address" = "10.0.10.1/24";
                  "ipv4.nat" = "true";
                  "ipv6.address" = "none";
                };
              }
            ];
            profiles = [
              {
                name = "default";
                devices = {
                  eth0 = {
                    name = "eth0";
                    network = "incusbr0";
                    type = "nic";
                  };
                  root = {
                    path = "/";
                    pool = "default";
                    type = "disk";
                  };
                };
              }
            ];
            storage_pools = [
              {
                name = "default";
                driver = "dir";
              }
            ];
          };
        };
      };
      # The host's idmap must allow the id the computer's home is owned by.
      users.users.root.subUidRanges = [
        {
          startUid = 1000;
          count = 1;
        }
      ];
      users.users.root.subGidRanges = [
        {
          startGid = 1000;
          count = 1;
        }
      ];
      networking = {
        hostId = "01234567";
        nftables.enable = true;
        firewall.trustedInterfaces = [ "incusbr0" ];
        hosts."127.0.0.1" = [ "registry.example.test" ];
      };
      security.pki.certificateFiles = [ "${tls}/ca.pem" ];
      # The trust policy skopeo (the provider's image pull, and the push below) reads.
      virtualisation.containers.enable = true;

      users.groups.rakazo.gid = 1000;
      users.users.rakazo = {
        uid = 1000;
        group = "rakazo";
        isSystemUser = true;
      };
      systemd.tmpfiles.rules = [ "d /var/lib/rakazo/homes 0750 rakazo rakazo -" ];

      services.dockerRegistry = {
        enable = true;
        listenAddress = "127.0.0.1";
        port = 5000;
        extraConfig.http.tls = {
          certificate = "${tls}/registry.pem";
          key = "${tls}/registry.key";
        };
      };
      environment.systemPackages = [
        pkgs.skopeo
        pkgs.openssl
      ];
    };

  testScript = ''
    machine.wait_for_unit("incus.service", timeout=300)
    machine.wait_for_unit("incus-preseed.service", timeout=300)
    machine.wait_for_unit("docker-registry.service")
    machine.succeed("incus admin waitready")

    machine.succeed("skopeo copy docker-archive:${standin} docker://${image}")

    # A restricted project, as the home mount has to work in one: one allowed folder for disk
    # sources, and only the id the computer image runs as.
    machine.succeed(
        "incus project create computers"
        " -c restricted=true"
        " -c restricted.devices.disk=allow"
        " -c restricted.devices.disk.paths=/var/lib/rakazo/homes"
        " -c restricted.idmap.uid=1000 -c restricted.idmap.gid=1000"
    )
    machine.succeed("incus profile device add default root disk path=/ pool=default --project computers")
    machine.succeed("incus profile device add default eth0 nic network=incusbr0 --project computers")
    machine.succeed("cp ${tls}/client.pem /tmp/client.crt")
    machine.succeed("incus config trust add-certificate /tmp/client.crt --restricted --projects computers --name provider")
    machine.succeed("cp /var/lib/incus/server.crt /tmp/server.crt && chmod a+r /tmp/server.crt")
    machine.succeed("install -m 0400 -o rakazo -g rakazo ${tls}/client.key /tmp/client.key")
    machine.succeed("install -m 0444 ${tls}/client.pem /tmp/client.pem")

    out = machine.succeed(
        "su -s /bin/sh rakazo -c '"
        "INCUS_URL=https://127.0.0.1:8443 CLIENT_CERT=/tmp/client.pem CLIENT_KEY=/tmp/client.key"
        " SERVER_CERT=/tmp/server.crt IMAGE=${image} HOMES=/var/lib/rakazo/homes"
        " ${nodejs}/bin/node ${e2e}/apps/api/dist/incus-e2e.js' 2>&1",
        timeout=1800,
    )
    print(out)
    import json
    results = {}
    for line in out.splitlines():
        if line.startswith("RESULT "):
            _, key, value = line.split(" ", 2)
            results[key] = json.loads(value)

    # With the mount, in a restricted project, as uid 1000.
    assert results["a.fresh"] is True
    assert results["a.hasMountedHome"] is True and results["a.keepsHome"] is True
    assert results["a.write"]["code"] == 0 and results["a.write"]["output"].startswith("1000"), results["a.write"]
    # The setting being off later does not hide a mounted home, so it is never exported over.
    assert results["a.offHasMountedHome"] is True
    assert results["a.offKeepsHome"] is False
    assert "shift" in results["a.shiftRefused"], results["a.shiftRefused"]

    # The server's copy has what the computer wrote: owner, links, empty folders, modes, size.
    home = "/var/lib/rakazo/homes/bot-a"
    assert machine.succeed(f"stat -c '%u:%g' {home}/a.txt").strip() == "1000:1000"
    assert machine.succeed(f"readlink {home}/link").strip() == "a.txt"
    assert machine.succeed(f"stat -c '%F %a' {home}/empty").strip() == "directory 700"
    assert machine.succeed(f"stat -c %s {home}/big").strip() == "104857600"
    machine.succeed(f"test -f {home}/proj/.venv/bin/python")

    # The instance is ephemeral and gone; the next one finds it all.
    assert results["a2.fresh"] is True
    assert results["a2.read"]["output"].split() == ["data", "a.txt", "104857600", "700", "x"], results["a2.read"]

    # With the mount off nothing is mounted.
    assert results["b.hasMountedHome"] is False and results["b.keepsHome"] is False
    assert results["b.write"]["code"] == 0, results["b.write"]
    machine.fail("ls -A /var/lib/rakazo/homes/bot-b | grep .")

    # The project, not the provider, decides what can be mounted.
    for key in ["outside", "dotdot"]:
        assert "not allowed" in results[f"c.{key}"] or "forbidden" in results[f"c.{key}"], results[f"c.{key}"]
  '';
}
