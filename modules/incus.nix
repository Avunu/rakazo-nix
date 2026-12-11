# computers.provider = "incus": bot computers as unprivileged Incus instances on this host,
# reached over https on loopback with a certificate that can only use one restricted project.
#
# Three parts:
#   - NixOS's own `virtualisation.incus` with a preseed for the storage pool and the bot bridge;
#   - a oneshot (rakazo-incus-setup) that sets up what a preseed cannot: the network ACL, the
#     restricted project and its profile, and the provider's client certificate;
#   - what the API and worker read: environment and credentials through `units.*`.
#
# Host requirements (devices, kernel modules, sysctls, CAP_BPF) are in
# docs/production/computers.md.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkOption types;
  server = import ../lib/server.nix { inherit config lib pkgs; };
  inherit (server) cfg dataDir computerImage;
  inc = cfg.computers.incus;
  active = cfg.enable && cfg.computers.provider == "incus";

  incus = config.virtualisation.incus.package;
  homes = "${dataDir}/homes";
  stateDir = "/var/lib/rakazo-incus";
  # The computer image's user. The home mount, the project's id map and the host's subuid
  # range all have to name this one id.
  imageUid = 1000;
  screenPort = 6100;

  bridgeAddress = lib.head (lib.splitString "/" inc.bridge.address);

  # Docker-style sizes ("1536m", "2g") as Incus writes them.
  incusMemory =
    value:
    let
      m = builtins.match "([0-9]+)([kKmMgG]?)[bB]?" value;
    in
    if m == null then
      throw "services.rakazo-nix.computer.memory = \"${value}\" is not a size such as 1536m or 2g"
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

  imageRegistry =
    let
      parts = lib.splitString "/" inc.image;
    in
    if lib.length parts > 1 then lib.head parts else "docker.io";

  project = {
    description = "Rakazo bot computers";
    config = {
      "features.images" = "true";
      "features.profiles" = "true";
      restricted = "true";
      "restricted.networks.access" = inc.bridge.name;
      "restricted.images.servers" = imageRegistry;
      "limits.containers" = toString inc.maxComputers;
    }
    // lib.optionalAttrs inc.homeMount {
      "restricted.devices.disk" = "allow";
      "restricted.devices.disk.paths" = homes;
      "restricted.idmap.uid" = toString imageUid;
      "restricted.idmap.gid" = toString imageUid;
    };
  };

  profile = {
    description = "Rakazo bot computers";
    # No /dev/incus: a bot has no use for the host's guest API.
    config."security.guestapi" = "false";
    devices = {
      root = {
        type = "disk";
        path = "/";
        pool = inc.storagePool;
      };
      eth0 = {
        type = "nic";
        name = "eth0";
        network = inc.bridge.name;
        "security.acls" = inc.network.acl;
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
    ];
    text = ''
      incus admin waitready --timeout=120

      # The network ACL that keeps computers off private, tailnet and host addresses.
      incus network acl show ${q inc.network.acl} >/dev/null 2>&1 \
        || incus network acl create ${q inc.network.acl}
      incus network acl edit ${q inc.network.acl} <${aclFile}

      # The project, and its own default profile (a restricted project cannot share one).
      incus project show ${q inc.project} >/dev/null 2>&1 || incus project create ${q inc.project}
      incus project edit ${q inc.project} <${projectFile}
      incus profile edit default --project ${q inc.project} <${profileFile}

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
        && grep -qx -- '- ${inc.project}' <<<"$trusted"; }; then
        [ -z "$trusted" ] || incus config trust remove "$fingerprint"
        incus config trust add-certificate ${stateDir}/client.crt --restricted \
          --projects ${q inc.project} --name rakazo
      fi
      # The server's own certificate, which the provider trusts exactly.
      install -m 0600 /var/lib/incus/server.crt ${stateDir}/server.crt
    '';
  };
