{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.rakazo;
  podman = config.virtualisation.podman;
  docker = config.virtualisation.docker.package;
  inherit (lib) mkOption types;

  # The image lock: the upstream commit this repo pins, and for every image
  # the stack uses, its registry name, tag, content digest and the Nix hash
  # of the tarball `dockerTools.pullImage` fetches. rakazo-update writes it;
  # review it together with flake.lock.
  imageLock = lib.importJSON ../image-lock.json;

  imageFromLock =
    key:
    let
      entry = imageLock.images.${key};
    in
    pkgs.dockerTools.pullImage {
      imageName = entry.name;
      imageDigest = entry.digest;
      hash = entry.hash;
      finalImageTag = entry.tag;
    };

  secretsPath = if cfg.secretsFile == null then "${cfg.stateDir}/secrets.env" else cfg.secretsFile;
  # Upstream's api and worker load `env_file: .env` from the project
  # directory, so the settings and secrets are joined into this root-only file
  # before every start. It lives in stateDir, never the store.
  projectDir = "${cfg.stateDir}/compose";
  envFile = "${projectDir}/.env";
  # prepare writes the next env here; `up` moves it over envFile only once
  # the images it names are pulled, so a failed pull leaves .env matching
  # the containers that are still running.
  nextEnvFile = "${projectDir}/.env.next";
  webOrigin = "http://127.0.0.1:${toString cfg.webPort}";

  # Non-secret settings, in upstream's variable names. Secrets never go here:
  # this file is in the world-readable store.
  settings = {
    RAKAZO_IMAGE_TAG = cfg.imageTag;
    RAKAZO_COMPUTER_IMAGE_TAG = cfg.computerImageTag;
    RAKAZO_WEB_PORT = toString cfg.webPort;
    RAKAZO_API_PORT = toString cfg.apiPort;
    # Compose's defaults for these assume port 5173; follow webPort instead.
    BETTER_AUTH_URL = webOrigin;
    WEB_ORIGIN = webOrigin;
    API_URL = webOrigin;
    RAKAZO_COMPUTER_MEMORY = cfg.computer.memory;
    RAKAZO_COMPUTER_CPUS = toString cfg.computer.cpus;
    RAKAZO_COMPUTER_PIDS_LIMIT = toString cfg.computer.pidsLimit;
    SIGNUPS_ENABLED = lib.boolToString cfg.signups.enable;
    SIGNUP_ALLOWLIST = lib.concatStringsSep "," cfg.signups.allowlist;
  }
  // lib.optionalAttrs (cfg.localModels != null) {
    RAKAZO_LOCAL_MODELS = lib.concatStringsSep "," cfg.localModels.models;
    RAKAZO_LOCAL_MODELS_URL = cfg.localModels.url;
    RAKAZO_LOCAL_CONTEXT_WINDOW = toString cfg.localModels.contextWindow;
    RAKAZO_LOCAL_MAX_TOKENS = toString cfg.localModels.maxTokens;
    RAKAZO_LOCAL_VISION_MODELS = lib.concatStringsSep "," cfg.localModels.visionModels;
  }
  // cfg.extraSettings;

  settingsFile = pkgs.writeText "rakazo-settings.env" (
    lib.concatStrings (lib.mapAttrsToList (k: v: "${k}=${v}\n") settings)
  );

  rakazo-secrets = pkgs.callPackage ../pkgs/rakazo-secrets.nix { };
  beeper-bridge = pkgs.callPackage ../pkgs/beeper-bridge { };

  rakazo-check = pkgs.callPackage ../pkgs/rakazo-check.nix {
    inherit rakazo-secrets;
    inherit (cfg)
      webPort
      apiPort
      imageTag
      computerImageTag
      ;
    secretsFile = secretsPath;
    backupDir = if cfg.backup.enable then cfg.backup.dir else "";
  };

  composeWith =
    env:
    lib.escapeShellArgs (
      [
        "${docker}/bin/docker"
        "compose"
        "--project-name"
        "rakazo"
        "--project-directory"
        projectDir
        "--file"
        "${cfg.composeFile}"
      ]
      ++ lib.optionals cfg.computer.network.isolate [
        "--file"
        "${stackNetworks}"
      ]
      ++ [
        "--env-file"
        env
      ]
    );
  compose = composeWith envFile;

  # Upstream's stack networks get fixed subnets outside computer.network.pool,
  # so the api and worker keep reaching local models on the LAN while every
  # network the supervisor creates at runtime lands in the pool.
  stackNetworks = pkgs.writeText "rakazo-networks.yml" (
    builtins.toJSON {
      networks = {
        app.ipam.config = [ { subnet = "172.29.0.0/24"; } ];
        data.ipam.config = [ { subnet = "172.29.1.0/24"; } ];
      };
    }
  );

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

  # Validates (and, when the module manages them, first generates) the
  # secrets, then writes the next env file: settings, then secrets, then the
  # OpenRouter key read from its file.
  prepare = pkgs.writeShellApplication {
    name = "rakazo-prepare";
    runtimeInputs = [
      pkgs.coreutils
      rakazo-secrets
    ];
    text = ''
      rakazo-secrets ${
        if cfg.secretsFile == null then "generate" else "validate"
      } ${lib.escapeShellArg secretsPath}
      ${lib.optionalString (cfg.openrouterKeyFile != null) ''
        key=${lib.escapeShellArg cfg.openrouterKeyFile}
        [ -s "$key" ] || { echo "rakazo: openrouterKeyFile $key is missing or empty" >&2; exit 1; }
      ''}
      install -d -m 700 ${lib.escapeShellArg projectDir}
      tmp=$(mktemp ${lib.escapeShellArg projectDir}/.env.XXXXXX)
      trap 'rm -f "$tmp"' EXIT
      {
        cat ${settingsFile}
        cat ${lib.escapeShellArg secretsPath}
        echo
        ${lib.optionalString (cfg.openrouterKeyFile != null) ''
          printf 'OPENROUTER_API_KEY=%s\n' "$(tr -d '\r\n' <"$key")"
        ''}
      } >"$tmp"
      mv "$tmp" ${lib.escapeShellArg nextEnvFile}
      trap - EXIT
    '';
  };

  # Pull before touching anything, so a failed pull leaves the running stack
  # alone. Tags are commit-pinned, so images already present are never
  # re-pulled; a rollback starts from the local cache.
  up = pkgs.writeShellScript "rakazo-up" ''
    set -eu
    ${composeWith nextEnvFile} pull --policy missing --quiet
    mv ${lib.escapeShellArg nextEnvFile} ${lib.escapeShellArg envFile}
    # One deadline covers both waits below.
    deadline=$((SECONDS + ${toString cfg.startTimeout}))
    ${compose} up --detach --wait --wait-timeout ${toString cfg.startTimeout} --pull never
    # web has no health check, so --wait returns once it runs, a moment
    # before it serves. Report started only when the UI answers.
    while [ "$SECONDS" -lt "$deadline" ]; do
      ${pkgs.curl}/bin/curl -fsS -o /dev/null --max-time 5 ${webOrigin}/ 2>/dev/null && exit 0
      sleep 1
    done
    echo "rakazo: the web UI at ${webOrigin} did not answer within ${toString cfg.startTimeout}s" >&2
    exit 1
  '';

  wrapper = pkgs.writeShellApplication {
    name = "rakazo";
    text = ''
      if [ "$(id -u)" -ne 0 ]; then
        echo "rakazo needs root: Compose reads the secrets in ${secretsPath}." >&2
        echo "Run it with sudo, for example: sudo rakazo ''${*:-ps}" >&2
        exit 1
      fi
      # Use the env the running stack was started with. Only a stack that
      # was never started needs one written.
      if ! [ -e ${lib.escapeShellArg envFile} ]; then
        ${prepare}/bin/rakazo-prepare >&2
        mv ${lib.escapeShellArg nextEnvFile} ${lib.escapeShellArg envFile}
      fi
      exec ${compose} "$@"
    '';
  };

  backup = pkgs.writeShellApplication {
    name = "rakazo-backup";
    runtimeInputs = with pkgs; [
      coreutils
      findutils
      gnutar
      gzip
    ];
    text = ''
      dir=${lib.escapeShellArg cfg.backup.dir}
      stamp=$(date -u +%Y%m%dT%H%M%SZ)
      # Written under a dot name and renamed at the end, so a failure never
      # leaves something that looks like a finished backup.
      tmp="$dir/.partial-$stamp"
      trap 'rm -rf -- "$tmp"' EXIT
      find "$dir" -mindepth 1 -maxdepth 1 -name '.partial-*' -exec rm -rf -- {} +
      install -d -m 700 "$tmp"

      [ -e ${lib.escapeShellArg envFile} ] || {
        echo "rakazo-backup: ${envFile} is missing; start rakazo first" >&2
        exit 1
      }
      ${compose} exec -T postgres sh -c \
        'pg_dump --format=custom --no-owner --no-privileges -U "$POSTGRES_USER" "$POSTGRES_DB"' \
        >"$tmp/rakazo.dump"
      ${compose} exec -T postgres pg_restore --list <"$tmp/rakazo.dump" >/dev/null

      # Read the volume from the host: bot homes are root-only files that the
      # cap-dropped app containers can't read. The project name is fixed, so
      # the volume name is too.
      appdata=$(${docker}/bin/docker volume inspect rakazo_appdata --format '{{.Mountpoint}}')
      # Bots write while this runs; tar exits 1 for "file changed as we read
      # it", which still yields a usable archive. Only 2 is fatal.
      rc=0
      tar -czf "$tmp/appdata.tgz" --numeric-owner -C "$appdata" . || rc=$?
      if [ "$rc" -gt 1 ]; then
        echo "rakazo-backup: archiving $appdata failed (tar exit $rc)" >&2
        exit 1
      fi
      tar -tzf "$tmp/appdata.tgz" >/dev/null

      (cd "$tmp" && sha256sum rakazo.dump appdata.tgz >SHA256SUMS)
      chmod 600 "$tmp"/*
      mv "$tmp" "$dir/$stamp"
      trap - EXIT

      # -mtime +N matches N+1 or more whole days.
      find "$dir" -mindepth 1 -maxdepth 1 -type d -name '2*' -mtime "+$((${toString cfg.backup.keepDays} - 1))" \
        -exec rm -rf -- {} +
      echo "rakazo-backup: wrote $dir/$stamp"
    '';
  };

  rakazo-update = pkgs.callPackage ../pkgs/rakazo-update.nix { };

  absolutePath = types.addCheck types.str (lib.hasPrefix "/") // {
    description = "absolute path (as a string, so the file is not copied into the Nix store)";
  };
in
{
  options.services.rakazo = {
    enable = lib.mkEnableOption "Rakazo's published-images stack on real Docker";

    upstream = mkOption {
      type = types.attrs;
      description = ''
        Upstream Rakazo source at the pinned commit: a flake input with
        `outPath` and `rev`. The flake sets it from its `rakazo` input; move it
        with `rakazo-update`.
      '';
    };

    stateDir = mkOption {
      type = absolutePath;
      default = "/var/lib/rakazo";
      description = ''
        Holds the generated secrets file and the env file Compose reads. The
        database and app data live in Docker volumes (`rakazo_pgdata`,
        `rakazo_appdata`), not here.
      '';
    };

    imageTag = mkOption {
      type = types.str;
      default =
        if cfg.upstream ? rev then
          "sha-${cfg.upstream.rev}"
        else
          throw ''
            services.rakazo.upstream has no `rev` (a local checkout?), so the
            image tag can't be derived from it. Set services.rakazo.imageTag
            to a published tag such as "sha-<40-character commit>".
          '';
      defaultText = lib.literalExpression ''"sha-''${config.services.rakazo.upstream.rev}"'';
      description = ''
        Tag of `ghcr.io/elie222/rakazo/app`. Upstream tags every main build
        with its full commit, so the default runs exactly the locked commit.
        Never use `edge`: it moves with every merge.
      '';
    };

    computerImageTag = mkOption {
      type = types.str;
      default = cfg.imageTag;
      defaultText = lib.literalExpression "config.services.rakazo.imageTag";
      description = "Tag of `ghcr.io/elie222/rakazo/computer`, the bot desktop image.";
    };

    images = builtins.mapAttrs (
      key: _:
      mkOption {
        type = types.package;
        default = imageFromLock key;
        defaultText = lib.literalMD "the ${key} image pinned in `image-lock.json`, as a `dockerTools.pullImage` of its digest";
        description = ''
          The ${key} image tarball, loaded into Docker from the Nix store.
          Defaults to the image the lock pins; override with any image
          tarball (tests use this to swap in tiny stand-in images).
        '';
      }
    ) imageLock.images;

    composeFile = mkOption {
      type = types.either types.path types.str;
      default = "${cfg.upstream}/infra/compose/docker-compose.images.yml";
      defaultText = lib.literalExpression ''"''${config.services.rakazo.upstream}/infra/compose/docker-compose.images.yml"'';
      description = "Compose file to run. Defaults to upstream's published-images stack at the pinned commit.";
    };

    webPort = mkOption {
      type = types.port;
      default = 5173;
      description = "Port of the web UI. It is always bound to 127.0.0.1 only.";
    };

    apiPort = mkOption {
      type = types.port;
      default = 3100;
      description = "Port of the API (used by `rakazo-check`). Always bound to 127.0.0.1 only.";
    };

    startTimeout = mkOption {
      type = types.ints.positive;
      default = 300;
      description = ''
        Seconds a start or reload waits for every container to report healthy
        and the web UI to answer, before the unit is marked failed. Image
        pulls happen before this and aren't counted.
      '';
    };

    computer = {
      memory = mkOption {
        type = types.str;
        default = "1536m";
        example = "2g";
        description = ''
          Memory cap per bot computer, which also caps swap. Upstream's default
          is `2g`; this is lower so a few bots leave room on the workstation.
          `none` removes the cap.
        '';
      };
      cpus = mkOption {
        type = types.oneOf [
          types.ints.positive
          types.float
          types.str
        ];
        default = 2;
        description = "CPU cores per bot computer (fractions allowed). `none` removes the cap.";
      };
      pidsLimit = mkOption {
        type = types.either types.ints.positive types.str;
        default = 2048;
        description = "Process limit per bot computer. `none` removes the cap.";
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
            without an explicit subnet: in practice, the per-bot networks the
            supervisor makes. Isolation matches traffic by this range. It must
            not overlap your LAN or 172.29.0.0/23, which the stack's own
            networks use.
          '';
        };
      };
    };

    secretsFile = mkOption {
      type = types.nullOr absolutePath;
      default = null;
      example = "/run/secrets/rakazo.env";
      description = ''
        An env file you manage (for example with sops-nix or agenix) holding
        POSTGRES_PASSWORD, BETTER_AUTH_SECRET, ENCRYPTION_KEY (64 hex),
        SCREEN_PROXY_SECRET and SANDBOX_SUPERVISOR_TOKEN. It must be
        root-owned and mode 600. The module only checks it.

        When null, the module creates `''${stateDir}/secrets.env` on first
        start and fills in any missing secret, never changing one that is set.
      '';
    };

    openrouterKeyFile = mkOption {
      type = types.nullOr absolutePath;
      default = null;
      example = "/var/lib/rakazo/openrouter-key";
      description = ''
        File containing an OpenRouter API key, used as the deployment-wide
        default model. It is read when the service starts, so it never enters
        the Nix store. Keep it root-only.
      '';
    };

    localModels = mkOption {
      default = null;
      description = "An OpenAI-compatible server you run (Ollama, llama.cpp, LM Studio...) offered to every user.";
      type = types.nullOr (
        types.submodule {
          options = {
            models = mkOption {
              type = types.nonEmptyListOf types.str;
              example = [ "qwen3:4b" ];
              description = "Model ids the server offers.";
            };
            url = mkOption {
              type = types.str;
              example = "http://192.168.1.10:11434/v1";
              description = ''
                Base URL, as seen from inside the containers. 127.0.0.1 there
                is the container itself, so use an address of this machine
                that containers can reach, such as its LAN IP.
              '';
            };
            contextWindow = mkOption {
              type = types.ints.positive;
              default = 32768;
              description = "Context window of the models, in tokens.";
            };
            maxTokens = mkOption {
              type = types.ints.positive;
              default = 4096;
              description = "Maximum tokens per reply.";
            };
            visionModels = mkOption {
              type = types.listOf types.str;
              default = [ ];
              description = "Model ids from `models` that accept images (needed for screenshot tools).";
            };
          };
        }
      );
    };

    signups = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether new users may sign up. The first user to register becomes
          the deployment owner. Rakazo reads this only on the API's very first
          start and stores it; changing it later has no effect (use the admin
          settings in the UI instead).
        '';
      };
      allowlist = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [
          "you@example.com"
          "@example.com"
        ];
        description = ''
          Emails or `@domain`s allowed to sign up. Like `signups.enable`, it is
          only read on the API's first start. A non-empty list makes users
          verify their email, which needs SMTP, so leave it empty on a
          loopback-only install.
        '';
      };
    };

    extraSettings = mkOption {
      type = types.attrsOf types.str;
      default = { };
      example = {
        SANDBOX_IDLE_MS = "300000";
      };
      description = ''
        More non-secret upstream variables. They are written to the Nix store,
        so never put a key or password here.
      '';
    };

    dockerUsers = mkOption {
      type = types.listOf types.str;
      default = [ ];
      example = [ "alice" ];
      description = ''
        Users added to the `docker` group. The group is root-equivalent:
        its members can start privileged containers.
      '';
    };

    backup = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Daily local backups of the database and app data.";
      };
      dir = mkOption {
        type = absolutePath;
        default = "/var/backups/rakazo";
        description = "Where backups go, one timestamped root-only folder per run.";
      };
      keepDays = mkOption {
        type = types.ints.positive;
        default = 7;
        description = "Backups older than this many days are deleted.";
      };
    };

    beeperBridge = {
      enable = lib.mkEnableOption ''
        the read-only Beeper bridge: an MCP server on 127.0.0.1 that lets
        bots find and read Beeper chats, with no way to send, edit or delete.
        Get its Beeper token with `sudo beeper-bridge-login`, then give
        Rakazo an HTTPS address for it with `tailscale serve`
      '';
      port = mkOption {
        type = types.port;
        default = 23380;
        description = "Port on 127.0.0.1 the bridge listens on.";
      };
      beeperUrl = mkOption {
        type = types.str;
        default = "http://127.0.0.1:23373";
        description = "Beeper Desktop API on this machine. Beeper Desktop must be running.";
      };
      tokenFile = mkOption {
        type = absolutePath;
        default = "${cfg.stateDir}/beeper-token";
        defaultText = lib.literalExpression ''"''${config.services.rakazo.stateDir}/beeper-token"'';
        description = ''
          Beeper token with only the `read` scope, written by
          `sudo beeper-bridge-login <this path>`. The bridge refuses to start
          with any other scope, and waits (doesn't start) until the file exists.
        '';
      };
      keyFile = mkOption {
        type = absolutePath;
        default = "${cfg.stateDir}/beeper-bridge.key";
        defaultText = lib.literalExpression ''"''${config.services.rakazo.stateDir}/beeper-bridge.key"'';
        description = ''
          Key Rakazo must send to the bridge as `Authorization: Bearer <key>`.
          Generated on first start, root-only; paste it into Rakazo's MCP
          integration as the token.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Rakazo needs Docker Engine 26+ (API 1.45) for bot-home volume
    # subpaths; Podman's compat socket only speaks 1.44. Podman stays on for
    # distrobox, it just stops claiming `docker` and /run/docker.sock.
    virtualisation.podman.dockerCompat = lib.mkForce false;
    virtualisation.podman.dockerSocket.enable = lib.mkForce false;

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
      # Never prune: rollback relies on the previous images still being here.
      autoPrune.enable = lib.mkDefault false;
    };

    # The pinned images are fetched when the system is built, before anything
    # on the running system changes: a failed download fails the build. The
    # containers reference them once ticket 02 lands; until then they only
    # ride in the toplevel's closure.
    system.extraDependencies = lib.attrValues cfg.images;

    users.groups.docker.members = cfg.dockerUsers;

    environment.systemPackages = [
      rakazo-check
      wrapper
      rakazo-update
    ]
    ++ lib.optional cfg.beeperBridge.enable beeper-bridge;

    # 0755 so rakazo-check can see the secrets file's owner and mode without
    # root; the file itself is 0600.
    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 0755 root root -"
    ]
    ++ lib.optional cfg.backup.enable "d ${cfg.backup.dir} 0755 root root -";

    systemd.services.rakazo = {
      description = "Rakazo (published-images Docker Compose stack)";
      requires = [ "docker.service" ];
      wants = [ "network-online.target" ];
      after = [
        "docker.service"
        "network-online.target"
      ];
      wantedBy = [ "multi-user.target" ];
      # A new tag, setting or Compose file changes this unit's scripts. A
      # restart would run `down` first, so a failed pull would leave nothing
      # running; a reload pulls first and recreates only what changed.
      reloadIfChanged = true;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStartPre = "${prepare}/bin/rakazo-prepare";
        ExecStart = up;
        ExecReload = [
          "${prepare}/bin/rakazo-prepare"
          up
        ];
        # No -v: stopping never deletes the database or app data.
        ExecStop = "${compose} down";
        # Covers first-time image pulls (several GB) plus startTimeout.
        TimeoutStartSec = "30min";
        TimeoutStopSec = "5min";
      };
    };

    # Loaded before Docker so no bot starts unconfined, and reloaded (one
    # atomic replace) rather than restarted, so a rebuild never bounces
    # Docker. Wanted, not required, by Docker: turning isolation off must
    # not stop the daemon.
    systemd.services.rakazo-computer-firewall = lib.mkIf cfg.computer.network.isolate {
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
      };
    };

    # The key Rakazo presents to the bridge. Its own unit, because
    # LoadCredential needs the file before the bridge starts.
    systemd.services.beeper-bridge-key = lib.mkIf cfg.beeperBridge.enable {
      description = "Create the key Rakazo uses to reach the Beeper bridge";
      unitConfig.ConditionPathExists = "!${cfg.beeperBridge.keyFile}";
      serviceConfig = {
        Type = "oneshot";
        UMask = "0077";
      };
      script = ''
        ${pkgs.coreutils}/bin/head -c 32 /dev/urandom | ${pkgs.coreutils}/bin/base64 -w0 \
          | ${pkgs.coreutils}/bin/tr -d '=+/' >${lib.escapeShellArg cfg.beeperBridge.keyFile}
      '';
    };

    # Only needs loopback: Beeper on 127.0.0.1, and `tailscale serve`
    # proxying in from 127.0.0.1. Keeps retrying while Beeper Desktop isn't
    # running, but stops for good on a token with more than read scope.
    systemd.services.beeper-bridge = lib.mkIf cfg.beeperBridge.enable {
      description = "Read-only Beeper bridge for Rakazo bots";
      wantedBy = [ "multi-user.target" ];
      requires = [ "beeper-bridge-key.service" ];
      after = [
        "beeper-bridge-key.service"
        "network.target"
      ];
      unitConfig = {
        ConditionPathExists = cfg.beeperBridge.tokenFile;
        StartLimitIntervalSec = 0;
      };
      environment = {
        BEEPER_BASE_URL = cfg.beeperBridge.beeperUrl;
        BRIDGE_HOST = "127.0.0.1";
        BRIDGE_PORT = toString cfg.beeperBridge.port;
      };
      serviceConfig = {
        ExecStart = lib.getExe beeper-bridge;
        LoadCredential = [
          "beeper-token:${cfg.beeperBridge.tokenFile}"
          "bridge-key:${cfg.beeperBridge.keyFile}"
        ];
        Restart = "on-failure";
        RestartSec = 30;
        RestartPreventExitStatus = 3;
        DynamicUser = true;
        IPAddressAllow = "localhost";
        IPAddressDeny = "any";
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        LockPersonality = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
      };
    };

    systemd.services.rakazo-backup = lib.mkIf cfg.backup.enable {
      description = "Back up Rakazo's database and app data";
      after = [ "rakazo.service" ];
      serviceConfig = {
        Type = "oneshot";
        UMask = "0077";
        ExecStart = "${backup}/bin/rakazo-backup";
      };
    };

    systemd.timers.rakazo-backup = lib.mkIf cfg.backup.enable {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        Persistent = true;
        RandomizedDelaySec = "30min";
      };
    };

    assertions = [
      # nixpkgs already rejects Podman's socket next to Docker, but its
      # message doesn't say who needs Docker. Name the option to flip instead.
      {
        assertion = !podman.dockerCompat && !podman.dockerSocket.enable;
        message = ''
          services.rakazo needs real Docker on /run/docker.sock, but
          virtualisation.podman.dockerCompat or dockerSocket.enable is back on.
          Something set it with mkForce or a higher priority; remove that, or
          disable services.rakazo.
        '';
      }
      {
        assertion = !(cfg.upstream ? rev) || cfg.upstream.rev == imageLock.rev;
        message = ''
          services.rakazo: the image lock is at commit ${imageLock.rev} but
          services.rakazo.upstream is at ${cfg.upstream.rev or "(no rev)"}. The Compose
          translation and the pinned images must come from the same commit:
          run rakazo-update in this repo to move both together, or point
          services.rakazo.upstream at the commit image-lock.json records.
        '';
      }
      {
        assertion =
          let
            m = builtins.match "[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+/([0-9]+)" cfg.computer.network.pool;
          in
          m != null && lib.toInt (lib.head m) <= 24;
        message = ''
          services.rakazo.computer.network.pool must be an IPv4 range of /24
          or larger, such as "172.30.0.0/16": Docker splits it into one /24
          per bot network.
        '';
      }
      {
        assertion = cfg.imageTag != "edge" && cfg.computerImageTag != "edge";
        message = ''
          services.rakazo: the `edge` tag moves with every upstream merge, so a
          restart could run different code. Use a `sha-<commit>` tag.
        '';
      }
      {
        assertion = lib.all (v: !(lib.hasInfix "\n" v)) (lib.attrValues settings);
        message = "services.rakazo: a setting contains a newline, which the env file can't hold.";
      }
      {
        assertion =
          cfg.openrouterKeyFile == null || !(lib.hasPrefix builtins.storeDir cfg.openrouterKeyFile);
        message = "services.rakazo.openrouterKeyFile is in the Nix store, which every user can read.";
      }
    ];
  };
}
