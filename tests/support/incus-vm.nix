# What the Incus computer tests share: a local TLS registry for the computer image, a
# stand-in image, the real one, a bundle of upstream's provider code that runs a command in a
# computer, and a small world of addresses (public, private, tailnet) behind the host.
{
  lib,
  pkgs,
  server,
  imageLock,
  # Only for `withNix`.
  computer-image ? null,
}:
let
  registry = "registry.example.test:5000";
  ref = "${registry}/rakazo/computer:test";

  tls = pkgs.runCommand "rakazo-test-tls" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=test-ca \
      -keyout ca.key -out $out/ca.pem
    openssl req -newkey rsa:2048 -nodes -subj /CN=registry -keyout $out/registry.key -out r.csr
    printf 'subjectAltName=DNS:registry.example.test' > san.ext
    openssl x509 -req -in r.csr -CA $out/ca.pem -CAkey ca.key -CAcreateserial -days 3650 \
      -extfile san.ext -out $out/registry.pem
  '';

  archive = stream: pkgs.runCommand "computer-image.tar" { } "${stream} >$out";

  # What the provider runs in a computer (bash, env, setpriv) and what the scenario uses
  # (python3, curl), with the gateway's readiness port (6080) and screen port (6100) answering.
  standin = archive (
    pkgs.dockerTools.streamLayeredImage {
      name = "rakazo/computer";
      tag = "test";
      maxLayers = 16; # `withNix` adds its own, up to 64 in all
      # Its store paths are not in the database of the Nix that `withNix` adds, so Nix replaces
      # one when it needs it, as their owner. The real image has no store of its own.
      uid = 1000;
      gid = 1000;
      contents = pkgs.buildEnv {
        name = "computer-rootfs";
        paths = with pkgs; [
          # The desktop tools the provider checks for before it starts a screen. Stand-ins: the
          # real image is what proves the screen.
          (runCommand "desktop-stubs" { } ''
            mkdir -p $out/bin
            for tool in Xvfb xdpyinfo x11vnc fluxbox xdotool wmctrl xterm websockify scrot; do
              printf '#!/bin/sh\nexit 0\n' > $out/bin/$tool
              chmod +x $out/bin/$tool
            done
          '')
          bashInteractive
          coreutils
          util-linux
          busybox
          findutils
          gnugrep
          gnused
          python3
          curl
        ];
        pathsToLink = [ "/bin" ];
      };
      extraCommands = ''
        mkdir -p usr/bin usr/local/bin usr/share/novnc home/rakazo tmp etc/profile.d
        # As Debian's: the image's user, and what a login shell reads.
        echo 'rakazo:x:1000:1000::/home/rakazo:/bin/bash' > etc/passwd
        echo 'rakazo:x:1000:' > etc/group
        cat > etc/profile <<'SCRIPT'
        for i in /etc/profile.d/*.sh; do [ -r "$i" ] && . "$i"; done
        SCRIPT
        ln -s /bin/env usr/bin/env
        chmod 0777 home/rakazo
        chmod 1777 tmp
        cat > usr/local/bin/rakazo-computer <<'SCRIPT'
        #!/bin/bash
        for port in 6080 6100; do
          ( while true; do printf 'HTTP/1.0 200 OK\r\n\r\nstand-in screen\r\n' | busybox nc -l -p $port >/dev/null 2>&1; done ) &
        done
        wait
        SCRIPT
        chmod 0755 usr/local/bin/rakazo-computer
      '';
      config = {
        Env = [
          "PATH=/bin:/usr/bin"
          "HOME=/home/rakazo"
        ];
        Cmd = [ "/usr/local/bin/rakazo-computer" ];
        User = "1000:1000";
      };
    }
  );

  # The published image, fetched by the digest the lock records. Several GB: nothing in
  # `nix flake check` builds it.
  real = pkgs.dockerTools.pullImage {
    imageName = imageLock.images.computer.name;
    imageDigest = imageLock.images.computer.digest;
    hash = imageLock.images.computer.hash;
    finalImageTag = imageLock.images.computer.tag;
  };

  # Either of them with Nix (pkgs/computer-image.nix), as the docker archive the scenario
  # pushes, and what the Nix part (incus-nix.py) copies into a bot's home, because the test has
  # no internet: PostgreSQL as a binary cache.
  withNix = base: archive (computer-image.on base);
  nixCache = pkgs.mkBinaryCache { rootPaths = [ pkgs.postgresql ]; };

  # The server's bundler, run on the exec script: the patched source, the pinned dependencies,
  # the same esbuild options.
  marker = "# The production tree starts from nothing.";
  exec =
    assert lib.assertMsg (lib.hasInfix marker (
      server.buildPhase or ""
    )) "pkgs/server changed its build phases";
    server.overrideAttrs (old: {
      name = "rakazo-incus-exec";
      buildPhase =
        builtins.replaceStrings
          [ marker ]
          [
            ''
              cp ${./incus-exec.ts} apps/api/src/incus-exec.ts
              node --input-type=module -e '
                import { build } from "esbuild";
                import { serverBuildOptions } from "./scripts/build-server.mjs";
                await build(serverBuildOptions("apps/api/src/incus-exec.ts", "apps/api/dist/incus-exec.js"));
              '

              ${marker}''
          ]
          old.buildPhase;
    });

  # Addresses behind the host, as another network would hold them. Each answers on port 80.
  world = {
    "203.0.113.2" = "a public address";
    "10.99.0.2" = "a private address";
    "192.168.99.2" = "a LAN address";
    "100.64.0.5" = "a tailnet address";
  };

  node = {
    # The registry the image comes from, over TLS.
    registry = {
      networking.hosts."127.0.0.1" = [ "registry.example.test" ];
      security.pki.certificateFiles = [ "${tls}/ca.pem" ];
      # The trust policy skopeo (the image pull and the push) reads.
      virtualisation.containers.enable = true;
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
        pkgs.curl
        pkgs.jq
      ];
    };

    # The addresses above, in a network namespace the host routes to.
    world =
      { pkgs, ... }:
      {
        systemd.services.fake-world = {
          wantedBy = [ "multi-user.target" ];
          after = [ "network.target" ];
          path = [
            pkgs.iproute2
            pkgs.python3
          ];
          script = ''
            ip netns add world
            ip link add world0 type veth peer name up0 netns world
            ip addr add 198.51.100.1/24 dev world0
            ip link set world0 up
            ip -n world addr add 198.51.100.2/24 dev up0
            ip -n world link set up0 up
            ip -n world route add default via 198.51.100.1
            ${lib.concatMapStrings (ip: ''
              ip -n world addr add ${ip}/32 dev lo
              ip route add ${ip}/32 via 198.51.100.2
            '') (lib.attrNames world)}
            ip -n world link set lo up
            echo world > /tmp/index.html
            exec ip netns exec world python3 -m http.server 80 --directory /tmp
          '';
        };
      };
  };
in
{
  inherit
    registry
    ref
    tls
    standin
    real
    withNix
    nixCache
    exec
    node
    world
    ;
}
