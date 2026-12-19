# computers.provider = "docker": upstream's supervisor starts each bot's computer as a
# Docker container on this host, from the image pinned in image-lock.json.
{
  config,
  lib,
  pkgs,
  rakazoNix,
  ...
}:
let
  server = import ../../lib/server.nix { inherit config lib pkgs; };
  inherit (server)
    cfg
    computerImage
    computerRef
    manifest
    nodejs
    settingsEnv
    startTimeout
    supervisorPort
    supervisorUrl
    dataDir
    fileNamesOf
    secretsFor
    waitHttp
    ;
  inherit (lib) mkOption types;

  app = cfg.package;
  docker = config.virtualisation.docker.package;
  podman = config.virtualisation.podman;

  inherit (rakazoNix.inputs.nix-devops.lib.nixos) hardening;

  composeOnly = [ "RAKAZO_LOOPBACK_HOST" ];
  literals = lib.filterAttrs (
    n: v: v != null && !(builtins.elem n composeOnly)
  ) manifest.supervisor.environment;

  supervisorEnvironment =
    literals
    // {
      DATA_DIR = dataDir;
      SUPERVISOR_HOST = "127.0.0.1";
      SUPERVISOR_PORT = toString supervisorPort;
      # Upstream publishes the bot screens to the supervisor's network for Compose's web
      # container to join. Here the web server is a host process, so each screen is
      # published on loopback instead, which is what host-run supervisors use.
      SANDBOX_SCREEN_NETWORK = "published";
    }
    // lib.intersectAttrs manifest.supervisor.environment (settingsEnv cfg.settings);

  # Upstream's supervisor runs its TypeScript through tsx; the built package carries it.
  tsx = "${app}/infra/sandboxes/supervisor/node_modules/tsx/dist/cli.mjs";

  # Loads the pinned bot-computer image under the name the supervisor asks for, so bot
  # computers start without the supervisor pulling from the registry. It runs again
  # whenever the store path changes, and after every Docker prune (a prune with --all
  # deletes the image whenever no bot is running).
  rakazo-computer-image = pkgs.writeShellApplication {
    name = "rakazo-computer-image";
    runtimeInputs = [ docker ];
    text = ''
      ${docker}/bin/docker load -i ${cfg.images.computer}
      ${docker}/bin/docker image inspect ${lib.escapeShellArg computerRef} >/dev/null
    '';
  };

  # Bot computers may reach the internet, their own network and DNS, but not
  # this host or any private range. Addresses are matched, not interfaces:
  # the supervisor names networks at runtime, but they all come from the pool.
  # Accepting here never overrides Docker's own rules; dropping is final.
  computerFirewall = pkgs.writeText "rakazo-computers.nft" ''
    table inet rakazo-computers
    delete table inet rakazo-computers
    table inet rakazo-computers {
      set private {
        type ipv4_addr
        flags interval
        elements = { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8,
                     169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16, 224.0.0.0/3 }
      }
      chain input {
        type filter hook input priority filter - 5; policy accept;
        ip saddr ${cfg.computer.network.pool} meta l4proto { tcp, udp } th dport 53 accept
        ip saddr ${cfg.computer.network.pool} ct state new drop
      }
      chain forward {
        type filter hook forward priority filter - 5; policy accept;
        ip saddr != ${cfg.computer.network.pool} accept
        ct state established,related accept
        ip daddr ${cfg.computer.network.pool} accept
        meta l4proto { tcp, udp } th dport 53 accept
        ip daddr @private drop
      }
    }
  '';
