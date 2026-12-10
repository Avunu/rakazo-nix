{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.rakazo;
  docker = config.virtualisation.docker.package;
  podman = config.virtualisation.podman;
  inherit (lib) mkOption types;

  # The server: Rakazo's api, worker, web and sandbox supervisor, built from its pnpm lock
  # (pkgs/rakazo/default.nix). The flake sets it.
  app = cfg.package;
  nodejs = pkgs.nodejs_24;

  # The image lock: the upstream commit this repo pins, and the sandbox computer image
  # (the one Docker runs for each bot) with its registry name, tag, digest and the Nix
  # hash of the tarball. rakazo-update writes it; review it together with flake.lock.
  imageLock = lib.importJSON ../image-lock.json;

  computerImage = imageLock.images.computer;
  computerRef = "${computerImage.name}:${computerImage.tag}";

  # The Compose translation: upstream's environment for each service, by variable name. The
  # native services start from these values and replace the container-only ones (paths,
  # host names) below. The drift check keeps this in step with the Compose file.
  manifest = import ./manifest.nix {
    inherit (cfg) webPort apiPort;
    computerMemory = cfg.computer.memory;
    computerCpus = toString cfg.computer.cpus;
    computerPidsLimit = toString cfg.computer.pidsLimit;
    # The supervisor confines bot computers with this module's own nftables table
    # (computer.network.isolate), which upstream can't see, so `open` is the honest setting.
    computerEgress = "open";
    appTag = "sha-${imageLock.rev}";
  };

  supervisorPort = 7091;
  webOrigin = "http://127.0.0.1:${toString cfg.webPort}";
  apiUrl = "http://127.0.0.1:${toString cfg.apiPort}";
  supervisorUrl = "http://127.0.0.1:${toString supervisorPort}";
  dataDir = "${cfg.stateDir}/appdata";
  # Recent builds' hashed assets, so open tabs keep loading after a deploy.
  webAssetsDir = "${cfg.stateDir}/webassets";

  # What a service reads from the secrets file: every name upstream gives it, except the
  # database owner's own logins, which only the database setup and the migration hold.
  ownerOnly = [
    "POSTGRES_PASSWORD"
    "POSTGRES_APP_PASSWORD"
    "DATABASE_MIGRATION_URL"
  ];
  fileNamesOf =
    service:
    lib.subtractLists ownerOnly (
      lib.attrNames manifest.${service}.environment ++ manifest.${service}.passthrough or [ ]
    );

  # Non-secret settings, in upstream's variable names. They go to the services that read
  # them (api and worker), never into the secrets file.
  settings = {
    SIGNUPS_ENABLED = lib.boolToString cfg.signups.enable;
    SIGNUP_ALLOWLIST = lib.concatStringsSep "," cfg.signups.allowlist;
  }
  // lib.optionalAttrs (cfg.localModels != null) {
    RAKAZO_LOCAL_MODELS = lib.concatStringsSep "," cfg.localModels.models;
    RAKAZO_LOCAL_MODELS_URL = cfg.localModels.url;
    RAKAZO_LOCAL_CONTEXT_WINDOW = toString cfg.localModels.contextWindow;
    RAKAZO_LOCAL_MAX_TOKENS = toString cfg.localModels.maxTokens;
    RAKAZO_LOCAL_VISION_MODELS = lib.concatStringsSep "," cfg.localModels.visionModels;
  };

  # Compose values that name containers or the Docker host. Natively the app's own defaults are
  # right (the local port for ingress, no loopback rewrite, no email-copy folder: the image never
  # shipped one), so these stay unset rather than copied from the manifest.
  composeOnly = [
    "EMAIL_COPY_DIR"
    "INGRESS_UPSTREAM_URL"
    "RAKAZO_LOOPBACK_HOST"
  ];
  literalsOf =
    service:
    lib.filterAttrs (n: v: v != null && !(builtins.elem n composeOnly)) manifest.${service}.environment;

  # Each service's environment: upstream's literal values, this host's paths and addresses,
  # then the settings. extraSettings reach api and worker in full, and web and the
  # supervisor only for names they already read.
  shared = {
    RAKAZO_ENV_FILE = "none";
    DATA_DIR = dataDir;
    API_URL = webOrigin;
    SANDBOX_SUPERVISOR_URL = supervisorUrl;
  };
  apiEnvironment =
    literalsOf "api"
    // shared
    // {
      API_HOST = "127.0.0.1";
      API_PORT = toString cfg.apiPort;
      BETTER_AUTH_URL = webOrigin;
      WEB_ORIGIN = webOrigin;
    }
    // settings
    // cfg.extraSettings;
  workerEnvironment = literalsOf "worker" // shared // settings // cfg.extraSettings;
  webEnvironment =
    literalsOf "web"
    // {
      RAKAZO_ENV_FILE = "none";
      WEB_HOST = "127.0.0.1";
      WEB_PORT = toString cfg.webPort;
      API_PROXY_TARGET = apiUrl;
    }
    // lib.intersectAttrs manifest.web.environment cfg.extraSettings;
  supervisorEnvironment =
    literalsOf "supervisor"
    // {
      DATA_DIR = dataDir;
      SUPERVISOR_HOST = "127.0.0.1";
      SUPERVISOR_PORT = toString supervisorPort;
      # Upstream publishes the bot screens to the supervisor's network for Compose's web
      # container to join. Here the web server is a host process, so each screen is
      # published on loopback instead, which is what host-run supervisors use.
      SANDBOX_SCREEN_NETWORK = "published";
    }
    // lib.intersectAttrs manifest.supervisor.environment cfg.extraSettings;

  # Sets the database owner's password from the secrets file on every start of the stack,
  # so the migration login (and the setup) match what the secrets file says.
  setDbPassword = pkgs.writeShellApplication {
    name = "rakazo-db-password";
    runtimeInputs = [ config.services.postgresql.package ];
    text = ''
      printf '%s\n' "ALTER ROLE rakazo PASSWORD :'pw';" |
        psql -X -v ON_ERROR_STOP=1 -v "pw=$POSTGRES_PASSWORD" -d postgres
    '';
  };

  # Runs a command with the secrets-file variables it may read, exported. A variable the
  # unit already sets keeps the module's value.
  rakazoEnv = pkgs.writeShellApplication {
    name = "rakazo-env";
    text = ''
      names=$1 file=$2
      shift 2
      [ "''${1:-}" = -- ] && shift
      while IFS= read -r line || [ -n "$line" ]; do
        case $line in
          "" | '#'*) continue ;;
        esac
        key=''${line%%=*}
        [ "$key" != "$line" ] || continue
        case ",$names," in
          *",$key,"*) ;;
          *) continue ;;
        esac
        if [ -z "''${!key+x}" ]; then
          export "$key=''${line#*=}"
        fi
      done <"$file"
      exec "$@"
    '';
  };

  # A unit's command, with the secrets-file variables it may read (see rakazo-env).
  withSecrets =
    names: command:
    "${rakazoEnv}/bin/rakazo-env ${lib.concatStringsSep "," names} %d/secrets -- ${command}";

  # The health wait runs as the unit's ExecStartPost, so the unit counts as started only
  # once the URL answers. It fails the unit at the deadline, instead of hanging the switch.
  waitHttp = pkgs.writeShellApplication {
    name = "rakazo-wait-http";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      url=$1
      deadline=$((SECONDS + ${toString cfg.startTimeout}))
      until curl -fsS -o /dev/null --max-time 5 "$url"; do
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "rakazo: $url did not answer within ${toString cfg.startTimeout}s" >&2
          exit 1
        fi
        sleep 1
      done
    '';
  };

  # Upstream's supervisor runs its TypeScript through tsx; the built package carries it.
  tsx = "${app}/infra/sandboxes/supervisor/node_modules/tsx/dist/cli.mjs";

  rakazo-secrets = pkgs.callPackage ../pkgs/rakazo-secrets.nix { };
  beeper-bridge = pkgs.callPackage ../pkgs/beeper-bridge { };
  lifeos-bridge = pkgs.callPackage ../pkgs/lifeos-bridge { };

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

  # Upstream's secrets file is checked before anything that reads it starts.
  rakazo-check = pkgs.callPackage ../pkgs/rakazo-check.nix {
    inherit rakazo-secrets;
    inherit (cfg)
      webPort
      apiPort
      secretsFile
      ;
    inherit computerRef;
    backupDir = if cfg.backup.enable then cfg.backup.dir else "";
    beeperBridgeUrl = if cfg.beeperBridge.enable then "http://127.0.0.1:${toString cfg.beeperBridge.port}" else "";
    beeperBridgeKeyFile = if cfg.beeperBridge.keyFile == null then "" else cfg.beeperBridge.keyFile;
    beeperTokenFile = cfg.beeperBridge.tokenFile;
    beeperUrl = cfg.beeperBridge.beeperUrl;
    beeperDesktopService = cfg.beeperBridge.desktop.enable;
    beeperDesktopUser = cfg.beeperBridge.desktop.user;
  };

  # `rakazo status` and `rakazo logs` map service names to the Rakazo units.
  wrapper = pkgs.writeShellApplication {
    name = "rakazo";
    runtimeInputs = [
      pkgs.systemd
      pkgs.coreutils
    ];
    text = ''
      usage() {
        cat >&2 <<'EOF'
      usage: rakazo status
             rakazo logs [-f] <service>
      services: postgresql rakazo-migrate rakazo-api rakazo-worker rakazo-web rakazo-supervisor
      EOF
      }
      case ''${1:-status} in
        status)
          systemctl --no-pager status 'rakazo-*' 'rakazo.target' || true
          ;;
        logs)
          shift
          follow=""
          if [ "''${1:-}" = "-f" ]; then follow=-f; shift; fi
          [ $# -ge 1 ] || { usage; exit 2; }
          service=$1
          case $service in rakazo-*|postgresql) ;; *) service=rakazo-$service ;; esac
          exec journalctl ''${follow:+"$follow"} -u "$service"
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
      config.services.postgresql.package
      pkgs.util-linux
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

      # The database's own superuser, over its socket, so the dump needs no password.
      runuser -u postgres -- pg_dump --format=custom --no-owner --no-privileges rakazo \
        >"$tmp/rakazo.dump"
      pg_restore --list <"$tmp/rakazo.dump" >/dev/null

      # Bots write while this runs; tar exits 1 for "file changed as we read
      # it", which still yields a usable archive. Only 2 is fatal.
      rc=0
      tar -czf "$tmp/appdata.tgz" --numeric-owner -C ${lib.escapeShellArg dataDir} . || rc=$?
      if [ "$rc" -gt 1 ]; then
        echo "rakazo-backup: archiving ${dataDir} failed (tar exit $rc)" >&2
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

  # CVE-2026-98432: an IPv4 header longer than 5 words carries options.
  tcpMitigation = pkgs.writeText "rakazo-tcp-options.nft" ''
    table ip rakazo-tcp-options
    delete table ip rakazo-tcp-options
    table ip rakazo-tcp-options {
      chain input {
        type filter hook input priority -10; policy accept;
        iifname != "lo" ip protocol tcp ip hdrlength > 5 counter drop
      }
    }
  '';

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
  options.services.rakazo = {
    enable = lib.mkEnableOption "Rakazo, run as native services on this host";

    upstream = mkOption {
      type = types.attrs;
      description = ''
        Upstream Rakazo source at the pinned commit: a flake input with
        `outPath` and `rev`. The flake sets it from its `rakazo` input.
      '';
    };

    package = mkOption {
      type = types.package;
      description = ''
        Rakazo's server (api, worker, web and the sandbox supervisor) built from
        the upstream pnpm lock. The flake sets it to `packages.rakazo-server`.
      '';
    };

    stateDir = mkOption {
      type = absolutePath;
      default = "/var/lib/rakazo";
      description = ''
        Holds the app data (`appdata/`: bot homes and files, owned by the
        `rakazo` user and only readable by it). Secrets come from `secretsFile`;
        the database is the PostgreSQL cluster in /var/lib/postgresql.
      '';
    };

    images.computer = mkOption {
      type = types.package;
      default = pkgs.dockerTools.pullImage {
        imageName = computerImage.name;
        imageDigest = computerImage.digest;
        hash = computerImage.hash;
        finalImageTag = computerImage.tag;
      };
      defaultText = lib.literalMD "the bot computer image pinned in `image-lock.json`, as a `dockerTools.pullImage` of its digest";
      description = ''
        The bot computer image tarball, loaded into Docker from the Nix store
        for the supervisor to start each bot's computer from. Override it with
        any image tarball (tests use this to swap in a tiny stand-in).
      '';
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
        Seconds a service waits for its health URL to answer before systemd
        marks it failed.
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
            without an explicit subnet: the per-bot networks the supervisor
            makes. Isolation matches traffic by this range. It must not overlap
            your LAN.
          '';
        };
      };
    };

    secretsFile = mkOption {
      type = absolutePath;
      example = lib.literalExpression "config.age.secrets.rakazo-env.path";
      description = ''
        The env file every secret comes from, decrypted at boot by agenix
        (or sops-nix): POSTGRES_PASSWORD, POSTGRES_APP_PASSWORD, DATABASE_URL,
        DATABASE_MIGRATION_URL, BETTER_AUTH_SECRET, ENCRYPTION_KEY (64 hex),
        SCREEN_PROXY_SECRET, SANDBOX_SUPERVISOR_TOKEN, plus any provider key
        such as OPENROUTER_API_KEY. Write it once with
        `rakazo-secrets generate <file>`, then encrypt it. It must be
        root-owned and not readable by group or others.

        The module never generates or derives anything. Each service reads only
        the names upstream gives it, and the database owner's logins only in the
        steps that need them. `rakazo-secrets validate` checks the file before
        any service starts.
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
                Base URL, as seen from this machine's services. 127.0.0.1 is this
                machine, so use an address that reaches the model server from here.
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
        services in full. A variable a service already sets is overridden there
        too, so `RAKAZO_HOST` reaches web's host allowlist and `BETTER_AUTH_URL`
        replaces api's local default. They are written to the Nix store, so
        never put a key or password here.
      '';
    };

    hostTcpMitigation = lib.mkOption {
      type = types.bool;
      default = true;
      description = ''
        Host mitigation for CVE-2026-98432 (the October Linux TCP bug), the
        same one upstream added in its #3025: drop inbound IPv4 TCP packets
        that carry IP options (anything but loopback), and turn multipath TCP
        off. Superseded once the host runs a kernel with the fix; turn it off
        then if the rule gets in the way.
      '';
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
        type = types.nullOr absolutePath;
        default = null;
        example = lib.literalExpression "config.age.secrets.beeper-bridge-key.path";
        description = ''
          Key Rakazo must send to the bridge as `Authorization: Bearer <key>`:
          a root-only file, decrypted by agenix (make one with
          `openssl rand -hex 32`). Paste the same key into Rakazo's MCP
          integration as the token. Required with `enable`.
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
        type = types.nullOr absolutePath;
        default = null;
        example = lib.literalExpression "config.age.secrets.lifeos-bridge-key.path";
        description = ''
          Key Rakazo must send to the bridge as `Authorization: Bearer <key>`:
          a root-only file, decrypted by agenix (make one with
          `openssl rand -hex 32`). Paste the same key into Rakazo's MCP
          integration as the token. Required with `enable`.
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
    # Bot computers run through Docker, which the supervisor drives. Podman's compat socket
    # would claim `docker` and /run/docker.sock, so it stays off here.
    virtualisation.podman.dockerCompat = lib.mkForce false;
    virtualisation.podman.dockerSocket.enable = lib.mkForce false;

    users.users.rakazo = {
      isSystemUser = true;
      group = "rakazo";
      home = cfg.stateDir;
      createHome = false;
      description = "Rakazo's services";
    };
    users.groups.rakazo = { };
    users.groups.docker.members = cfg.dockerUsers;

    services.postgresql = {
      enable = true;
      package = pkgs.postgresql_16;
      enableTCPIP = true;
      # Loopback only. Password logins on loopback; the local socket is for the
      # database's own superuser (the backup, and the owner's password setup).
      settings.listen_addresses = lib.mkForce "127.0.0.1,::1";
      authentication = lib.mkOverride 10 ''
        local all all peer
        host all all 127.0.0.1/32 scram-sha-256
        host all all ::1/128 scram-sha-256
      '';
      ensureDatabases = [ "rakazo" ];
      ensureUsers = [
        {
          # The owner runs the migrations, so it may create the runtime role
          # (rakazo_app) that the API and worker log in as.
          name = "rakazo";
          ensureDBOwnership = true;
          ensureClauses = {
            createdb = true;
            createrole = true;
          };
        }
      ];
    };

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

    # CVE-2026-98432 host mitigation (see the hostTcpMitigation option).
    # A header length above 5 words means the IPv4 header has options.
    boot.kernel.sysctl = lib.mkIf cfg.hostTcpMitigation {
      "net.mptcp.enabled" = lib.mkDefault 0;
    };

    # One target starts and stops every Rakazo service:
    # `systemctl start|stop|status rakazo.target`.
    systemd.targets.rakazo = {
      description = "Rakazo's services";
      wantedBy = [ "multi-user.target" ];
      wants = [
        "rakazo-api.service"
        "rakazo-worker.service"
        "rakazo-web.service"
        "rakazo-supervisor.service"
      ];
    };

    systemd.services = {
      # Checks the secrets file before anything reads it, on every start of the stack.
      rakazo-secrets-valid = {
        description = "Check Rakazo's secrets file";
        partOf = [ "rakazo.target" ];
        before = [
          "rakazo-db-password.service"
          "rakazo-migrate.service"
          "rakazo-supervisor.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${rakazo-secrets}/bin/rakazo-secrets validate ${cfg.secretsFile}";
        };
      };

      # The owner's password, set on every start so the migration login matches the file.
      rakazo-db-password = {
        description = "Set the Rakazo database owner's password";
        partOf = [ "rakazo.target" ];
        requires = [ "postgresql.service" ];
        after = [
          "postgresql.service"
          "postgresql-setup.service"
        ];
        serviceConfig = {
          Type = "oneshot";
          User = "postgres";
          LoadCredential = [ "secrets:${cfg.secretsFile}" ];
          ExecStart = withSecrets [ "POSTGRES_PASSWORD" ] "${setDbPassword}/bin/rakazo-db-password";
        };
      };

      # Creates the schema and the runtime login. Runs before the API and worker start
      # and once per stack start, never on its own.
      rakazo-migrate = {
        description = "Migrate Rakazo's database";
        partOf = [ "rakazo.target" ];
        requires = [
          "rakazo-db-password.service"
          "rakazo-secrets-valid.service"
        ];
        after = [
          "rakazo-db-password.service"
          "rakazo-secrets-valid.service"
        ];
        environment = {
          NODE_ENV = "production";
          RAKAZO_ENV_FILE = "none";
          RAKAZO_DB_PACKAGE_DIR = "${app}/packages/db";
          PRISMA_SCHEMA_ENGINE_BINARY = "${pkgs.prisma-engines}/bin/schema-engine";
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = "${app}/apps/api";
          LoadCredential = [ "secrets:${cfg.secretsFile}" ];
          ExecStart = withSecrets [
            "DATABASE_URL"
            "DATABASE_MIGRATION_URL"
          ] "${nodejs}/bin/node --enable-source-maps ${app}/apps/api/dist/cli/migrate-database.js";
          TimeoutStartSec = "30min";
        };
      };

      rakazo-api = {
        description = "Rakazo API";
        partOf = [ "rakazo.target" ];
        requires = [ "rakazo-migrate.service" ];
        after = [
          "rakazo-migrate.service"
          "rakazo-supervisor.service"
        ];
        wants = [ "rakazo-supervisor.service" ];
        environment = apiEnvironment;
        serviceConfig = {
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = app;
          LoadCredential = [ "secrets:${cfg.secretsFile}" ];
          ExecStart = withSecrets (fileNamesOf "api") "${nodejs}/bin/node --enable-source-maps ${app}/apps/api/dist/index.js";
          ExecStartPost = "${waitHttp}/bin/rakazo-wait-http ${apiUrl}/health";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (cfg.startTimeout + 30)}s";
          # Stop on SIGUSR2 so a run in progress can drain (upstream's stop signal).
          KillSignal = "SIGUSR2";
        };
      };

      rakazo-worker = {
        description = "Rakazo background worker";
        partOf = [ "rakazo.target" ];
        requires = [ "rakazo-migrate.service" ];
        after = [
          "rakazo-migrate.service"
          "rakazo-supervisor.service"
        ];
        wants = [ "rakazo-supervisor.service" ];
        environment = workerEnvironment;
        serviceConfig = {
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = app;
          LoadCredential = [ "secrets:${cfg.secretsFile}" ];
          ExecStart = withSecrets (fileNamesOf "worker") "${nodejs}/bin/node --enable-source-maps --max-semi-space-size=64 ${app}/apps/worker/dist/index.js";
          Restart = "on-failure";
          RestartSec = 5;
          KillSignal = "SIGUSR2";
        };
      };

      rakazo-web = {
        description = "Rakazo web UI";
        partOf = [ "rakazo.target" ];
        requires = [ "rakazo-api.service" ];
        after = [ "rakazo-api.service" ];
        environment = webEnvironment;
        serviceConfig = {
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = "${app}/apps/web";
          # The asset archive is written inside the (read-only) package; bind the
          # state folder over the directory the package ships for it.
          BindPaths = [ "${webAssetsDir}:${app}/apps/web/asset-archive" ];
          LoadCredential = [ "secrets:${cfg.secretsFile}" ];
          ExecStart = withSecrets (fileNamesOf "web") "${nodejs}/bin/node ${app}/apps/web/dist-server/index.js";
          ExecStartPost = "${waitHttp}/bin/rakazo-wait-http ${webOrigin}/";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (cfg.startTimeout + 30)}s";
        };
      };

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
          LoadCredential = [ "secrets:${cfg.secretsFile}" ];
          ExecStart = withSecrets (fileNamesOf "supervisor") "${nodejs}/bin/node ${tsx} src/index.ts";
          ExecStartPost = "${waitHttp}/bin/rakazo-wait-http ${supervisorUrl}/health";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (cfg.startTimeout + 30)}s";
        };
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
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${rakazo-computer-image}/bin/rakazo-computer-image";
        };
      };

      rakazo-tcp-mitigation = lib.mkIf cfg.hostTcpMitigation {
        description = "Drop inbound TCP packets with IP options (CVE-2026-98432)";
        wantedBy = [
          "multi-user.target"
          "network-pre.target"
        ];
        before = [ "network-pre.target" ];
        reloadIfChanged = true;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.nftables}/bin/nft -f ${tcpMitigation}";
          ExecReload = "${pkgs.nftables}/bin/nft -f ${tcpMitigation}";
          ExecStop = "${pkgs.nftables}/bin/nft delete table ip rakazo-tcp-options";
        };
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
        };
      };

      beeper-bridge = lib.mkIf cfg.beeperBridge.enable {
        description = "Read-only Beeper bridge for Rakazo bots";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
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

      # Runs as the LifeOS user, since that's who can read the install, but
      # with their home read-only and the same sandbox as the Beeper bridge.
      lifeos-bridge = lib.mkIf cfg.lifeosBridge.enable {
        description = "Read-only LifeOS bridge for Rakazo bots";
        wantedBy = [ "multi-user.target" ];
        after = [ "network.target" ];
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

    environment.systemPackages = [
      rakazo-check
      wrapper
      rakazo-update
    ]
    ++ lib.optional cfg.beeperBridge.enable beeper-bridge;

    # The app data folder belongs to the `rakazo` user, and `Z` sets that owner
    # on everything inside (like a chown) at boot and on every switch. 0700, so
    # only that user and root can read bot homes.
    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 0755 root root -"
      "d ${dataDir} 0700 rakazo rakazo -"
      "Z ${dataDir} - rakazo rakazo -"
      "d ${webAssetsDir} 0700 rakazo rakazo -"
    ]
    ++ lib.optional cfg.backup.enable "d ${cfg.backup.dir} 0755 root root -";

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
      # The package and the pinned computer image must come from the same commit,
      # so the lock and the upstream pin are checked against each other.
      {
        assertion = !(cfg.upstream ? rev) || cfg.upstream.rev == imageLock.rev;
        message = ''
          services.rakazo: the image lock is at commit ${imageLock.rev} but
          services.rakazo.upstream is at ${cfg.upstream.rev or "(no rev)"}. The
          bot computer image and the server must come from the same commit:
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
        assertion = !(lib.hasPrefix builtins.storeDir cfg.secretsFile);
        message = "services.rakazo.secretsFile is in the Nix store, which every user can read.";
      }
    ]
    ++ lib.concatMap
      (bridge: [
        {
          assertion = !cfg.${bridge}.enable || cfg.${bridge}.keyFile != null;
          message = ''
            services.rakazo.${bridge}.enable needs services.rakazo.${bridge}.keyFile:
            a root-only key file, for example an agenix secret made with
            `openssl rand -hex 32`.
          '';
        }
        {
          assertion = cfg.${bridge}.keyFile == null || !(lib.hasPrefix builtins.storeDir cfg.${bridge}.keyFile);
          message = "services.rakazo.${bridge}.keyFile is in the Nix store, which every user can read.";
        }
      ])
      [
        "beeperBridge"
        "lifeosBridge"
      ];
  };
}
