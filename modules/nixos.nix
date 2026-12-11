{
  config,
  lib,
  pkgs,
  ...
}:
let
  server = import ../lib/server.nix { inherit config lib pkgs; };
  inherit (server)
    cfg
    computerRef
    imageLock
    manifest
    nodejs
    supervisorUrl
    dataDir
    fileNamesOf
    secretsFor
    waitHttp
    ;
  inherit (lib) mkOption types;

  # The server: Rakazo's api, worker, web and sandbox supervisor, built from its pnpm lock
  # (pkgs/server/default.nix). The flake sets it.
  app = cfg.package;

  webOrigin = "http://127.0.0.1:${toString cfg.webPort}";
  apiUrl = "http://127.0.0.1:${toString cfg.apiPort}";
  # Recent builds' hashed assets, so open tabs keep loading after a deploy.
  webAssetsDir = "${cfg.stateDir}/webassets";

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
    "RAKAZO_UPDATER_URL"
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
    SANDBOX_PROVIDER = cfg.computers.provider;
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
    // cfg.units.api.environment
    // cfg.extraSettings;
  workerEnvironment =
    literalsOf "worker" // shared // settings // cfg.units.worker.environment // cfg.extraSettings;
  webEnvironment =
    literalsOf "web"
    // {
      RAKAZO_ENV_FILE = "none";
      WEB_HOST = "127.0.0.1";
      WEB_PORT = toString cfg.webPort;
      API_PROXY_TARGET = apiUrl;
    }
    // cfg.units.web.environment
    // lib.intersectAttrs manifest.web.environment cfg.extraSettings;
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

  rakazo-secrets = pkgs.callPackage ../pkgs/rakazo-secrets.nix { };
  # Upstream's secrets file is checked before anything that reads it starts.
  rakazo-check = pkgs.callPackage ../pkgs/rakazo-check.nix (
    {
      inherit rakazo-secrets;
    inherit (cfg)
      webPort
      apiPort
      secretsFile
      ;
    inherit computerRef;
    computerProvider = cfg.computers.provider;
    backupDir = if cfg.backup.enable then cfg.backup.dir else "";
  }
    // cfg.hostCheck.args
  );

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

in
{
  imports = [
    ./common.nix
    ./incus.nix
  ]
  ++ lib.attrValues (import ../lib/entries.nix lib ./server);

  options.services.rakazo-nix = {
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
        the upstream pnpm lock. The flake sets it to `packages.server`.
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

    computers.provider = mkOption {
      type = types.enum [
        "docker"
        "incus"
        "none"
      ];
      default = "docker";
      description = ''
        What runs the bots' computers. `docker` starts them as containers on this host,
        through upstream's supervisor. `incus` is for an Incus server (modules/incus.nix).
        `none` runs bots without computers.
      '';
    };

    # What another module adds to a unit, without overriding the unit itself.
    units =
      lib.genAttrs
        [
          "api"
          "worker"
          "web"
          "supervisor"
          "migrate"
        ]
        (unit: {
          environment = mkOption {
            type = types.attrsOf types.str;
            default = { };
            description = ''
              Non-secret variables for rakazo-${unit}, over the module's own values.
              `extraSettings` still wins.
            '';
          };
          credentials = mkOption {
            type = types.attrsOf absolutePath;
            default = { };
            example = {
              INCUS_SANDBOX_CLIENT_KEY = "/var/lib/rakazo-incus/client.key";
            };
            description = ''
              Variables for rakazo-${unit} read from files when it starts: each is the
              whole content of its file, loaded as a systemd credential, and wins over the
              secrets file. The files must exist before the unit starts.
            '';
          };
        });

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

  };

  config = lib.mkIf cfg.enable {
    users.users.rakazo = {
      isSystemUser = true;
      group = "rakazo";
      home = cfg.stateDir;
      createHome = false;
      description = "Rakazo's services";
    };
    users.groups.rakazo = { };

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
        }
        // secretsFor "db-password" [ "POSTGRES_PASSWORD" ] "${setDbPassword}/bin/rakazo-db-password";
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
        }
        // cfg.units.migrate.environment;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = "${app}/apps/api";
          TimeoutStartSec = "30min";
        }
        //
          secretsFor "migrate"
            [
              "DATABASE_URL"
              "DATABASE_MIGRATION_URL"
            ]
            "${nodejs}/bin/node --enable-source-maps ${app}/apps/api/dist/cli/migrate-database.js";
      };

      rakazo-api = {
        description = "Rakazo API";
        partOf = [ "rakazo.target" ];
        requires = [ "rakazo-migrate.service" ];
        after = [ "rakazo-migrate.service" ];
        environment = apiEnvironment;
        serviceConfig = {
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = app;
          ExecStartPost = "${waitHttp}/bin/rakazo-wait-http ${apiUrl}/health";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (cfg.startTimeout + 30)}s";
          # Stop on SIGUSR2 so a run in progress can drain (upstream's stop signal).
          KillSignal = "SIGUSR2";
        }
        // secretsFor "api" (fileNamesOf "api") "${nodejs}/bin/node --enable-source-maps ${app}/apps/api/dist/index.js";
      };

      rakazo-worker = {
        description = "Rakazo background worker";
        partOf = [ "rakazo.target" ];
        requires = [ "rakazo-migrate.service" ];
        after = [ "rakazo-migrate.service" ];
        environment = workerEnvironment;
        serviceConfig = {
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = app;
          Restart = "on-failure";
          RestartSec = 5;
          KillSignal = "SIGUSR2";
        }
        //
          secretsFor "worker" (fileNamesOf "worker")
            "${nodejs}/bin/node --enable-source-maps --max-semi-space-size=64 ${app}/apps/worker/dist/index.js";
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
          ExecStartPost = "${waitHttp}/bin/rakazo-wait-http ${webOrigin}/";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (cfg.startTimeout + 30)}s";
        }
        // secretsFor "web" (fileNamesOf "web") "${nodejs}/bin/node ${app}/apps/web/dist-server/index.js";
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

    environment.systemPackages = [
      rakazo-check
      wrapper
      rakazo-update
    ];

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
      # The package and the pinned computer image must come from the same commit,
      # so the lock and the upstream pin are checked against each other.
      {
        assertion = !(cfg.upstream ? rev) || cfg.upstream.rev == imageLock.rev;
        message = ''
          services.rakazo-nix: the image lock is at commit ${imageLock.rev} but
          services.rakazo-nix.upstream is at ${cfg.upstream.rev or "(no rev)"}. The
          bot computer image and the server must come from the same commit:
          run rakazo-update in this repo to move both together, or point
          services.rakazo-nix.upstream at the commit image-lock.json records.
        '';
      }
      {
        assertion = !(lib.hasPrefix builtins.storeDir cfg.secretsFile);
        message = "services.rakazo-nix.secretsFile is in the Nix store, which every user can read.";
      }
      {
        assertion = lib.all (
          unit:
          lib.all (
            name:
            builtins.match "[A-Za-z_][A-Za-z0-9_]*" name != null
            && !(lib.hasPrefix builtins.storeDir cfg.units.${unit}.credentials.${name})
          ) (lib.attrNames cfg.units.${unit}.credentials)
        ) (lib.attrNames cfg.units);
        message = ''
          services.rakazo-nix.units.*.credentials takes environment variable names, and
          paths outside the Nix store (which every user can read).
        '';
      }
    ];
  };
}
