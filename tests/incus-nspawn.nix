# The same scenario as tests/incus-computers.nix, with Rakazo and its Incus inside a
# systemd-nspawn container, as a cluster runs an app: no user namespace, a bridge-less private
# network, /dev/fuse bound in, CAP_BPF added, and the kernel modules Incus needs loaded on the
# host (a container cannot load them). The module's own oneshot mounts an unmasked proc and
# sysfs for the nested instances (boot.isContainer).
#
# Built only when asked: the stand-in image keeps `nix flake check` offline, as in
# tests/incus-computers.nix; `.real` uses the published image.
{
  lib,
  pkgs,
  testers,
  nixosModules,
  imageLock,
  server,
}:
let
  helpers = import ./support/incus-vm.nix {
    inherit
      lib
      pkgs
      server
      imageLock
      ;
  };

  mk =
    {
      name,
      image,
      note,
      memory,
      timeout,
      screen,
    }:
    testers.runNixOSTest {
      name = "rakazo-incus-nspawn-${name}";
      nodes.host =
        { config, ... }:
        {
          imports = [ helpers.node.world ];
          virtualisation = {
            memorySize = 16384;
            cores = 4;
            diskSize = 32768;
          };
          networking.hostId = "01234567";
          boot.enableContainers = true;
          # A container cannot load modules: the host holds what Incus and its firewall use.
          boot.kernelModules = [
            "fuse"
            "veth"
            "bridge"
            "nft_masq"
            "nft_chain_nat"
            "nf_nat"
            "nf_conntrack"
            "nft_ct"
            "nft_counter"
            "nft_log"
            "nft_limit"
            "nft_reject"
            "nft_reject_inet"
            "nft_fib_ipv4"
            "nft_fib_ipv6"
            "xt_conntrack"
            "xt_LOG"
            "xt_mark"
            "xt_comment"
            "xt_MASQUERADE"
            "nft_compat"
            "ip_tables"
            "overlay"
          ];
          boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
          # Nothing else is nested: the test VM's nix daemon database has to exist first.
          systemd.tmpfiles.rules = [
            "d /nix/var/nix/db 0755 root root -"
            "d /nix/var/nix/daemon-socket 0755 root root -"
          ];

          containers.rakazo = {
            autoStart = false;
            privateNetwork = true;
            hostAddress = "10.20.1.1";
            localAddress = "10.20.1.2";
            # What an Incus inside needs of the unit: the bpf syscall for per-instance device
            # limits, and /dev/fuse for the instances' lxcfs.
            additionalCapabilities = [ "CAP_BPF" ];
            allowedDevices = [
              {
                node = "/dev/fuse";
                modifier = "rwm";
              }
            ];
            bindMounts."/dev/fuse" = {
              hostPath = "/dev/fuse";
              isReadOnly = false;
            };
            timeoutStartSec = "10min";
            config =
              { pkgs, ... }:
              {
                imports = [
                  nixosModules.server
                  ./support/test-secrets.nix
                  helpers.node.registry
                ];
                system.stateVersion = "26.11";
                networking.hostId = "01234567";
                services.rakazo-nix = {
                  enable = true;
                  computers = {
                    provider = "incus";
                    incus.image = helpers.ref;
                  };
                  computer.memory = memory;
                  signups.enable = true; # the scenario signs up through the API
                };
                environment.systemPackages = [ pkgs.python3 ];
              };
          };
          systemd.services."container@rakazo".serviceConfig.MemoryMax = "10G";
          # The addresses of "the world" are reached through the host, as from a real node.
          networking.firewall.trustedInterfaces = [ "ve-rakazo" ];
        };

      globalTimeout = timeout;
      testScript = ''
        REF = "${helpers.ref}"
        IMAGE = "${image}"
        NODE = "${pkgs.nodejs_24}/bin/node"
        EXEC = "${helpers.exec}/apps/api/dist/incus-exec.js"
        WORLD = ${builtins.toJSON (lib.attrNames helpers.world)}
        IMAGE_NOTE = "${note}"
        SCREEN_API = ${if screen then "True" else "False"}


        def inside(cmd):
            """In the app container's namespaces, as its root, with its own login environment."""
            pid = host.succeed("machinectl show rakazo -p Leader --value").strip()
            return (
                f"nsenter -t {pid} -a /run/current-system/sw/bin/bash -lc {shlex.quote(cmd)} </dev/null"
            )


        def sh(cmd, timeout=900):
            return host.succeed(inside(cmd), timeout=timeout)


        class Container:
            def start(self):
                host.start()
                host.wait_for_unit("multi-user.target")
                host.wait_for_unit("fake-world.service")
                host.succeed("systemctl start container@rakazo", timeout=900)
                host.wait_until_succeeds(inside("systemctl is-system-running --wait || systemctl is-system-running | grep -E 'running|degraded'"), timeout=900)
                # the host reaches the world; the container does through the host
                host.succeed("ip route add 10.20.1.0/24 dev ve-rakazo 2>/dev/null || true")

            def wait_for_unit(self, unit, timeout=600):
                host.wait_until_succeeds(inside(f"systemctl is-active {unit}"), timeout=timeout)


        stack = Container()
        ${builtins.readFile ./support/incus-scenario.py}

        with subtest("the app container is set up as docs/production/computers.md says"):
            sh("systemctl is-active incus-nesting-mounts")
            sh("test -c /dev/fuse")
            capabilities = int(sh("grep CapBnd /proc/1/status").split()[1], 16)
            assert capabilities & (1 << 39), "CAP_BPF is missing"
      '';
    };
in
(mk {
  name = "standin";
  image = helpers.standin;
  note = "computer image: a stand-in (bash, python3, curl; answers on 6080 and 6100)";
  memory = "512m";
  timeout = 3600;
  screen = false;
})
// {
  real = mk {
    name = "real";
    image = helpers.real;
    note = "computer image: the published one, fetched by digest ${imageLock.images.computer.digest}";
    memory = "3g";
    timeout = 7200;
    screen = true;
  };
}
