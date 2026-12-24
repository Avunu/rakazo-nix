# computers.provider = "incus": what modules/incus.nix sets, without building a system.
{
  lib,
  nixpkgs,
  nixosModules,
  runCommand,
  system,
  computer,
}:
let
  eval =
    extra:
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        nixosModules.server
        {
          boot.loader.grub.device = "nodev";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "26.11";
          services.rakazo.server = {
            enable = true;
            secretsFile = "/run/agenix/rakazo.env";
            computers.provider = "incus";
          };
        }
        extra
      ];
    }).config;

  default = eval { };
  nspawn = eval { boot.isContainer = true; };
  userns = eval {
    boot.isContainer = true;
    services.rakazo.server.computers.incus = {
      userNamespace.enable = true;
      storage = {
        driver = "zfs";
        dataset = "tank/rakazo";
      };
    };
  };
  # /dev/zfs in a container that is the host's root, and a pool with nowhere to be.
  bareZfs = eval {
    boot.isContainer = true;
    services.rakazo.server.computers.incus.storage = {
      driver = "zfs";
      dataset = "tank/rakazo";
    };
  };
  noDataset = eval { services.rakazo.server.computers.incus.storage.driver = "zfs"; };
  noMount = eval { services.rakazo.server.computers.incus.homeMount = false; };
  sized = eval {
    services.rakazo.server.computer = {
      memory = "2g";
      cpus = 1;
      pidsLimit = 300;
    };
  };
  docker = eval { services.rakazo.server.computers.provider = lib.mkForce "docker"; };
  unlimited = eval { services.rakazo.server.computer.memory = null; };
  registryImage = eval {
    services.rakazo.server.computers.incus.image = "ghcr.io/example/rakazo/computer:v1";
  };
  extended = eval {
    services.rakazo.server.computers.incus.modules = [ { environment.etc."extra".text = "1"; } ];
  };
  modulesOnRegistryImage = eval {
    services.rakazo.server.computers.incus = {
      image = "ghcr.io/example/rakazo/computer:v1";
      modules = [ { } ];
    };
  };
  oldNixOption = eval { services.rakazo.server.computers.nix.enable = true; };
  badImage = eval { services.rakazo.server.computers.incus.image = "computer:latest"; };

  failed = config: lib.filter (a: !a.assertion) config.assertions;
  units = config: config.services.rakazo.server.units;
  env = config: unit: config.systemd.services."rakazo-${unit}".environment;
  drv = config: builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath;
  # What the setup gives Incus, by name.
  doc =
    config: name:
    builtins.fromJSON (
      builtins.readFile (
        lib.findFirst (
          p: lib.hasSuffix "-${name}.yaml" (toString p)
        ) null config.systemd.services.rakazo-incus-setup.restartTriggers
      )
    );
  acl = doc default "acl";
  project = doc default "project";
  profile = doc default "profile";
  egressDestinations = lib.concatStringsSep "," (map (r: r.destination) acl.egress);
in
assert lib.assertMsg (failed default == [ ])
  "default: ${builtins.toJSON (map (a: a.message) (failed default))}";
# Environment and credentials reach both the API and the worker, and nothing else.
assert lib.all (unit: (env default unit).INCUS_SANDBOX_URL == "https://127.0.0.1:8443") [
  "api"
  "worker"
];
# The supervisor is the Docker provider's unit, so it is checked only where it exists.
assert lib.all (unit: !lib.any (lib.hasPrefix "INCUS_") (lib.attrNames (env default unit))) (
  lib.filter (unit: default.systemd.services ? "rakazo-${unit}") [
    "web"
    "supervisor"
  ]
);
assert (env default "api").INCUS_SANDBOX_PROJECT == "rakazo";
# The computer is this flake's NixOS system, under an alias that names its content, and no image
# server is allowed. An image from a registry is still possible.
assert (env default "api").INCUS_SANDBOX_COMPUTER_IMAGE == "incus-image://${computer.alias}";
assert project.config."restricted.images.servers" == "none.invalid";
assert profile.config."environment.HOME" == "/home/rakazo";
assert
  (env registryImage "api").INCUS_SANDBOX_COMPUTER_IMAGE == "ghcr.io/example/rakazo/computer:v1";
assert (doc registryImage "project").config."restricted.images.servers" == "ghcr.io";
assert !((doc registryImage "profile").config ? "environment.HOME");
assert
  (env extended "api").INCUS_SANDBOX_COMPUTER_IMAGE != (env default "api")
  .INCUS_SANDBOX_COMPUTER_IMAGE;
