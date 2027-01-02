# computers.provider = "incus": bot computers as unprivileged Incus instances on this host,
# reached over https on loopback with a certificate that can only use one restricted project.
#
# Three parts:
#   - NixOS's own `virtualisation.incus` with a preseed for the storage pool and the bot bridge;
#   - a oneshot (rakazo-incus-setup) that sets up what a preseed cannot: the network ACL, the
#     restricted project and its profile, and the provider's client certificate;
#   - what the API and worker read: settings and credentials, through `settings` and `units.*`.
#
# In a container whose host gives it a user namespace of its own (`userNamespace`), Incus can
# also drive ZFS itself, on a dataset delegated to that namespace (`storage`).
#
# Host requirements (devices, kernel modules, sysctls, CAP_BPF) are in
# docs/production/computers.md.
{
  config,
  lib,
  pkgs,
  rakazoNix,
  ...
}:
let
  inherit (lib) mkOption types;
  server = import ../lib/server.nix { inherit config lib pkgs; };
  inherit (server) cfg dataDir;
  inc = cfg.computers.incus;
  active = cfg.enable && cfg.computers.provider == "incus";

  incus = config.virtualisation.incus.package;
  homes = "${dataDir}/homes";
  stateDir = "/var/lib/rakazo-incus";
  # The computer image's user. The home mount, the project's id map and the host's subuid
  # range all have to name this one id.
  imageUid = 1000;
  screenPort = 6100;

  # The project, the bridge and the network ACL the module creates. Their names are fixed: a
  # bridge under another name would be a new bridge.
  incusProject = "rakazo";
  bridgeName = "rakazo0";
  aclName = "rakazo-computers";

  bridgeAddress = lib.head (lib.splitString "/" inc.bridge.address);

  # Incus takes every config value as a string.
  # storage.driver = "zfs": the pool, and Incus's own state (its database, which names what is
  # in the pool), are both children of the dataset, so neither outlives the other.
  onZfs = inc.storage.driver == "zfs";
  zfs = inc.storage.zfsPackage;
  poolDataset = "${inc.storage.dataset}/pool";
  stateDataset = "${inc.storage.dataset}/state";

  # lxcfs clones / and its runtime directory without the mounts below them. In a mount
  # namespace that a more privileged user namespace set up (every container with one of its
  # own), the kernel locks those mounts together and refuses that with EINVAL. With them, it
  # is allowed.
  lxcfsNested = pkgs.lxcfs.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace src/bindings.c \
        --replace-fail 'mount("/", root_dir, NULL, MS_BIND, 0)' \
          'mount("/", root_dir, NULL, MS_BIND | MS_REC, 0)' \
        --replace-fail 'mount(runtime_path, new_runtime, NULL, MS_BIND, 0)' \
          'mount(runtime_path, new_runtime, NULL, MS_BIND | MS_REC, 0)'
    '';
  });

  incusValue = v: if lib.isBool v then lib.boolToString v else toString v;

  # Docker-style sizes ("1536m", "2g") as Incus writes them.
  incusMemory =
    value:
    let
      m = builtins.match "([0-9]+)([kKmMgG]?)[bB]?" value;
    in
    if m == null then
      throw "services.rakazo.server.computer.memory = \"${value}\" is not a size such as 1536m or 2g"
    else
      builtins.elemAt m 0
      + {
        "" = "B";
        k = "KiB";
        m = "MiB";
        g = "GiB";
      }
      .${lib.toLower (builtins.elemAt m 1)};

  # Where a computer must never connect: this host, the private networks around it, link-local
  # and cloud-metadata addresses, multicast, and the tailnet (the CGNAT range, and the
  # tailnet's IPv6 prefix, which sits inside fc00::/7).
  blockedV4 = [
    "0.0.0.0/8"
    "10.0.0.0/8"
    "100.64.0.0/10"
    "127.0.0.0/8"
    "169.254.0.0/16"
    "172.16.0.0/12"
    "192.0.0.0/24"
    "192.168.0.0/16"
    "198.18.0.0/15"
    "224.0.0.0/3"
  ]
  ++ inc.network.extraBlockedRanges;
  blockedV6 = [
    "::1/128"
    "fc00::/7"
    "fd7a:115c:a1e0::/48"
    "fe80::/10"
    "ff00::/8"
  ];
  join = lib.concatStringsSep ",";

  acl = {
    description = "Bot computers: the public internet only";
    egress = [
      {
        action = "reject";
        destination = join blockedV4;
        state = "enabled";
      }
    ]
    ++
      map
        (protocol: {
          action = "reject";
          inherit protocol;
          destination = join blockedV6;
          state = "enabled";
        })
        [
          "tcp"
          "udp"
        ]
    ++ [
      # Only echo requests among ICMPv6, so neighbour discovery keeps working.
      {
        action = "reject";
        protocol = "icmp6";
        icmp_type = "128";
        destination = join (lib.take 3 blockedV6);
        state = "enabled";
      }
    ];
    # The screen: only from this host's address on the bridge, where the API, worker and web
    # screen proxy connect from.
    ingress = [
      {
        action = "allow";
        protocol = "tcp";
        source = bridgeAddress;
        destination_port = toString screenPort;
        state = "enabled";
      }
    ];
  };

  # The computer: this flake's NixOS system, imported into Incus from the store, unless `image`
  # names one in a registry.
  ownImage = inc.image == null;
  computer =
    let
      base = rakazoNix.self.packages.${pkgs.stdenv.hostPlatform.system}.computer;
    in
    if inc.modules == [ ] then base else base.withModules inc.modules;
  # Marks what the setup imported, so it can tell an older one from an operator's own.
  imageMark = "user.rakazo-nix";

  imageRegistry =
    let
      parts = lib.splitString "/" inc.image;
    in
    if lib.length parts > 1 then lib.head parts else "docker.io";

  project = {
    description = "Rakazo bot computers";
    config = lib.mapAttrs (_: incusValue) inc.settings;
  };

  profile = {
    description = "Rakazo bot computers";
    # No /dev/incus: a bot has no use for the host's guest API.
    config = {
      "security.guestapi" = "false";
    }
    // lib.optionalAttrs onZfs {
      # What is left from before a boot is swept (setup, below), so Incus is not to start it
      # again meanwhile.
      "boot.autostart" = "false";
    }
    // lib.optionalAttrs ownImage (
      lib.mapAttrs' (name: lib.nameValuePair "environment.${name}") computer.environment
    );
    devices = {
      root = {
        type = "disk";
        path = "/";
        pool = inc.storagePool;
      }
      // lib.optionalAttrs (onZfs && inc.storage.computerDiskSize != null) {
        size = inc.storage.computerDiskSize;
      };
      eth0 = {
        type = "nic";
        name = "eth0";
        network = bridgeName;
        "security.acls" = aclName;
        "security.acls.default.egress.action" = "allow";
        "security.ipv4_filtering" = "true";
        "security.ipv6_filtering" = "true";
      };
    };
  };

  # JSON is YAML, which is what `incus ... edit` reads.
  doc = name: value: pkgs.writeText "rakazo-incus-${name}.yaml" (builtins.toJSON value);
  aclFile = doc "acl" acl;
  projectFile = doc "project" project;
  profileFile = doc "profile" profile;

  q = lib.escapeShellArg;
  setup = pkgs.writeShellApplication {
    name = "rakazo-incus-setup";
    runtimeInputs = [
      incus
      pkgs.openssl
      pkgs.coreutils
      pkgs.gnugrep
      pkgs.jq
      pkgs.util-linux
    ];
    text = ''
      incus admin waitready --timeout=120

      ${lib.optionalString onZfs ''
        # Once per boot, before the API and the worker start: no computer survives a boot. One
        # that is still here is from before it, perhaps from before the server ran on another
        # machine for a while, and Incus may have started it again on a home that another
        # computer has used since.
        if [ ! -e /run/rakazo-incus-swept ]; then
          leftover() { incus list --project ${q incusProject} --format csv --columns n </dev/null; }
          if incus project show ${q incusProject} >/dev/null 2>&1; then
            for _ in 1 2 3; do
              names=$(leftover)
              [ -n "$names" ] || break
              for name in $names; do
                incus delete --force --project ${q incusProject} "$name" </dev/null || true
                # Incus leaves a computer it could not unmount or that wrote as it went half
                # deleted, and then refuses to delete it for the files in its mount point.
                left=/var/lib/incus/storage-pools/${inc.storagePool}/containers/${incusProject}_$name
                if [ -d "$left" ] && ! mountpoint -q "$left"; then
                  rm -rf --one-file-system "$left"
                fi
              done
            done
            names=$(leftover)
            if [ -n "$names" ]; then
              echo "computers from before this boot could not be deleted: $names" >&2
              exit 1
            fi
          fi
          touch /run/rakazo-incus-swept
        fi
      ''}

      # The network ACL that keeps computers off private, tailnet and host addresses.
      incus network acl show ${q aclName} >/dev/null 2>&1 \
        || incus network acl create ${q aclName}
      incus network acl edit ${q aclName} <${aclFile}

      # The project, and its own default profile (a restricted project cannot share one).
      incus project show ${q incusProject} >/dev/null 2>&1 || incus project create ${q incusProject}
      incus project edit ${q incusProject} <${projectFile}
      incus profile edit default --project ${q incusProject} <${profileFile}

      ${lib.optionalString ownImage ''
        # The computer's image, under an alias that names its content, and none of the earlier
        # ones. A computer that runs from one keeps running; its files are its own.
        images() {
          incus image list --project ${q incusProject} --format json </dev/null \
            | jq -r --arg alias ${q computer.alias} '.[]
              | select(.properties[${builtins.toJSON imageMark}] != null)
              | select(any(.aliases[]?; .name == $alias) | not) | .fingerprint'
        }
        if ! incus image info --project ${q incusProject} ${q "local:${computer.alias}"} >/dev/null 2>&1; then
          incus image import ${computer}/metadata.tar.xz ${computer}/rootfs.squashfs \
            --project ${q incusProject} --alias ${q computer.alias} ${q "${imageMark}=1"} </dev/null
        fi
        for old in $(images); do
          incus image delete --project ${q incusProject} "$old" </dev/null
        done
      ''}

      # The provider's certificate and key: made once, kept outside the store, trusted for this
      # project only.
      install -d -m 0700 ${stateDir}
      if [ ! -s ${stateDir}/client.key ] || [ ! -s ${stateDir}/client.crt ]; then
        (
          umask 077
          openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:secp384r1 -nodes -days 3650 \
            -subj /CN=rakazo -keyout ${stateDir}/client.key -out ${stateDir}/client.crt
        )
      fi
      fingerprint=$(openssl x509 -in ${stateDir}/client.crt -noout -fingerprint -sha256 \
        | cut -d= -f2 | tr -d : | tr 'A-F' 'a-f')
      trusted=$(incus config trust show "$fingerprint" 2>/dev/null || true)
      if ! { grep -qx 'restricted: true' <<<"$trusted" \
        && grep -qx -- '- ${incusProject}' <<<"$trusted"; }; then
        [ -z "$trusted" ] || incus config trust remove "$fingerprint"
        incus config trust add-certificate ${stateDir}/client.crt --restricted \
          --projects ${q incusProject} --name rakazo
      fi
      # The server's own certificate, which the provider trusts exactly.
      install -m 0600 /var/lib/incus/server.crt ${stateDir}/server.crt
    '';
  };
