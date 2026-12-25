# What tests/incus-nspawn.nix and tests/incus-userns.nix (`userns`) share.
#
# The same scenario as tests/incus-computers.nix, with Rakazo and its Incus inside a
# systemd-nspawn container, as a cluster runs an app: no user namespace, a bridge-less private
# network, /dev/fuse bound in, CAP_BPF added, and the kernel modules Incus needs loaded on the
# host (a container cannot load them). The module's own oneshot mounts an unmasked proc and
# sysfs for the nested instances (boot.isContainer).
#
# With `userns`, the container has a user namespace of its own, no CAP_BPF, and a ZFS dataset
# delegated to it that Incus drives, as docs/production/computers.md says; what the host does
# for it is container-delegate.py. Then the attempts to get out of it.
#
# As in tests/incus-computers.nix, `.upstream` uses upstream's published image.
{
  lib,
  pkgs,
  testers,
  nixosModules,
  imageLock,
  server,
  userns ? false,
}:
let
  # The container's ids on the host, and how many.
  firstId = 1073741824;
  idCount = 1048576;
  dataset = "tank/scratch/rakazo";

  helpers = import ./incus-vm.nix {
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
      # A docker archive to pull from a registry, or null for the module's own.
      image,
      note,
      timeout,
    }:
    testers.runNixOSTest {
      name = "rakazo-incus-${if userns then "userns" else "nspawn"}-${name}";
      nodes.host =
        { config, ... }:
        {
          imports = [
            helpers.node.world
          ]
          ++ lib.optional userns {
            # The overlay a test VM's store is cannot be id-mapped into the container. A
            # node's (ZFS, ext4, btrfs, xfs), and this image, can.
            virtualisation = {
              useNixStoreImage = true;
              writableStore = false;
              additionalPaths = [
                helpers.exec
                pkgs.nodejs_24
              ]
              ++ lib.optional (image != null) image;
              emptyDiskImages = [ 20480 ];
            };
            boot.supportedFilesystems = [ "zfs" ];
            systemd.services."container@rakazo" = {
              wants = [ "container-delegate@rakazo.service" ];
              after = [ "container-delegate@rakazo.service" ];
            };
            systemd.services."container-delegate@rakazo" = {
              partOf = [ "container@rakazo.service" ];
              path = [
                config.boot.zfs.package
                config.systemd.package
              ];
              serviceConfig = {
                Type = "exec";
                ExecStart = "${pkgs.python3}/bin/python3 ${./container-delegate.py} rakazo ${toString firstId} --nesting --dataset ${dataset}";
              };
            };
            containers.rakazo = {
              privateUsers = firstId;
              extraFlags = [
                "--private-users=${toString firstId}:${toString idCount}"
                "--private-users-ownership=map"
                "--bind-ro=/sys/module/zfs"
                "--inaccessible=/nix/var/nix/daemon-socket/socket"
              ];
              allowedDevices = [
                {
                  node = "/dev/zfs";
                  modifier = "rw";
                }
              ];
              bindMounts."/dev/zfs" = {
                hostPath = "/dev/zfs";
                isReadOnly = false;
              };
              config.services.rakazo.server.computers.incus = {
                userNamespace = {
                  enable = true;
                  inherit idCount;
                };
                storage = {
                  driver = "zfs";
                  inherit dataset;
                  computerDiskSize = "1GiB";
                  zfsPackage = config.boot.zfs.package;
                };
              };
            };
          };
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
          # The scenario runs a computer into its memory limit; test VMs panic at that.
          boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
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
            additionalCapabilities = lib.optional (!userns) "CAP_BPF";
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
                  ./test-secrets.nix
                ]
                ++ lib.optional (image != null) helpers.node.registry;
                system.stateVersion = "26.11";
                networking.hostId = "01234567";
                services.rakazo.server = {
                  enable = true;
                  computers = {
                    provider = "incus";
                    incus.image = lib.mkIf (image != null) helpers.ref;
                  };
                  computer.memory = "3g";
                  signups.enable = true; # the scenario signs up through the API
                };
                # As the test driver does for its own machines: nobody reads manuals here.
                documentation.enable = false;
                environment.systemPackages = [
                  pkgs.curl
                  pkgs.python3
                ]
                ++ lib.optional userns pkgs.zfs;
              };
          };
          systemd.services."container@rakazo".serviceConfig.MemoryMax = "10G";
          # The addresses of "the world" are reached through the host, as from a real node.
          networking.firewall.trustedInterfaces = [ "ve-rakazo" ];
        };

      globalTimeout = timeout;
      testScript = ''
        REF = "${helpers.ref}"
        IMAGES = ${builtins.toJSON (lib.optional (image != null) "${image}")}
        NODE = "${pkgs.nodejs_24}/bin/node"
        EXEC = "${helpers.exec}/apps/api/dist/incus-exec.js"
        WORLD = ${builtins.toJSON (lib.attrNames helpers.world)}
        IMAGE_NOTE = "${note}"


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
                ${lib.optionalString userns ''
                  host.succeed(
                      "zpool create -O mountpoint=none tank /dev/vdc",
                      "zfs create -o mountpoint=/srv/other tank/other && echo secret > /srv/other/file && zfs snapshot tank/other@s",
                      # another app's state as a node keeps it while the app runs elsewhere: a replica nobody has mounted
                      "zfs create -o canmount=noauto -o mountpoint=/srv/replica tank/replica && zfs mount tank/replica && echo secret > /srv/replica/file && zfs unmount tank/replica && zfs snapshot tank/replica@s",
                      "zfs create tank/scratch && zfs create -o zoned=on -o quota=8G ${dataset}",
                  )
                ''}
                host.succeed("systemctl start container@rakazo", timeout=900)
                host.wait_until_succeeds(inside("systemctl is-system-running --wait || systemctl is-system-running | grep -E 'running|degraded'"), timeout=900)
                # the host reaches the world; the container does through the host
                host.succeed("ip route add 10.20.1.0/24 dev ve-rakazo 2>/dev/null || true")

            def wait_for_unit(self, unit, timeout=600):
                host.wait_until_succeeds(inside(f"systemctl is-active {unit}"), timeout=timeout)


        stack = Container()
        ${builtins.readFile ./incus-scenario.py}

        ${
          if userns then
            builtins.readFile ./incus-userns-boundary.py
          else
            ''
              with subtest("the app container is set up as docs/production/computers.md says"):
                  sh("systemctl is-active incus-nesting-mounts")
                  sh("test -c /dev/fuse")
                  capabilities = int(sh("grep CapBnd /proc/1/status").split()[1], 16)
                  assert capabilities & (1 << 39), "CAP_BPF is missing"
            ''
        }
      '';
    };
in
(mk {
  name = "nixos";
  image = null;
  note = "computer: this flake's NixOS system";
  timeout = 3600;
})
// {
  upstream = mk {
    name = "upstream";
    image = helpers.real;
    note = "computer image: the published one, fetched by digest ${imageLock.images.computer.digest}";
    timeout = 7200;
  };
}
