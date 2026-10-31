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

  # The image reference `<name>:<tag>` for a lock key: what `docker load`
  # names the image, so the loaded image and the container agree.
  imageRef =
    key:
    let
      l = imageLock.images.${key};
    in
    "${l.name}:${l.tag}";

  # The Compose-to-Nix translation, one entry per long-running service. The
  # containers below are built from this and nothing else; see
  # modules/manifest.nix for the shape and the drift check's role.
  fullManifest = import ./manifest.nix {
    inherit (cfg) webPort apiPort;
    computerMemory = cfg.computer.memory;
    computerCpus = toString cfg.computer.cpus;
    computerPidsLimit = toString cfg.computer.pidsLimit;
    appTag = imageLock.images.app.tag;
  };
  services = builtins.removeAttrs fullManifest [ "ignored" "topLevel" ];

  secretsPath = if cfg.secretsFile == null then "${cfg.stateDir}/secrets.env" else cfg.secretsFile;
  # Values that combine secrets (DATABASE_URL, built from the Postgres
  # password) and the OpenRouter key can't be built in the store: rakazo-env
  # derives them at start into this root-only runtime file.
  derivedEnvFile = "/run/rakazo/derived.env";
  webOrigin = "http://127.0.0.1:${toString cfg.webPort}";

  # Non-secret settings, in upstream's variable names. They reach the
  # containers that upstream gave `env_file: .env` (api and worker); secrets
  # never go here: this file is in the world-readable store.
  settings =
    {
      RAKAZO_WEB_PORT = toString cfg.webPort;
      RAKAZO_API_PORT = toString cfg.apiPort;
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

  rakazo-secrets = pkgs.callPackage ../pkgs/rakazo-secrets.nix { };
  beeper-bridge = pkgs.callPackage ../pkgs/beeper-bridge { };
  lifeos-bridge = pkgs.callPackage ../pkgs/lifeos-bridge { };

  # Validates (and, when the module manages them, first generates) the
  # secrets, then derives the values that combine secrets into a root-only
  # runtime file: DATABASE_URL (from the Postgres password) and the
  # OpenRouter key when `openrouterKeyFile` is set.
  rakazo-env = pkgs.writeShellApplication {
    name = "rakazo-env";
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
      value() { sed -n "s/^$1=//p" ${lib.escapeShellArg secretsPath} | tail -n 1; }
      postgres_user=$(value POSTGRES_USER); postgres_user=''${postgres_user:-rakazo}
      postgres_db=$(value POSTGRES_DB); postgres_db=''${postgres_db:-rakazo}
      {
        printf 'DATABASE_URL=postgres://%s:%s@postgres:5432/%s\n' \
          "$postgres_user" "$(value POSTGRES_PASSWORD)" "$postgres_db"
        ${lib.optionalString (cfg.openrouterKeyFile != null) ''
          printf 'OPENROUTER_API_KEY=%s\n' "$(tr -d '\r\n' <"$key")"
        ''}
      } > ${lib.escapeShellArg derivedEnvFile}
      chmod 600 ${lib.escapeShellArg derivedEnvFile}
    '';
  };

  # Makes sure the stack's networks exist with upstream's fixed subnets,
  # outside computer.network.pool. An existing network is reused only when
  # its subnet and internal flag match; otherwise it fails with a message,
  # so a mismatched network never silently reroutes the stack.
  rakazo-networks = pkgs.writeShellApplication {
    name = "rakazo-networks";
    runtimeInputs = [ docker ];
    text = ''
      ensure() {
        name=$1 subnet=$2 internal=$3
        if ${docker}/bin/docker network inspect "$name" >/dev/null 2>&1; then
          actual=$(${docker}/bin/docker network inspect "$name" \
            --format 'subnet={{range .IPAM.Config}}{{.Subnet}}{{end}} internal={{.Internal}}')
          want="subnet=$subnet internal=$internal"
          if [ "$actual" = "$want" ]; then
            echo "rakazo-networks: reusing $name ($actual)"
          else
            echo "rakazo-networks: network $name exists as $actual, not $want" >&2
            echo "  next: fix or remove it (docker network inspect $name); the stack's" >&2
            echo "  fixed subnets must not change, bot isolation depends on them" >&2
            exit 1
          fi
        elif [ "$internal" = true ]; then
          ${docker}/bin/docker network create --internal --subnet "$subnet" "$name"
        else
          ${docker}/bin/docker network create --subnet "$subnet" "$name"
        fi
      }
      ensure rakazo_app 172.29.0.0/24 false
      ensure rakazo_data 172.29.1.0/24 true
    '';
  };

  # Loads the pinned computer image under the tag the supervisor asks for,
  # so bot computers start without the supervisor pulling from the registry.
  # It runs again whenever the store path changes, and after every Docker
  # prune (a prune with --all deletes the image whenever no bot is running).
  rakazo-computer-image = pkgs.writeShellApplication {
    name = "rakazo-computer-image";
    runtimeInputs = [ docker ];
    text = ''
      ${docker}/bin/docker load -i ${cfg.images.computer}
      ${docker}/bin/docker image inspect ${lib.escapeShellArg (imageRef "computer")} >/dev/null
    '';
  };

  # Four containers share the app image; four concurrent `docker load` of one
  # image cancel each other, so it is loaded once here and the containers
  # start only after it.
  rakazo-images = pkgs.writeShellApplication {
    name = "rakazo-images";
    runtimeInputs = [ docker ];
    text = ''
      ${docker}/bin/docker load -i ${cfg.images.app}
    '';
  };

  # A container's unit counts as started only once Docker reports the
  # container healthy: the wait runs as ExecStartPost, inside the start job,
  # so dependents that order after the unit start only after the wait. It
  # fails the unit on unhealthy or on the deadline, instead of hanging the
  # switch.
  waitHealthy = pkgs.writeShellApplication {
    name = "rakazo-wait-healthy";
    runtimeInputs = [ docker ];
    text = ''
      container=$1
      deadline=$((SECONDS + ${toString cfg.startTimeout}))
      while :; do
        status=$(${docker}/bin/docker inspect -f '{{.State.Health.Status}}' "$container" 2>/dev/null) || status=unknown
        case $status in
          healthy) exit 0 ;;
          unhealthy)
            echo "rakazo: $container is unhealthy; read 'sudo rakazo logs $container'" >&2
            exit 1
            ;;
        esac
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "rakazo: $container did not become healthy within ${toString cfg.startTimeout}s" >&2
          exit 1
        fi
        sleep 1
      done
    '';
  };

  # The web image has no health check upstream, so the unit waits for the UI
  # to answer on loopback instead.
  waitWeb = pkgs.writeShellApplication {
    name = "rakazo-wait-web";
    runtimeInputs = [ docker pkgs.curl ];
    text = ''
      deadline=$((SECONDS + ${toString cfg.startTimeout}))
      while :; do
        ${pkgs.curl}/bin/curl -fsS -o /dev/null --max-time 5 ${webOrigin}/ 2>/dev/null && exit 0
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "rakazo: the web UI at ${webOrigin} did not answer within ${toString cfg.startTimeout}s" >&2
          exit 1
        fi
        sleep 1
      done
    '';
  };

  # Ordered after every container (see rakazo-ready.service), so by the time
  # this runs each container's own start job, including its health wait, has
  # already finished one way or the other. It only checks; it never orders
  # against the containers itself, so this is the one thing rakazo.target
  # requires, and a routine restart of a single container never touches it.
  rakazoReady = pkgs.writeShellApplication {
    name = "rakazo-ready";
    runtimeInputs = [ pkgs.systemd ];
    text = lib.concatMapStringsSep "\n" (
      service:
      ''
        systemctl is-active --quiet docker-rakazo-${service}.service || {
          echo "rakazo: docker-rakazo-${service}.service is not active" >&2
          exit 1
        }''
    ) (lib.attrNames services);
  };

  # Upstream's `data-init`: a one-time chown of the appdata volume, so bot
  # homes stay writable. Runs in a throwaway container from the locked
  # busybox image before the supervisor starts.
  appdataChown = pkgs.writeShellApplication {
    name = "rakazo-appdata-chown";
    runtimeInputs = [ docker ];
    text = ''
      ${docker}/bin/docker load -i ${cfg.images.busybox}
      ${docker}/bin/docker run --rm --network none --pull never \
        -v rakazo_appdata:/data ${lib.escapeShellArg (imageRef "busybox")} \
        chown -R 1000:1000 /data
    '';
  };

  rakazo-check = pkgs.callPackage ../pkgs/rakazo-check.nix {
    inherit rakazo-secrets;
    inherit (cfg)
      webPort
      apiPort
      ;
    expectedImages = pkgs.callPackage ../pkgs/expected-images.nix { } {
      containers = lib.mapAttrs (_: entry: entry.image) services;
      images = cfg.images;
      lock = imageLock.images;
    };
    secretsFile = secretsPath;
    backupDir = if cfg.backup.enable then cfg.backup.dir else "";
    beeperBridgeUrl = if cfg.beeperBridge.enable then "http://127.0.0.1:${toString cfg.beeperBridge.port}" else "";
    beeperBridgeKeyFile = cfg.beeperBridge.keyFile;
    beeperTokenFile = cfg.beeperBridge.tokenFile;
    beeperUrl = cfg.beeperBridge.beeperUrl;
    beeperDesktopService = cfg.beeperBridge.desktop.enable;
    beeperDesktopUser = cfg.beeperBridge.desktop.user;
  };

  # `rakazo ps`, `logs <service>` and `exec <service> …` map service names to
  # the `rakazo-<service>` containers. Anything else prints usage.
  wrapper = pkgs.writeShellApplication {
    name = "rakazo";
    runtimeInputs = [ docker ];
    text = ''
      usage() {
        cat >&2 <<'EOF'
      usage: rakazo ps
             rakazo logs [-f] <service>
             rakazo exec <service> <command> [args...]
      services: postgres supervisor api worker web
      EOF
      }
      if [ "$(id -u)" -ne 0 ]; then
        echo "rakazo needs root: it talks to Docker with the stack's powers." >&2
        echo "Run it with sudo, for example: sudo rakazo ''${*:-ps}" >&2
        exit 1
      fi
      case ''${1:-ps} in
        ps)
          exec docker ps -a --filter name=rakazo- --format '{{.Names}}\t{{.Image}}\t{{.Status}}'
          ;;
        logs)
          shift
          follow=""
          if [ "''${1:-}" = "-f" ]; then follow=-f; shift; fi
          [ $# -ge 1 ] || { usage; exit 2; }
          service=$1; shift
          exec docker logs ''${follow:+"$follow"} rakazo-"$service" "$@"
          ;;
        exec)
          shift
          flags=()
          while [ $# -gt 0 ] && [ "''${1#-}" != "$1" ]; do flags+=("$1"); shift; done
          [ $# -ge 1 ] || { usage; exit 2; }
          service=$1; shift
          exec docker exec "''${flags[@]}" rakazo-"$service" "$@"
          ;;
        *)
          usage
          exit 2
          ;;
      esac
    '';
  };

  backup = pkgs.writeShellApplication {
    name = "rakazo-backup";
    runtimeInputs = [
      docker
    ]
    ++ (with pkgs; [
      coreutils
      findutils
      gnutar
      gzip
    ]);
    text = ''
      dir=${lib.escapeShellArg cfg.backup.dir}
      stamp=$(date -u +%Y%m%dT%H%M%SZ)
      # Written under a dot name and renamed at the end, so a failure never
      # leaves something that looks like a finished backup.
      tmp="$dir/.partial-$stamp"
      trap 'rm -rf -- "$tmp"' EXIT
      find "$dir" -mindepth 1 -maxdepth 1 -name '.partial-*' -exec rm -rf -- {} +
      install -d -m 700 "$tmp"

      docker exec rakazo-postgres sh -c \
        'pg_dump --format=custom --no-owner --no-privileges -U "$POSTGRES_USER" "$POSTGRES_DB"' \
        >"$tmp/rakazo.dump"
      docker exec -i rakazo-postgres pg_restore --list <"$tmp/rakazo.dump" >/dev/null

      # Read the volume from the host: bot homes are root-only files that the
      # cap-dropped app containers can't read. The module fixes the volume
      # name, so the backup always reads the stack's data.
      appdata=$(docker volume inspect rakazo_appdata --format '{{.Mountpoint}}')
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
  imports = [
    (lib.mkRemovedOptionModule [ "services" "rakazo" "composeFile" ] ''
      The stack is now declared as `virtualisation.oci-containers` entries built
      from the service manifest (modules/manifest.nix); the images are pinned by
      digest in the image lock (image-lock.json) and held by
      `services.rakazo.images`. Nothing reads a Compose file at runtime any more.
    '')
    (lib.mkRemovedOptionModule [ "services" "rakazo" "imageTag" ] ''
      Images are pinned by digest, not by tag: see the image lock
      (image-lock.json) and the `services.rakazo.images.*` options, which hold
      each image as a package.
    '')
    (lib.mkRemovedOptionModule [ "services" "rakazo" "computerImageTag" ] ''
      Images are pinned by digest, not by tag: see the image lock
      (image-lock.json) and `services.rakazo.images.computer`.
    '')
  ];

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
        Holds the generated secrets file and generated runtime files. The
        database and app data live in Docker volumes (`rakazo_pgdata`,
        `rakazo_appdata`), not here.
      '';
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
        Seconds a container unit waits for its health check (and the web unit
        for the UI's answer) before systemd marks it failed. Ticket 03 wires
        the waits; this bounds them.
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
        More non-secret upstream variables, passed to the api and worker
        containers (upstream reads them from `.env`). A variable the
        manifest already sets on a container is overridden there too, so
        `RAKAZO_HOST` reaches web's host allowlist and `BETTER_AUTH_URL`
        replaces api's local default. They are written to the Nix store, so
        never put a key or password here.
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
      desktop = {
        enable = lib.mkEnableOption ''
          running Beeper Desktop as a user service in `user`'s graphical
          session, restarted if it stops, so the bridge always has something
          to read from. Started by hand from a launcher, Beeper dies with the
          desktop shell when a rebuild restarts it, and nothing brings it back.
          To quit it for real, `systemctl --user stop beeper-desktop`
        '';
        user = mkOption {
          type = types.nullOr types.str;
          default = null;
          example = "alice";
          description = "The user whose graphical session runs Beeper Desktop. Required with `desktop.enable`.";
        };
        package = lib.mkPackageOption pkgs "beeper" { };
      };
    };

    lifeosBridge = {
      enable = lib.mkEnableOption ''
        the read-only LifeOS bridge: an MCP server on 127.0.0.1 that lets bots
        read the LifeOS documents listed in `documents` and search Cortex
        memory, with no way to change anything. Everything it returns reaches
        Rakazo's model provider. Give Rakazo an HTTPS address for it with
        `tailscale serve`
      '';
      user = mkOption {
        type = types.str;
        example = "alice";
        description = "The user whose LifeOS it reads. It runs as this user, with their home read-only.";
      };
      root = mkOption {
        type = absolutePath;
        default = "${config.users.users.${cfg.lifeosBridge.user}.home}/.claude";
        defaultText = lib.literalExpression ''"''${config.users.users.<user>.home}/.claude"'';
        description = "The LifeOS install.";
      };
      documents = mkOption {
        type = types.listOf types.str;
        default = [
          "TELOS/TELOS.md"
          "TELOS/PRINCIPAL_TELOS.md"
          "TELOS/MISSION.md"
          "TELOS/GOALS.md"
          "TELOS/PROBLEMS.md"
          "TELOS/STRATEGIES.md"
          "TELOS/CHALLENGES.md"
          "TELOS/NARRATIVES.md"
          "TELOS/BELIEFS.md"
          "TELOS/WISDOM.md"
          "TELOS/BOOKS.md"
        ]
        ++ map (d: "TELOS/CURRENT_STATE/${d}.md") [ "SNAPSHOT" "CREATIVE" "FREEDOM" "HEALTH" "INFRASTRUCTURE" "MONEY" "RELATIONSHIPS" "RHYTHMS" ]
        ++ map (d: "TELOS/IDEAL_STATE/${d}.md") [ "CREATIVE" "FREEDOM" "HEALTH" "INFRASTRUCTURE" "MONEY" "RELATIONSHIPS" "RHYTHMS" ]
        ++ [
          "PRINCIPAL/PRINCIPAL_IDENTITY.md"
          "PRINCIPAL/RESUME.md"
          "PRINCIPAL/WRITINGSTYLE.md"
          "ABOUTME.md"
          "BASICINFO.md"
          "CONTACTS.md"
          "PROJECTS.md"
          "OUR_STORY.md"
          "OPINIONS.md"
          "TECHSTACKPREFERENCES.md"
        ]
        ++ map (d: "FINANCES/${d}.md") [ "FINANCES" "ACCOUNTS" "EXPENSES" "GOALS" "INCOME" "INVESTMENTS" "PLAN" "TAXES" ]
        ++ map (d: "HEALTH/${d}.md") [ "HEALTH" "CONDITIONS" "FITNESS" "MEDICATIONS" "METRICS" "NUTRITION" "PROVIDERS" ];
        description = ''
          Documents bots may read, relative to `LIFEOS/USER`; each is also its
          name in the bridge. Nothing else under the install can be read.
          Text inside `<private>…</private>` is never returned.
        '';
      };
      port = mkOption {
        type = types.port;
        default = 23381;
        description = "Port on 127.0.0.1 the bridge listens on.";
      };
      keyFile = mkOption {
        type = absolutePath;
        default = "${cfg.stateDir}/lifeos-bridge.key";
        defaultText = lib.literalExpression ''"''${config.services.rakazo.stateDir}/lifeos-bridge.key"'';
        description = ''
          Key Rakazo must send to the bridge as `Authorization: Bearer <key>`.
          Generated on first start, root-only; paste it into Rakazo's MCP
          integration as the token.
        '';
      };
      cortexCommand = mkOption {
        type = types.listOf types.str;
        default = [
          (lib.getExe pkgs.bun)
          "${cfg.lifeosBridge.root}/LIFEOS/TOOLS/Cortex.ts"
        ];
        defaultText = lib.literalExpression ''[ (lib.getExe pkgs.bun) "''${root}/LIFEOS/TOOLS/Cortex.ts" ]'';
        description = "How to run LifeOS's Cortex CLI. The bridge only runs its read-only commands.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Rakazo needs Docker Engine 26+ (API 1.45) for bot-home volume
    # subpaths; Podman's compat socket only speaks 1.44. Podman stays on for
    # distrobox, it just stops claiming `docker` and /run/docker.sock.
    virtualisation.podman.dockerCompat = lib.mkForce false;
    virtualisation.podman.dockerSocket.enable = lib.mkForce false;

    # Forced: the supervisor starts bot computers through the Docker socket,
    # so a host default of podman (my-workstation-module sets one) must lose.
    virtualisation.oci-containers.backend = lib.mkForce "docker";

    virtualisation.oci-containers.containers = lib.mapAttrs' (
      service: entry:
      {
        name = "rakazo-${service}";
        value = {
          image = imageRef entry.image;
          imageFile = cfg.images.${entry.image};
          # Images only ever come from the Nix store through `docker load`; a
          # failed load fails the unit rather than quietly downloading.
          pull = "never";
          autoStart = true;
          cmd = if entry.cmd == null then [ ] else entry.cmd;
          user = entry.user;
          # extraSettings override a variable the manifest already sets (web's
          # RAKAZO_HOST, api's BETTER_AUTH_URL), even in a container without
          # env_file, but add nothing new there.
          environment =
            let
              own = lib.filterAttrs (_: v: v != null) entry.environment;
            in
            (lib.optionalAttrs entry.env_file settings) // own // lib.intersectAttrs own cfg.extraSettings;
          environmentFiles =
            [ secretsPath ]
            ++ lib.optionals entry.env_file [ derivedEnvFile ];
          volumes = entry.volumes;
          ports = entry.ports;
          # The supervisor finds the web container by these Compose labels and
          # joins it to each bot's isolated network so it can proxy the screen.
          # Without them the bot screen stays black. "rakazo" matches the
          # rakazo_<name> network prefix Compose would have used.
          labels = {
            "com.docker.compose.project" = "rakazo";
            "com.docker.compose.service" = service;
          };
          dependsOn = map (s: "rakazo-${s}") (
            lib.filter (s: lib.elem s (lib.attrNames services)) (lib.attrNames entry.dependsOn)
          );
          extraOptions =
            lib.optionals entry.init [ "--init" ]
            ++ map (o: "--security-opt=${o}") entry.securityOptions
            ++ map (o: "--cap-drop=${o}") entry.capDrop
            ++ lib.optionals (entry.pidsLimit != null) [ "--pids-limit=${entry.pidsLimit}" ]
            ++ lib.optionals (entry.memLimit != null) [ "--memory=${entry.memLimit}" ]
            # Compose gives each container its service name as a DNS alias on
            # every network it joins; replicate that so upstream's service-name
            # URLs (http://api:3100, http://supervisor:7091) still resolve. A
            # plain --network-alias only reaches the first network listed, so
            # each network carries its own alias. The manifest uses Compose's
            # network names; the real networks are rakazo-networks' rakazo_<name>.
            ++ map (n: "--network=name=rakazo_${n},alias=${service}") entry.networks
            ++ lib.optionals (entry.healthcheck != null) [
              "--health-cmd=${entry.healthcheck.test}"
              "--health-interval=${entry.healthcheck.interval}"
              "--health-timeout=${entry.healthcheck.timeout}"
              "--health-retries=${toString entry.healthcheck.retries}"
            ];
        };
      }
    ) services;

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
      # Every generation's images live in the Nix store, so rollback no
      # longer needs Docker's cache and Docker keeps only what's in use.
      # Named volumes are never pruned (no --volumes).
      autoPrune = {
        enable = lib.mkDefault true;
        dates = lib.mkDefault "weekly";
        flags = lib.mkDefault [ "--all" ];
      };
    };

    # One target pulls in every Rakazo container, so
    # `systemctl start|stop|status rakazo.target` controls the whole stack.
    systemd.targets.rakazo = {
      description = "Rakazo's container stack";
      wantedBy = [ "multi-user.target" ];
      wants = [
        "rakazo-networks.service"
        "rakazo-env.service"
        "rakazo-computer-image.service"
        "rakazo-images.service"
      ];
      # rakazo-ready is the only hard (Requires) dependency: it checks every
      # container, so a container that fails to start fails the target's own
      # start job too, instead of the target quietly reporting active. A
      # direct Requires on the containers here (or a reverse one from them)
      # would make switch-to-configuration restart the whole target — and,
      # via each container's partOf, the whole stack — whenever it restarts
      # just one of them for a settings change. rakazo-ready's own unit never
      # changes on those switches, so it doesn't carry that along.
      requires = [ "rakazo-ready.service" ];
      after = [ "rakazo-ready.service" ];
      # Keep every container running until the target is active. Restart= 
      #never restries a unit that failed on a depedency, so after a boot
      #where api crashed (no DNS yet), web and worker stayed down for good.
      upholds = map (service: "docker-rakazo-${service}.service") (lib.attrNames services);
    };

    systemd.services = {
      rakazo-env = {
        description = "Validate or generate Rakazo's secrets and derive the runtime env";
        wantedBy = [ "rakazo.target" ];
        partOf = [ "rakazo.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          RuntimeDirectory = "rakazo";
          ExecStart = "${rakazo-env}/bin/rakazo-env";
        };
      };

      rakazo-networks = {
        description = "Create or reuse Rakazo's fixed-subnet networks";
        wantedBy = [ "rakazo.target" ];
        partOf = [ "rakazo.target" ];
        after = [ "docker.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${rakazo-networks}/bin/rakazo-networks";
        };
      };

      rakazo-computer-image = {
        description = "Load the pinned bot-computer image under the supervisor's tag";
        wantedBy = [
          "rakazo.target"
          "docker-prune.service"
        ];
        partOf = [ "rakazo.target" ];
        after = [
          "docker.service"
          "docker-prune.service"
        ];
        before = [ "docker-rakazo-supervisor.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${rakazo-computer-image}/bin/rakazo-computer-image";
        };
      };

      rakazo-images = {
        description = "Load Rakazo's images from the Nix store into Docker";
        wantedBy = [ "rakazo.target" ];
        partOf = [ "rakazo.target" ];
        after = [ "docker.service" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${rakazo-images}/bin/rakazo-images";
        };
      };

      rakazo-ready = {
        description = "Confirm every Rakazo container actually started";
        after = map (service: "docker-rakazo-${service}.service") (lib.attrNames services);
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${rakazoReady}/bin/rakazo-ready";
        };
      };
    }
    // builtins.listToAttrs (
      map (service: {
        name = "docker-rakazo-${service}";
        value = {
          wantedBy = lib.mkForce [ "rakazo.target" ];
          partOf = [ "rakazo.target" ];
          requires = [
            "rakazo-env.service"
            "rakazo-networks.service"
            "rakazo-images.service"
          ];
          # The app image's corepack downloads pnpm from npmjs.org on every
          # start. Started before DNS works, api crashed at boot and took web
          # and worker down with it as failed dependencies, never retried.
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "rakazo-env.service"
            "rakazo-networks.service"
            "rakazo-images.service"
          ]
          ++ lib.optionals (service == "supervisor") [ "rakazo-computer-image.service" ];
        }
        # Upstream's `data-init` chown, as the supervisor unit's preStart: bot
        # homes must be writable before the supervisor starts.
        // lib.optionalAttrs (service == "supervisor") {
          preStart = "${appdataChown}/bin/rakazo-appdata-chown";
        }
        # A container whose dependents need it healthy (postgres, supervisor,
        # api) waits inside its own start job: the unit counts as started only
        # once Docker reports the container healthy. The web unit waits for
        # the UI to answer. startTimeout bounds the wait, and the unit fails
        # instead of hanging the switch.
        // lib.optionalAttrs (service != "worker") {
          serviceConfig = {
            # oci-containers sets "0" (no timeout); the wait inside the start
            # job must still be bounded, so override it.
            TimeoutStartSec = lib.mkForce "${toString (cfg.startTimeout + 30)}s";
            ExecStartPost =
              if service == "web" then
                "${waitWeb}/bin/rakazo-wait-web"
              else
                "${waitHealthy}/bin/rakazo-wait-healthy rakazo-${service}";
          };
        };
      }) (lib.attrNames services)
    )
    // {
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
        };
      };

      beeper-bridge-key = lib.mkIf cfg.beeperBridge.enable {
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

      beeper-bridge = lib.mkIf cfg.beeperBridge.enable {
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

      lifeos-bridge-key = lib.mkIf cfg.lifeosBridge.enable {
        description = "Create the key Rakazo uses to reach the LifeOS bridge";
        unitConfig.ConditionPathExists = "!${cfg.lifeosBridge.keyFile}";
        serviceConfig = {
          Type = "oneshot";
          UMask = "0077";
        };
        script = ''
          ${pkgs.coreutils}/bin/head -c 32 /dev/urandom | ${pkgs.coreutils}/bin/base64 -w0 \
            | ${pkgs.coreutils}/bin/tr -d '=+/' >${lib.escapeShellArg cfg.lifeosBridge.keyFile}
        '';
      };

      # Runs as the LifeOS user, since that's who can read the install, but
      # with their home read-only and the same sandbox as the Beeper bridge.
      lifeos-bridge = lib.mkIf cfg.lifeosBridge.enable {
        description = "Read-only LifeOS bridge for Rakazo bots";
        wantedBy = [ "multi-user.target" ];
        requires = [ "lifeos-bridge-key.service" ];
        after = [
          "lifeos-bridge-key.service"
          "network.target"
        ];
        unitConfig.StartLimitIntervalSec = 0;
        environment = {
          BRIDGE_HOST = "127.0.0.1";
          BRIDGE_PORT = toString cfg.lifeosBridge.port;
          LIFEOS_DOCUMENTS = builtins.toJSON (
            lib.genAttrs cfg.lifeosBridge.documents (d: "${cfg.lifeosBridge.root}/LIFEOS/USER/${d}")
          );
          LIFEOS_CORTEX_COMMAND = builtins.toJSON cfg.lifeosBridge.cortexCommand;
          # Bun would otherwise try to cache transpiled Cortex in the
          # read-only home.
          BUN_RUNTIME_TRANSPILER_CACHE_PATH = "0";
        };
        serviceConfig = {
          ExecStart = lib.getExe lifeos-bridge;
          LoadCredential = [ "bridge-key:${cfg.lifeosBridge.keyFile}" ];
          Restart = "on-failure";
          RestartSec = 30;
          User = cfg.lifeosBridge.user;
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
          ProtectHome = "read-only";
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

      rakazo-backup = lib.mkIf cfg.backup.enable {
        description = "Back up Rakazo's database and app data";
        after = [ "rakazo.target" ];
        serviceConfig = {
          Type = "oneshot";
          UMask = "0077";
          ExecStart = "${backup}/bin/rakazo-backup";
        };
      };
    };

    # Tied to the graphical session like the desktop shell: it starts with the
    # session, stops at logout, and comes back if it exits for any reason.
    # The start limit stops a crash loop (or a second copy started from a
    # launcher, which exits at once) from respawning forever.
    systemd.user.services.beeper-desktop = lib.mkIf (cfg.beeperBridge.enable && cfg.beeperBridge.desktop.enable) {
      description = "Beeper Desktop, kept running for the Rakazo Beeper bridge";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      unitConfig = {
        ConditionUser = cfg.beeperBridge.desktop.user;
        StartLimitIntervalSec = 120;
        StartLimitBurst = 5;
      };
      # NixOS gives units a bare PATH (coreutils and friends); Beeper needs the
      # session's tools to open links and files (xdg-open and the browser).
      environment.PATH = lib.mkForce (
        lib.concatStringsSep ":" [
          "/run/wrappers/bin"
          "/etc/profiles/per-user/${toString cfg.beeperBridge.desktop.user}/bin"
          "/run/current-system/sw/bin"
        ]
      );
      serviceConfig = {
        # The same flag its desktop entry starts it with.
        ExecStart = "${lib.getExe cfg.beeperBridge.desktop.package} --no-sandbox";
        Restart = "always";
        RestartSec = 5;
      };
    };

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

    # Loaded before Docker so no bot starts unconfined, and reloaded (one
    # atomic replace) rather than restarted, so a rebuild never bounces
    # Docker. Wanted, not required, by Docker: turning isolation off must
    # not stop the daemon. Its unit lives in the systemd.services block above.
    # The Beeper bridge units and the backup unit live there too.

    systemd.timers.rakazo-backup = lib.mkIf cfg.backup.enable {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = "daily";
        Persistent = true;
        RandomizedDelaySec = "30min";
      };
    };

    assertions = [
      {
        assertion = !cfg.beeperBridge.desktop.enable || cfg.beeperBridge.desktop.user != null;
        message = ''
          services.rakazo.beeperBridge.desktop.enable needs
          services.rakazo.beeperBridge.desktop.user: the user whose graphical
          session runs Beeper Desktop.
        '';
      }
      # The Compose translation and the pinned images must come from the same
      # commit, so the lock and the upstream pin are checked against each other.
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
        assertion =
          cfg.openrouterKeyFile == null || !(lib.hasPrefix builtins.storeDir cfg.openrouterKeyFile);
        message = "services.rakazo.openrouterKeyFile is in the Nix store, which every user can read.";
      }
    ];
  };
}