in
{
  options.services.rakazo.server.computers.nix.enable = mkOption {
    type = types.nullOr types.bool;
    default = null;
    visible = false;
    description = "Does nothing: every computer on Incus has Nix.";
  };

  options.services.rakazo.server.computers.incus = {
    image = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "ghcr.io/example/rakazo/computer:v1";
      description = ''
        A bot computer image that Incus pulls from its https registry, instead of the NixOS
        computer this flake builds. It must come from the same Rakazo release as the server.
      '';
    };
    modules = mkOption {
      type = types.listOf types.deferredModule;
      default = [ ];
      example = lib.literalExpression "[ ({ pkgs, ... }: { environment.systemPackages = [ pkgs.go ]; }) ]";
      description = ''
        NixOS modules added to every bot's computer (`pkgs/computer/module.nix`). This host then
        builds the image itself. A bot can also get a tool on its own, with `nix shell`.
      '';
    };
    address = mkOption {
      type = types.str;
      default = "127.0.0.1:8443";
      description = "Where Incus listens for the provider (https, loopback by default).";
    };
    storagePool = mkOption {
      type = types.str;
      default = "default";
      description = ''
        The name of the storage pool for computers' root disks. What it is on is
        `storage.driver`.
      '';
    };
    storage = {
      driver = mkOption {
        type = types.enum [
          "dir"
          "zfs"
        ];
        default = "dir";
        description = ''
          What the storage pool is. `dir` keeps computers as directories under /var/lib/incus,
          on whatever local filesystem that is: every computer is a full copy of the image,
          with no disk limit. `zfs` gives Incus `storage.dataset` to drive: a computer is a
          clone of the image, with a disk limit of its own.

          In a container, `zfs` needs `userNamespace` and a dataset the host has delegated to
          that namespace. Without a user namespace, never give a nested Incus /dev/zfs: it
          then controls every pool of the host.
        '';
      };
      dataset = mkOption {
        type = types.nullOr types.str;
        default = null;
        example = "tank/rakazo";
        description = ''
          The ZFS dataset for `driver = "zfs"`, which must exist and be used for nothing
          else. The module makes two children: `pool`, the storage pool, and `state`,
          mounted at /var/lib/incus. It holds the image and the root disks of running
          computers, and nothing that a sleep would not delete: it needs no backup and no
          replication, and an empty one is filled again. Put a quota on it.
        '';
      };
      computerDiskSize = mkOption {
        type = types.nullOr types.str;
        default = "20GiB";
        description = ''
          Disk limit of one computer's root disk, with `driver = "zfs"`. `null` is no limit but
          the dataset's quota. A bot's home is not on it.
        '';
      };
      zfsPackage = mkOption {
        type = types.package;
        default = pkgs.zfs;
        defaultText = lib.literalExpression "pkgs.zfs";
        description = "The ZFS tools Incus uses. Take the ones that match the host's kernel module.";
      };
    };
    userNamespace = {
      enable = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Whether this system is a container that its host runs in a user namespace of its own
          (systemd-nspawn's `--private-users`), so that root here is nobody on the host. Then
          Incus cannot use a cgroup BPF program and does not need `CAP_BPF`, and the host has to
          mount an unmasked proc and sysfs in this container, which its root may not do itself
          (docs/production/computers.md).
        '';
      };
      idCount = mkOption {
        type = types.ints.between 131072 2147483647;
        default = 1048576;
        description = ''
          How many ids the namespace has (the second number of `--private-users`). The
          computers' ids are taken from 65536 up to it.
        '';
      };
    };
    settings = mkOption {
      type = types.submodule {
        freeformType = types.attrsOf (
          types.oneOf [
            types.bool
            types.int
            types.str
          ]
        );
        options."limits.containers" = mkOption {
          type = types.ints.positive;
          description = ''
            Most computers the project may hold at once. A `dir` pool has no disk limit per
            computer, so there this and the memory limit are the budget.
          '';
        };
      };
      default = { };
      description = ''
        Config keys of the restricted Incus project the computers live in, by Incus's
        names. The module sets the keys that keep the computers isolated, so a conflicting
        value for one of those is an evaluation error. `limits.containers` is the budget
        and defaults to 8.
      '';
    };
    homeMount = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Mount the server's copy of each bot's home into its computer (the harness)
        instead of copying files in and out. Makes the `rakazo` user uid ${toString imageUid},
        which the computer image's user maps to. Put ${homes} on a filesystem with a quota,
        mounted nosuid and nodev: workspace size limits no longer apply to a mounted home.
      '';
    };
    bridge = {
      address = mkOption {
        type = types.str;
        default = "10.77.0.1/24";
        description = "The bridge's IPv4 address and prefix. Computers get the rest by DHCP.";
      };
    };
    network = {
      extraBlockedRanges = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "203.0.113.0/24" ];
        description = ''
          IPv4 ranges computers may not reach, besides the private, link-local, multicast and
          tailnet ranges, which are always blocked.
        '';
      };
    };
  };

  config = lib.mkIf active (
    lib.mkMerge [
      {
        warnings = lib.optional (cfg.computers.nix.enable != null) ''
          services.rakazo.server.computers.nix.enable does nothing and can go: every computer on
          Incus is a NixOS system now, with Nix, direnv and devenv.
        '';
        assertions = [
          {
            assertion = ownImage || lib.hasInfix "/" inc.image;
            message = ''
              services.rakazo.server.computers.incus.image must name a registry, such as
              ghcr.io/example/computer@sha256:...: Incus pulls it over https.
            '';
          }
          {
            assertion = ownImage || inc.modules == [ ];
            message = "services.rakazo.server.computers.incus.modules is for the NixOS computer, not for an image from a registry (incus.image).";
          }
          {
            assertion = cfg.computer.memory != null && cfg.computer.pidsLimit != null;
            message = ''
              computers.provider = "incus" needs computer.memory and computer.pidsLimit set:
              upstream's provider falls back to its own limits when they are empty.
            '';
          }
          {
            assertion = onZfs -> inc.storage.dataset != null;
            message = "services.rakazo.server.computers.incus.storage.driver = \"zfs\" needs storage.dataset.";
          }
          {
            assertion = onZfs && config.boot.isContainer -> inc.userNamespace.enable;
            message = ''
              services.rakazo.server.computers.incus.storage.driver = "zfs" in a container needs
              userNamespace.enable: without a user namespace, /dev/zfs in the container controls
              every pool of the host.
            '';
          }
          {
            assertion = inc.userNamespace.enable -> config.boot.isContainer;
            message = "services.rakazo.server.computers.incus.userNamespace is for a container (boot.isContainer).";
          }
        ];

        # The project's keys. The ones that keep computers isolated are set outright, so a
        # conflicting value is an evaluation error; the computer budget is a default.
        services.rakazo.server.computers.incus.settings = {
          "features.images" = "true";
          "features.profiles" = "true";
          restricted = "true";
          "restricted.networks.access" = bridgeName;
          # Checked only when a computer is made from a registry's image.
          "restricted.images.servers" = if ownImage then "none.invalid" else imageRegistry;
          "limits.containers" = lib.mkDefault 8;
        }
        // lib.optionalAttrs inc.homeMount {
          "restricted.devices.disk" = "allow";
          "restricted.devices.disk.paths" = homes;
          "restricted.idmap.uid" = toString imageUid;
          "restricted.idmap.gid" = toString imageUid;
        };

        virtualisation.incus = {
          enable = true;
          preseed = {
            config."core.https_address" = inc.address;
            storage_pools = [
              (
                {
                  name = inc.storagePool;
                  inherit (inc.storage) driver;
                }
                // lib.optionalAttrs onZfs { config.source = poolDataset; }
              )
            ];
            networks = [
              {
                name = bridgeName;
                type = "bridge";
                config = {
                  "ipv4.address" = inc.bridge.address;
                  "ipv4.nat" = "true";
                  # The documented setup gives computers public IPv6, which would bypass the
                  # host's firewall. They get none.
                  "ipv6.address" = "none";
                };
              }
            ];
          };
        };
        networking.nftables.enable = lib.mkDefault true;
        # With br_netfilter loaded (Incus's NixOS module loads it), bridged packets also run
        # through the host's inet chains, where conntrack marks a DHCP request invalid and the
        # firewall drops it, so a computer gets no address. Incus filters with its own nftables
        # bridge rules and does not need it. In a container the host's setting applies.
        boot.kernel.sysctl = lib.mkIf (!config.boot.isContainer) {
          "net.bridge.bridge-nf-call-iptables" = 0;
          "net.bridge.bridge-nf-call-ip6tables" = 0;
          "net.bridge.bridge-nf-call-arptables" = 0;
        };
        # DHCP and DNS from the bridge. Without them a computer gets no address.
        networking.firewall.interfaces.${bridgeName} = {
          allowedUDPPorts = [
            53
            67
          ];
          allowedTCPPorts = [ 53 ];
        };

        systemd.services.rakazo-incus-setup = {
          description = "Set up the restricted Incus project, ACL and certificate for Rakazo";
          wantedBy = [ "multi-user.target" ];
          wants = [ "incus-preseed.service" ];
          requires = [ "incus.service" ];
          after = [
            "incus.service"
            "incus-preseed.service"
          ];
          before = [
            "rakazo-api.service"
            "rakazo-worker.service"
          ];
          restartTriggers = [
            aclFile
            projectFile
            profileFile
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe setup;
          };
        };
        systemd.services.rakazo-api = {
          requires = [ "rakazo-incus-setup.service" ];
          after = [ "rakazo-incus-setup.service" ];
        };
        systemd.services.rakazo-worker = {
          requires = [ "rakazo-incus-setup.service" ];
          after = [ "rakazo-incus-setup.service" ];
        };

        services.rakazo.server.settings = {
          INCUS_SANDBOX_URL = "https://${inc.address}";
          INCUS_SANDBOX_PROJECT = incusProject;
          INCUS_SANDBOX_COMPUTER_IMAGE = if ownImage then "incus-image://${computer.alias}" else inc.image;
          # A null cpus is no CPU cap, which upstream spells "none", as it did before.
          INCUS_SANDBOX_CPU_LIMIT = if cfg.computer.cpus == null then "none" else toString cfg.computer.cpus;
        }
        // lib.optionalAttrs (cfg.computer.memory != null) {
          INCUS_SANDBOX_MEMORY_LIMIT = incusMemory cfg.computer.memory;
        }
        // lib.optionalAttrs (cfg.computer.pidsLimit != null) {
          INCUS_SANDBOX_PROCESS_LIMIT = toString cfg.computer.pidsLimit;
        }
        // lib.optionalAttrs inc.homeMount { INCUS_SANDBOX_HOME_MOUNT = "true"; };

        services.rakazo.server.units = lib.genAttrs [ "api" "worker" ] (_: {
          credentials = {
            INCUS_SANDBOX_CLIENT_CERT = "${stateDir}/client.crt";
            INCUS_SANDBOX_CLIENT_KEY = "${stateDir}/client.key";
            INCUS_SANDBOX_SERVER_CERT = "${stateDir}/server.crt";
          };
        });
      }

      (lib.mkIf inc.homeMount {
        # The home mount maps host uid and gid 1000 to the computer image's own.
        users.users.rakazo.uid = imageUid;
        users.groups.rakazo.gid = imageUid;
        users.users.root.subUidRanges = [
          {
            startUid = imageUid;
            count = 1;
          }
        ];
        users.users.root.subGidRanges = [
          {
            startGid = imageUid;
            count = 1;
          }
        ];
        systemd.tmpfiles.rules = [ "d ${homes} 0700 rakazo rakazo -" ];
      })

      # In a systemd-nspawn container (a cluster app container): the kernel only lets a user
      # namespace mount proc and sysfs where a fully visible pair already exists, and nspawn
      # masks parts of /proc and mounts /sys read-only. Root keeps an unmasked pair aside.
      (lib.mkIf (config.boot.isContainer && !inc.userNamespace.enable) {
        systemd.services.incus-nesting-mounts = {
          description = "Unmasked proc and sysfs for Incus instances in this container";
          before = [
            "incus.service"
            "incus-startup.service"
          ];
          requiredBy = [ "incus.service" ];
          path = [ pkgs.util-linux ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          script = ''
            mkdir -p -m 0700 /run/incus-nesting
            mkdir -p /run/incus-nesting/proc /run/incus-nesting/sys
            mountpoint -q /run/incus-nesting/proc || mount -t proc proc /run/incus-nesting/proc
            mountpoint -q /run/incus-nesting/sys || mount -t sysfs sysfs /run/incus-nesting/sys
            mount -o remount,rw /run/incus-nesting/sys
          '';
        };
      })

      # In a user namespace: root here may not make those mounts, because the kernel would have
      # to show it a sysfs it has not been shown. The host mounts them (anywhere in this mount
      # namespace), after the container has started, so wait for them.
      (lib.mkIf inc.userNamespace.enable {
        systemd.services.incus-nesting-mounts = {
          description = "Wait for the host's unmasked proc and sysfs, for Incus instances in this container";
          before = [
            "incus.service"
            "incus-startup.service"
          ];
          requiredBy = [ "incus.service" ];
          path = [ pkgs.util-linux ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            TimeoutStartSec = 180;
          };
          # The kernel's own test, from a namespace nested as an instance's is.
          script = ''
            probe() {
              unshare --user --map-root-user --mount --net --pid --fork \
                ${pkgs.runtimeShell} -c 'mount -t proc proc /proc && mount -t sysfs sysfs /sys' 2>/dev/null
            }
            # And the cgroup files the kernel says a delegation has. With one of them missing,
            # LXC does not use the cgroup, and no computer has a memory or process limit.
            limits() {
              for file in $(cat /sys/kernel/cgroup/delegate); do
                [ ! -e "/sys/fs/cgroup/$file" ] || [ -w "/sys/fs/cgroup/$file" ] || return 1
              done
            }
            said=
            until probe && limits; do
              [ -n "$said" ] || echo "waiting for the host to mount an unmasked proc and sysfs in this container and delegate its cgroup"
              said=1
              sleep 0.5
            done
          '';
        };
        systemd.services.lxcfs.serviceConfig.ExecStart =
          lib.mkForce "${lxcfsNested}/bin/lxcfs /var/lib/lxcfs";
        # NixOS's Incus module gives root a billion ids from a million up, which this
        # namespace does not have.
        users.users.root = {
          subUidRanges = lib.mkForce (
            [
              {
                startUid = 65536;
                count = inc.userNamespace.idCount - 65536;
              }
            ]
            ++ lib.optional inc.homeMount {
              startUid = imageUid;
              count = 1;
            }
          );
          subGidRanges = lib.mkForce (
            [
              {
                startGid = 65536;
                count = inc.userNamespace.idCount - 65536;
              }
            ]
            ++ lib.optional inc.homeMount {
              startGid = imageUid;
              count = 1;
            }
          );
        };
      })

      {
        # Incus leaves its dnsmasq running, which has a process for each DNS query over TCP. One
        # whose computer went in the middle of a query waits for it, and SIGTERM does not end
        # it: the system, or the container Rakazo is in, then takes 90 s more to stop.
        systemd.services.rakazo-incus-leftovers = {
          description = "End what Incus leaves running, as the system stops";
          wantedBy = [ "multi-user.target" ];
          # Started before Incus, so stopped after it.
          before = [ "incus.service" ];
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.coreutils}/bin/true";
          };
          # Only as the system stops: at any other time the computers need it.
          preStop = ''
            left=/sys/fs/cgroup/system.slice/incus.service/cgroup.kill
            if [ "$(systemctl is-system-running)" = stopping ] && [ -e "$left" ]; then
              echo 1 > "$left"
            fi
          '';
        };
      }

      (lib.mkIf onZfs {
        systemd.services.incus.path = [ zfs ];
        systemd.services.rakazo-incus-storage = {
          description = "Incus's state on the dataset its storage pool is on";
          before = [
            "incus.socket"
            "incus.service"
            "incus-startup.service"
          ];
          requiredBy = [
            "incus.socket"
            "incus.service"
          ];
          unitConfig.DefaultDependencies = false;
          after = [ "local-fs.target" ];
          conflicts = [ "shutdown.target" ];
          path = [
            zfs
            pkgs.util-linux
          ];
          # Incus holds what is mounted here; a restart would take it away under it.
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            TimeoutStartSec = 180;
          };
          script = ''
            # In a container, the host delegates the dataset once this container has started.
            said=
            until zfs list -H -o name ${q inc.storage.dataset} >/dev/null 2>&1; do
              [ -n "$said" ] || echo "waiting for the dataset "${q inc.storage.dataset}
              said=1
              sleep 0.5
            done
            zfs list -H -o name ${q stateDataset} >/dev/null 2>&1 \
              || zfs create -o mountpoint=legacy ${q stateDataset}
            mkdir -p /var/lib/incus
            mountpoint -q /var/lib/incus \
              || mount -i -t zfs -o nodev,nosuid ${q stateDataset} /var/lib/incus
            # A pool without the database that names what is in it: a first start that did not
            # finish. Incus refuses a dataset that is not empty, so start over.
            if [ ! -e /var/lib/incus/database/global ] && zfs list -H -o name ${q poolDataset} >/dev/null 2>&1; then
              echo "no Incus database, but a storage pool: starting the pool over"
              zfs destroy -r ${q poolDataset}
            fi
          '';
        };
      })
    ]
  );
}