in
{
  options.services.rakazo-nix.computers.incus = {
    project = mkOption {
      type = types.str;
      default = "rakazo";
      description = "The restricted Incus project the computers live in.";
    };
    image = mkOption {
      type = types.str;
      default = "${computerImage.name}@${computerImage.digest}";
      defaultText = lib.literalMD "the pinned computer image of `image-lock.json`, by digest";
      example = "ghcr.io/example/rakazo/computer:v1";
      description = ''
        The bot computer image, which Incus pulls from its https registry for the first
        computer. Defaults to the release the server is pinned to, by digest: the image and the
        server must come from the same release.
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
        The `dir` storage pool for computers' root disks, under /var/lib/incus. Put that on
        local storage. Never give a nested Incus a ZFS device: it exposes the host's pools.
      '';
    };
    maxComputers = mkOption {
      type = types.ints.positive;
      default = 8;
      description = ''
        Most computers the project may hold at once. A `dir` pool has no disk quota per
        computer, so this and the memory limit are the budget.
      '';
    };
    homeMount = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Mount the server's copy of each bot's home into its computer (carried patch 0002)
        instead of copying files in and out. Makes the `rakazo` user uid ${toString imageUid},
        which the computer image's user maps to. Put ${homes} on a filesystem with a quota,
        mounted nosuid and nodev: workspace size limits no longer apply to a mounted home.
      '';
    };
    bridge = {
      name = mkOption {
        type = types.strMatching "[a-z][a-z0-9]{0,14}";
        default = "rakazo0";
        description = "The bridge computers attach to.";
      };
      address = mkOption {
        type = types.str;
        default = "10.77.0.1/24";
        description = "The bridge's IPv4 address and prefix. Computers get the rest by DHCP.";
      };
    };
    network = {
      acl = mkOption {
        type = types.str;
        default = "rakazo-computers";
        description = "Name of the network ACL on each computer's NIC.";
      };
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
        assertions = [
          {
            assertion = lib.hasInfix "/" inc.image;
            message = ''
              services.rakazo-nix.computers.incus.image must name a registry, such as
              ghcr.io/example/computer@sha256:...: Incus pulls it over https.
            '';
          }
          {
            assertion = cfg.computer.memory != "none" && cfg.computer.pidsLimit != "none";
            message = ''
              computers.provider = "incus" needs computer.memory and computer.pidsLimit set:
              upstream's provider falls back to its own limits when they are empty.
            '';
          }
        ];

        virtualisation.incus = {
          enable = true;
          preseed = {
            config."core.https_address" = inc.address;
            storage_pools = [
              {
                name = inc.storagePool;
                driver = "dir";
              }
            ];
            networks = [
              {
                name = inc.bridge.name;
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
        networking.firewall.interfaces.${inc.bridge.name} = {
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

        services.rakazo-nix.units =
          let
            provider = {
              environment = {
                INCUS_SANDBOX_URL = "https://${inc.address}";
                INCUS_SANDBOX_PROJECT = inc.project;
                INCUS_SANDBOX_COMPUTER_IMAGE = inc.image;
                INCUS_SANDBOX_CPU_LIMIT = toString cfg.computer.cpus;
                INCUS_SANDBOX_MEMORY_LIMIT = incusMemory cfg.computer.memory;
                INCUS_SANDBOX_PROCESS_LIMIT = toString cfg.computer.pidsLimit;
              }
              // lib.optionalAttrs inc.homeMount { INCUS_SANDBOX_HOME_MOUNT = "true"; };
              credentials = {
                INCUS_SANDBOX_CLIENT_CERT = "${stateDir}/client.crt";
                INCUS_SANDBOX_CLIENT_KEY = "${stateDir}/client.key";
                INCUS_SANDBOX_SERVER_CERT = "${stateDir}/server.crt";
              };
            };
          in
          {
            api = provider;
            worker = provider;
          };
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
      (lib.mkIf config.boot.isContainer {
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
    ]
  );
}