in
{
  options.services.rakazo.server = {
    images.computer = mkOption {
      type = types.package;
      internal = true;
      default = pkgs.dockerTools.pullImage {
        imageName = computerImage.name;
        imageDigest = computerImage.digest;
        inherit (computerImage) hash;
        finalImageTag = computerImage.tag;
      };
      defaultText = lib.literalMD "the bot computer image pinned in `image-lock.json`, as a `dockerTools.pullImage` of its digest";
      description = ''
        The bot computer image tarball, loaded into Docker from the Nix store
        for the supervisor to start each bot's computer from. Override it with
        any image tarball (tests use this to swap in a tiny stand-in).
      '';
    };

    computer = {
      memory = mkOption {
        type = types.nullOr types.str;
        default = "1536m";
        example = "2g";
        description = ''
          Memory cap per bot computer, which also caps swap. Upstream's default
          is `2g`; this is lower so a few bots leave room on the workstation.
          `null` removes the cap.
        '';
      };
      cpus = mkOption {
        type = types.nullOr (types.either types.ints.positive (types.strMatching "[0-9]+([.][0-9]+)?"));
        default = 2;
        description = "CPU cores per bot computer: a whole number, or a decimal string such as \"1.5\" for a fraction. `null` removes the cap.";
      };
      pidsLimit = mkOption {
        type = types.nullOr types.ints.positive;
        default = 2048;
        description = "Process limit per bot computer. `null` removes the cap.";
      };
      network = {
        isolate = mkOption {
          type = types.bool;
          default = true;
          description = ''
            Block bot computers from this host and from private networks
            (LAN, Tailscale, link-local), while still letting them reach the
            internet and DNS. Bots browse on their own and read untrusted
            pages, so without this one could reach anything listening on the
            workstation or the LAN.
          '';
        };
        pool = mkOption {
          type = types.str;
          default = "172.30.0.0/16";
          description = ''
            Address range Docker hands out, in /24s, to every network created
            without an explicit subnet: the per-bot networks the supervisor
            makes. Isolation matches traffic by this range. It must not overlap
            your LAN.
          '';
        };
      };
    };

    dockerUsers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "alice" ];
      description = ''
        Users added to the `docker` group, to run `docker` by hand. The group is
        root-equivalent: its members can start privileged containers. The
        supervisor gets the group through its own unit, so it doesn't need this.
      '';
    };
  };

  config = lib.mkIf (cfg.enable && cfg.computers.provider == "docker") {
    # Bot computers run through Docker, which the supervisor drives. Podman's compat socket
    # would claim `docker` and /run/docker.sock, so it stays off here.
    virtualisation.podman.dockerCompat = lib.mkForce false;
    virtualisation.podman.dockerSocket.enable = lib.mkForce false;

    users.groups.docker.members = cfg.dockerUsers;

    virtualisation.docker = {
      enable = true;
      # Upstream's production daemon config, read from the pinned commit so
      # it moves with the lock: live restore, bounded local logs,
      # no-new-privileges by default, and kernel NAT instead of the
      # userland proxy.
      daemon.settings =
        lib.importJSON "${cfg.upstream}/infra/compose/docker-daemon.json"
        // lib.optionalAttrs cfg.computer.network.isolate {
          default-address-pools = [
            {
              base = cfg.computer.network.pool;
              size = 24;
            }
          ];
        };
      # Bot computers come from the pinned image in the Nix store, so Docker
      # keeps only what a running bot uses. Named volumes are never pruned.
      autoPrune = {
        enable = lib.mkDefault true;
        dates = lib.mkDefault "weekly";
        flags = lib.mkDefault [ "--all" ];
      };
    };

    systemd.targets.rakazo.wants = [ "rakazo-supervisor.service" ];

    systemd.services = {
      # api and worker start after the supervisor, when there is one.
      rakazo-api = {
        after = [ "rakazo-supervisor.service" ];
        wants = [ "rakazo-supervisor.service" ];
      };
      rakazo-worker = {
        after = [ "rakazo-supervisor.service" ];
        wants = [ "rakazo-supervisor.service" ];
      };
      rakazo-secrets-valid.before = [ "rakazo-supervisor.service" ];

      # Starts the bot computers. It needs Docker, the only root-equivalent part of the
      # stack, so it joins the docker group and nothing else gets that group.
      rakazo-supervisor = {
        description = "Rakazo sandbox supervisor (starts bot computers)";
        partOf = [ "rakazo.target" ];
        requires = [
          "docker.service"
          "rakazo-computer-image.service"
          "rakazo-secrets-valid.service"
        ];
        after = [
          "docker.service"
          "rakazo-computer-image.service"
          "rakazo-secrets-valid.service"
        ];
        environment = supervisorEnvironment;
        serviceConfig = {
          User = "rakazo";
          Group = "rakazo";
          SupplementaryGroups = [ "docker" ];
          WorkingDirectory = "${app}/infra/sandboxes/supervisor";
          ExecStartPost = "${waitHttp}/bin/rakazo-wait-http ${supervisorUrl}/health";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (startTimeout + 30)}s";
        }
        // hardening {
          readWritePaths = [ dataDir ];
          profiles = [ "jit" ];
          addressFamilies = hardening.defaultAddressFamilies ++ [ "AF_NETLINK" ];
        }
        // secretsFor "supervisor" (fileNamesOf "supervisor") "${nodejs}/bin/node ${tsx} src/index.ts";
      };

      rakazo-computer-image = {
        description = "Load the pinned bot-computer image under the name the supervisor asks for";
        partOf = [ "rakazo.target" ];
        wantedBy = [ "docker-prune.service" ];
        after = [
          "docker.service"
          "docker-prune.service"
        ];
        before = [ "rakazo-supervisor.service" ];
        # The unit cannot see /root (ProtectHome), where docker looks for its config.
        environment.DOCKER_CONFIG = "/var/empty";
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${rakazo-computer-image}/bin/rakazo-computer-image";
        }
        // hardening { };
      };

      rakazo-computer-firewall = lib.mkIf cfg.computer.network.isolate {
        description = "Keep Rakazo bot computers off this host and private networks";
        wantedBy = [
          "multi-user.target"
          "docker.service"
        ];
        before = [ "docker.service" ];
        reloadIfChanged = true;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.nftables}/bin/nft -f ${computerFirewall}";
          ExecReload = "${pkgs.nftables}/bin/nft -f ${computerFirewall}";
          ExecStop = "${pkgs.nftables}/bin/nft delete table inet rakazo-computers";
        }
        // hardening {
          capabilities = [ "CAP_NET_ADMIN" ];
          addressFamilies = [
            "AF_UNIX"
            "AF_NETLINK"
          ];
        };
      };
    };

    assertions = [
      # nixpkgs already rejects Podman's socket next to Docker, but its
      # message doesn't say who needs Docker. Name the option to flip instead.
      {
        assertion = !podman.dockerCompat && !podman.dockerSocket.enable;
        message = ''
          services.rakazo.server needs real Docker on /run/docker.sock, but
          virtualisation.podman.dockerCompat or dockerSocket.enable is back on.
          Something set it with mkForce or a higher priority; remove that, or
          disable services.rakazo.server.
        '';
      }
      {
        assertion =
          let
            m = builtins.match "[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/([0-9]+)" cfg.computer.network.pool;
          in
          m != null && lib.toInt (lib.head m) <= 24;
        message = ''
          services.rakazo.server.computer.network.pool must be an IPv4 range of /24
          or larger, such as "172.30.0.0/16": Docker splits it into one /24
          per bot network.
        '';
      }
    ];
  };
}