assert lib.any (a: lib.hasInfix "is for the NixOS computer" a.message) (
  failed modulesOnRegistryImage
);
# The option that chose an image with Nix does nothing now, and says so.
assert failed oldNixOption == [ ];
assert lib.any (lib.hasInfix "computers.nix.enable") oldNixOption.warnings;
assert drv oldNixOption == drv default;
assert (env default "api").INCUS_SANDBOX_HOME_MOUNT == "true";
assert (env default "worker").INCUS_SANDBOX_HOME_MOUNT == "true";
assert (env default "api").INCUS_SANDBOX_MEMORY_LIMIT == "1536MiB";
assert (env sized "api").INCUS_SANDBOX_MEMORY_LIMIT == "2GiB";
assert (env sized "api").INCUS_SANDBOX_CPU_LIMIT == "1";
assert (env sized "api").INCUS_SANDBOX_PROCESS_LIMIT == "300";
assert
  lib.attrNames (units default).api.credentials == [
    "INCUS_SANDBOX_CLIENT_CERT"
    "INCUS_SANDBOX_CLIENT_KEY"
    "INCUS_SANDBOX_SERVER_CERT"
  ];
assert (units default).api.credentials == (units default).worker.credentials;
assert lib.all (lib.hasPrefix "/var/lib/") (lib.attrValues (units default).api.credentials);
# The home mount: uid 1000, a subuid and subgid entry, the project's disk path and id map.
assert default.users.users.rakazo.uid == 1000 && default.users.groups.rakazo.gid == 1000;
assert lib.any (r: r.startUid == 1000 && r.count == 1) default.users.users.root.subUidRanges;
assert lib.any (r: r.startGid == 1000 && r.count == 1) default.users.users.root.subGidRanges;
assert project.config."restricted.devices.disk.paths" == "/var/lib/rakazo/appdata/homes";
assert project.config."restricted.idmap.uid" == "1000" && project.config.restricted == "true";
assert !(env noMount "api" ? INCUS_SANDBOX_HOME_MOUNT);
assert !((doc noMount "project").config ? "restricted.devices.disk");
# The bridge: DHCP and DNS open on it, and no IPv6.
assert
  default.networking.firewall.interfaces.rakazo0.allowedUDPPorts == [
    53
    67
  ];
assert (lib.head default.virtualisation.incus.preseed.networks).config."ipv6.address" == "none";
assert (lib.head default.virtualisation.incus.preseed.storage_pools).driver == "dir";
# The ACL blocks private ranges and the tailnet, v4 and v6.
assert lib.all (range: lib.hasInfix range egressDestinations) [
  "10.0.0.0/8"
  "172.16.0.0/12"
  "192.168.0.0/16"
  "100.64.0.0/10"
  "169.254.0.0/16"
  "fd7a:115c:a1e0::/48"
  "fc00::/7"
];
assert (lib.head acl.ingress).destination_port == "6100";
# Computers get no /dev/incus.
assert profile.config."security.guestapi" == "false";
# Ordering and the nspawn mounts.
assert lib.elem "rakazo-incus-setup.service" default.systemd.services.rakazo-api.after;
assert lib.elem "rakazo-incus-setup.service" default.systemd.services.rakazo-worker.requires;
assert !(default.systemd.services ? incus-nesting-mounts);
assert nspawn.systemd.services ? incus-nesting-mounts;
# In a user namespace, on a dataset of its own: ids the namespace has, and the pool and Incus's
# state on the dataset, before Incus.
assert lib.assertMsg (failed userns == [ ])
  "userns: ${builtins.toJSON (map (a: a.message) (failed userns))}";
assert
  (lib.head userns.virtualisation.incus.preseed.storage_pools) == {
    name = "default";
    driver = "zfs";
    config.source = "tank/rakazo/pool";
  };
assert
  userns.users.users.root.subUidRanges == [
    {
      startUid = 65536;
      count = 1048576 - 65536;
    }
    {
      startUid = 1000;
      count = 1;
    }
  ];
assert lib.elem "incus.service" userns.systemd.services.rakazo-incus-storage.before;
assert lib.elem "incus.socket" userns.systemd.services.rakazo-incus-storage.requiredBy;
assert lib.hasInfix "/sys/kernel/cgroup/delegate"
  userns.systemd.services.incus-nesting-mounts.script;
assert !(default.systemd.services ? rakazo-incus-storage);
assert lib.any (a: lib.hasInfix "in a container needs" a.message) (failed bareZfs);
assert lib.any (a: lib.hasInfix "needs storage.dataset" a.message) (failed noDataset);
# Other providers see none of this.
assert !(docker.systemd.services ? rakazo-incus-setup);
assert !docker.virtualisation.incus.enable;
# Refusals.
assert lib.any (a: lib.hasInfix "computer.memory" a.message) (failed unlimited);
assert lib.any (a: lib.hasInfix "must name a registry" a.message) (failed badImage);
runCommand "rakazo-incus-eval" { } ''
  echo ${drv default} ${drv nspawn} ${drv sized} ${drv userns}
  touch $out
''
