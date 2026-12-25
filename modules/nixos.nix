{
  config,
  lib,
  pkgs,
  rakazoNix,
  ...
}:
let
  server = import ../lib/server.nix { inherit config lib pkgs; };
  inherit (server)
    cfg
    absolutePath
    computerRef
    imageLock
    manifest
    nodejs
    settingsEnv
    startTimeout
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

  nixosLib = rakazoNix.inputs.nix-devops.lib.nixos;
  postgresql = config.services.postgresql.package;
  pgPort = toString config.services.postgresql.settings.port;

  # Where the web server listens. The health checks use this; browsers use publicUrl.
  localWebUrl = "http://127.0.0.1:${toString cfg.webPort}";
  publicUrlMatch = builtins.match "(https?)://([^/:?#@]+|\\[[0-9a-fA-F:.]+])(:[0-9]+)?" cfg.publicUrl;
  publicScheme = if publicUrlMatch == null then null else lib.elemAt publicUrlMatch 0;
  publicHost = if publicUrlMatch == null then "localhost" else lib.elemAt publicUrlMatch 1;
  publicIsLoopback =
    publicHost == "localhost" || publicHost == "[::1]" || lib.hasPrefix "127." publicHost;
  apiUrl = "http://127.0.0.1:${toString cfg.settings.API_PORT}";
  # Recent builds' hashed assets, so open tabs keep loading after a deploy.
  webAssetsDir = "${cfg.stateDir}/webassets";

  # With webSocketPath set, systemd creates the web socket (systemd.sockets.rakazo-web) and the
  # web unit runs rakazo-web-serve, which listens on the socket systemd passes in, so no web port
  # is bound. The socket's directory belongs to the web user; a tunnel's connector gets in through
  # the web group (modules/server/cloudflare.nix).
  webSocket = cfg.webSocketPath;
  webSocketOn = webSocket != "";
  webCommand =
    if webSocketOn then
      "${nodejs}/bin/node ${../pkgs/rakazo-web-serve.mjs} ${app}/apps/web"
    else
      "${nodejs}/bin/node ${app}/apps/web/dist-server/index.js";
  sockets = nixosLib.unixSocket {
    user = "rakazo-web";
    group = "rakazo-web";
    sockets = [
      {
        option = "services.rakazo.server.webSocketPath";
        path = webSocket;
        example = "/run/rakazo-web/web.sock";
      }
    ];
  };
  webHealthCheck =
    if webSocket == "" then "${localWebUrl}/" else "--unix-socket ${webSocket} http://127.0.0.1/";

  # The settings as the environment variables upstream reads. They go to the services that read
  # them (api and worker), never into the secrets file.
  renderedSettings = settingsEnv cfg.settings;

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
  # then the settings. The settings reach api and worker in full, and web only for names it
  # already reads.
  shared = {
    RAKAZO_ENV_FILE = "none";
    DATA_DIR = dataDir;
    API_URL = cfg.publicUrl;
    SANDBOX_PROVIDER = cfg.computers.provider;
    SANDBOX_SUPERVISOR_URL = supervisorUrl;
  };
  apiEnvironment =
    literalsOf "api"
    // shared
    // {
      API_HOST = "127.0.0.1";
      BETTER_AUTH_URL = cfg.publicUrl;
      WEB_ORIGIN = cfg.publicUrl;
    }
    // lib.optionalAttrs cfg.signups.firstAccountSetup { RAKAZO_FIRST_ACCOUNT_SETUP = "true"; }
    // renderedSettings;
  workerEnvironment =
    literalsOf "worker"
    // shared
    # A stopping worker is left alone long enough (TimeoutStopSec) for its runs to end.
    // {
      RUN_DRAIN_ENABLED = "true";
    }
    // renderedSettings;
  webEnvironment =
    literalsOf "web"
    // {
      RAKAZO_ENV_FILE = "none";
      WEB_HOST = "127.0.0.1";
      WEB_PORT = toString cfg.webPort;
      API_PROXY_TARGET = apiUrl;
    }
    # The web server refuses requests for hosts it was not told about.
    // lib.optionalAttrs (!publicIsLoopback) { RAKAZO_HOST = publicHost; }
    // lib.intersectAttrs manifest.web.environment renderedSettings;
  # systemd sandboxing, shared with the sibling products (nix-devops
  # docs/conventions.md, Unit hardening). Every value is a mkDefault.
  harden = nixosLib.hardening;
  # Node needs the JIT, and netlink for os.networkInterfaces().
  hardenNode =
    readWritePaths:
    harden {
      inherit readWritePaths;
      profiles = [ "jit" ];
      addressFamilies = nixosLib.hardening.defaultAddressFamilies ++ [ "AF_NETLINK" ];
    };

  # The migration, run by nix-devops's snapshot flow. The owner role logs in over
  # the socket as itself (peer authentication, see identMap), so it has no password.
  migrationUrl = "postgres://rakazo@localhost:${pgPort}/rakazo?host=/run/postgresql";
  snapshotDir = "${cfg.stateDir}/premigrate";
  pgScript =
    name: text:
    pkgs.writeShellScript name ''
      set -euo pipefail
      export PATH=${
        lib.makeBinPath [
          postgresql
          pkgs.coreutils
        ]
      } PGHOST=/run/postgresql PGPORT=${pgPort} PGUSER=rakazo
      ${text}
    '';
  # What the database was last migrated for. Kept in the database itself, so that a
  # restored database brings its own record along.
  stamp = ''
    stamp=$(printf '%s\n' ${app} "''${RAKAZO_DB_PACKAGE_DIR-}" "$DATABASE_URL" | sha256sum | cut -d ' ' -f 1)
  '';
  migrateFlow = nixosLib.migrate.script {
    inherit pkgs snapshotDir;
    name = "rakazo-migrate";
    label = "rakazo-migrate";
    target = "rakazo";
    cfg = cfg.migrate;
    # 100: this build has migrated this database already, so there is nothing to snapshot.
    check = pgScript "rakazo-migrate-check" ''
      ${stamp}
      done=$(psql -XtAc 'SELECT stamp FROM rakazo_nix.deployed' -d rakazo 2>/dev/null) || exit 0
      [ "$done" != "$stamp" ] || exit 100
    '';
    migrate = pkgs.writeShellScript "rakazo-migrations" ''
      # Upstream runs the migrations in batches from copies that keep the folders' modes, and
      # cannot remove a copy of the store's read-only ones: every migration is applied, and the
      # run still fails with EACCES. So it gets its database package with writable migrations.
      set -euo pipefail
      PATH=${pkgs.coreutils}/bin:$PATH
      package=$RAKAZO_DB_PACKAGE_DIR
      RAKAZO_DB_PACKAGE_DIR=$(mktemp -d -t rakazo-db.XXXXXX)
      trap 'rm -rf "$RAKAZO_DB_PACKAGE_DIR"' EXIT
      ln -s "$package"/* "$RAKAZO_DB_PACKAGE_DIR/"
      rm "$RAKAZO_DB_PACKAGE_DIR/prisma"
      cp -r --no-preserve=mode "$package/prisma" "$RAKAZO_DB_PACKAGE_DIR/prisma"
      ${nodejs}/bin/node --enable-source-maps ${app}/apps/api/dist/cli/migrate-database.js
    '';
    onSuccess = pgScript "rakazo-migrate-record" ''
      ${stamp}
      psql -X -q -v ON_ERROR_STOP=1 -v "stamp=$stamp" -d rakazo <<'SQL'
      SET client_min_messages = warning;
      BEGIN;
      CREATE SCHEMA IF NOT EXISTS rakazo_nix;
      CREATE TABLE IF NOT EXISTS rakazo_nix.deployed (stamp text NOT NULL);
      DELETE FROM rakazo_nix.deployed;
      INSERT INTO rakazo_nix.deployed VALUES (:'stamp');
      COMMIT;
      SQL
    '';
    extension = ".dump";
    dump = pgScript "rakazo-snapshot" ''
      exec pg_dump --format=custom rakazo
    '';
    verify = nixosLib.migrate.verifiers.pgRestoreList { inherit pkgs postgresql; };
    # Restores beside the database and swaps, so a restore that fails leaves the
    # migrated database as it was. Dropping and recreating (rather than pg_restore
    # --clean) also removes what the failed migration added.
    restore = pgScript "rakazo-snapshot-restore" ''
      dropdb --maintenance-db=postgres --if-exists rakazo_restore
      createdb --maintenance-db=postgres rakazo_restore
      pg_restore --exit-on-error --dbname=rakazo_restore "$1"
      dropdb --maintenance-db=postgres --force rakazo
      psql -X -q -v ON_ERROR_STOP=1 -d postgres -c 'ALTER DATABASE rakazo_restore RENAME TO rakazo'
    '';
  };

  # TimeoutStartSec for rakazo-migrate.service. Killing a migration part-way also kills the
  # rollback, so by default nothing does.
  migrateTimeout = "infinity";

  # What the api and worker wait for. Without the migration, the secrets check (which
  # the migration otherwise pulls in) is still run before they start.
  startRequires =
    if cfg.migrate.enable then [ "rakazo-migrate.service" ] else [ "rakazo-secrets-valid.service" ];

  # The worker writes a heartbeat to its private /tmp; upstream's own check reads it.
  workerHealthCheck = "${nodejs}/bin/node ${app}/apps/worker/dist/health-check.js";
  waitWorker = pkgs.writeShellScript "rakazo-wait-worker" ''
    deadline=$((SECONDS + ${toString startTimeout}))
    until ${workerHealthCheck}; do
      if [ "$SECONDS" -ge "$deadline" ]; then
        echo "rakazo: the worker was not healthy within ${toString startTimeout}s" >&2
        exit 1
      fi
      ${pkgs.coreutils}/bin/sleep 2
    done
  '';
  # Compose's health check: three failures in a row, then (unlike Docker) restart.
  watchWorker = pkgs.writeShellScript "rakazo-watch-worker" ''
    set -eu
    ${pkgs.systemd}/bin/systemctl is-active --quiet rakazo-worker.service || exit 0
    count=/tmp/rakazo-health-failures
    if ${workerHealthCheck}; then
      ${pkgs.coreutils}/bin/rm -f "$count"
      exit 0
    fi
    failures=0
    if [ -f "$count" ]; then failures=$(<"$count"); fi
    failures=$((failures + 1))
    echo "rakazo: the worker's health check failed ($failures of 3)" >&2
    if [ "$failures" -lt 3 ]; then
      echo "$failures" >"$count"
      exit 0
    fi
    ${pkgs.coreutils}/bin/rm -f "$count"
    exit 1
  '';

  rakazo-secrets = pkgs.callPackage ../pkgs/rakazo-secrets.nix { };
  # Upstream's secrets file is checked before anything that reads it starts.
  rakazo-check = pkgs.callPackage ../pkgs/rakazo-check.nix (
    {
      inherit rakazo-secrets;
      inherit (cfg)
        webPort
        webSocketPath
        secretsFile
        ;
      apiPort = cfg.settings.API_PORT;
      inherit computerRef;
      computerProvider = cfg.computers.provider;
      backupDir = if cfg.backup.enable then cfg.backup.dir else "";
    }
    // config.services.rakazo.internal.hostCheck.args
  );

  # The account tools run upstream's CLIs the way the api runs: same user, settings,
  # secrets and sandbox, in a transient unit.
  api = config.systemd.services.rakazo-api;
  sandboxKeys = lib.attrNames (hardenNode [ dataDir ]);
  toProperties =
    name: value:
    let
      one = v: "--property=${name}=${if lib.isBool v then lib.boolToString v else toString v}";
    in
    if lib.isList value then map one value else [ (one value) ];
  toolArguments = [
    "--property=User=rakazo"
    "--property=Group=rakazo"
    "--property=WorkingDirectory=${app}/apps/api"
  ]
  ++ lib.concatLists (lib.mapAttrsToList toProperties (lib.getAttrs sandboxKeys api.serviceConfig))
  ++ map (c: "--property=LoadCredential=${c}") api.serviceConfig.LoadCredential
  ++ lib.mapAttrsToList (n: v: "--setenv=${n}=${toString v}") (
    lib.filterAttrs (n: v: v != null && n != "PATH") api.environment
  );
  # Inside that unit: export the secrets, then run the CLI. bootstrap-owner takes the
  # password on stdin, so that it is in no unit property or command line.
  toolEntry = pkgs.writeShellScript "rakazo-tool" ''
    script=$1
    shift
    if [ "$script" = bootstrap-owner ]; then
      IFS= read -r OWNER_PASSWORD
      export OWNER_PASSWORD
    fi
    exec ${server.rakazoEnv}/bin/rakazo-env ${lib.concatStringsSep "," (fileNamesOf "api")} \
      "$CREDENTIALS_DIRECTORY/secrets" ${
        lib.concatMapStringsSep " " (n: "--credential ${n}") (lib.attrNames cfg.units.api.credentials)
      } --database-url ${lib.escapeShellArg server.databaseUrlTemplate} -- \
      ${nodejs}/bin/node --enable-source-maps "${app}/apps/api/dist/cli/$script.js" "$@"
  '';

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
             rakazo first-account-link
             rakazo bootstrap-owner <email>     (the password is read from stdin)
             rakazo admin <command> [--json]    (rakazo admin help lists them)
      services: postgresql rakazo-migrate rakazo-api rakazo-worker rakazo-web rakazo-supervisor
      EOF
      }
      tool() {
        if [ "$(id -u)" != 0 ]; then
          echo "rakazo: the account tools read the server's secrets; run with sudo" >&2
          exit 1
        fi
        exec systemd-run --quiet --collect --wait --pipe ${lib.escapeShellArgs toolArguments} \
          ''${OWNER_EMAIL:+"--setenv=OWNER_EMAIL=$OWNER_EMAIL"} -- ${toolEntry} "$@"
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
        first-account-link)
          tool first-account-link
          ;;
        bootstrap-owner)
          [ $# -eq 2 ] || { usage; exit 2; }
          if [ -t 0 ]; then
            read -rsp "Password (16 characters or more): " password
            echo >&2
          else
            IFS= read -r password
          fi
          export OWNER_EMAIL=$2
          printf '%s\n' "$password" | tool bootstrap-owner
          ;;
        admin)
          shift
          tool admin "$@"
          ;;
        *)
          usage
          exit 2
          ;;
      esac
    '';
  };

  # Backups older than this many days are deleted.
  backupKeepDays = 7;

  # The database dump comes from services.postgresqlBackup (which this unit starts);
  # this adds the app data and keeps both, per run, in one folder.
  pgBackup = config.services.postgresqlBackup;
  backup = pkgs.writeShellApplication {
    name = "rakazo-backup";
    runtimeInputs = [
      postgresql
    ]
    ++ (with pkgs; [
      coreutils
      findutils
      gnutar
      gzip
      zstd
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

      dump=${lib.escapeShellArg "${toString pgBackup.location}/rakazo.sql"}
      compression=${pgBackup.compression}
      case $compression in
        none) cat "$dump" >"$tmp/rakazo.dump" ;;
        gzip) gzip -dc "$dump.gz" >"$tmp/rakazo.dump" ;;
        zstd) zstd -dc "$dump.zstd" >"$tmp/rakazo.dump" ;;
      esac
      # A custom-format dump can be listed; plain SQL (a host's own pgdumpOptions) ends
      # with pg_dump's closing comment.
      if [ "$(head -c 5 "$tmp/rakazo.dump")" = PGDMP ]; then
        pg_restore --list <"$tmp/rakazo.dump" >/dev/null
      else
        tail -n 5 "$tmp/rakazo.dump" | grep -q 'dump complete'
      fi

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
      find "$dir" -mindepth 1 -maxdepth 1 -type d -name '2*' -mtime "+$((${toString backupKeepDays} - 1))" \
        -exec rm -rf -- {} +
      echo "rakazo-backup: wrote $dir/$stamp"
    '';
  };

  rakazo-update = pkgs.callPackage ../pkgs/rakazo-update.nix {
    compose-drift = pkgs.callPackage ../pkgs/compose-drift.nix { };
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

  options.services.rakazo.server = {
    enable = lib.mkEnableOption "Rakazo, run as native services on this host";

    upstream = mkOption {
      type = types.attrs;
      internal = true;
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

    publicUrl = mkOption {
      type = types.str;
      default = "http://127.0.0.1:${toString cfg.webPort}";
      defaultText = lib.literalExpression ''"http://127.0.0.1:''${toString config.services.rakazo.server.webPort}"'';
      example = "https://rakazo.example.com";
      description = ''
        The origin browsers reach Rakazo at, without a path: sign-in, cookies and
        links are made for it, and the web server accepts its host name. The web
        server listens only on this host (a 127.0.0.1 port, or the socket in
        `webSocketPath`), so anything but the default needs a reverse proxy or
        tunnel in front (see `cloudflare`).
      '';
    };

    webPort = mkOption {
      type = types.port;
      default = 5173;
      description = ''
        Port of the web UI, bound to 127.0.0.1 only. With `webSocketPath` set, nothing listens on it, but it still sets the default `publicUrl`.
      '';
    };

    webSocketPath = mkOption {
      type = types.str;
      default = "";
      example = "/run/rakazo-web/web.sock";
      description = ''
        Serve the web UI on this unix socket instead of a TCP port. systemd creates the
        socket (`rakazo-web.socket`), owned by the web user and its group, mode 0660, and
        the web unit listens on it, so nothing binds a web port. `cloudflare` connects to
        the socket. The socket must be in its own directory, not directly in /run, and
        shorter than 108 bytes (the kernel's limit). The API stays on 127.0.0.1, where the
        web server reaches it.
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
        ]
        (unit: {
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
        The env file every secret comes from: POSTGRES_APP_PASSWORD (hex),
        BETTER_AUTH_SECRET, ENCRYPTION_KEY (64 hex), SCREEN_PROXY_SECRET,
        SANDBOX_SUPERVISOR_TOKEN, plus any provider key such as
        OPENROUTER_API_KEY. How it gets there is up to you: agenix, sops-nix or a
        file you put on the host. `rakazo-secrets generate <file>` writes one. It
        must be outside the Nix store, root-owned, and not readable by group or
        others.

        The module never generates a secret. Each service reads only the names
        upstream gives it. The database logins are made on the host:
        DATABASE_URL from POSTGRES_APP_PASSWORD, and the owner (migrations only)
        by socket peer authentication, with no password.
        `rakazo-secrets validate` checks the file before any service starts.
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
          };
        }
      );
    };

    signups = {
      enable = mkOption {
        type = types.bool;
        default = cfg.oidc != null && cfg.oidc.only;
        defaultText = lib.literalMD "false; true with `oidc.only`, where only the provider's users can sign up";
        description = ''
          Whether anyone who reaches the web UI may sign up. Off by default: make
          the first account with `rakazo first-account-link` or
          `rakazo bootstrap-owner`. The server takes this from its environment on
          every start; the UI cannot change it. Accounts that exist keep signing in
          when it is off.
        '';
      };
      firstAccountSetup = mkOption {
        type = types.bool;
        default =
          !cfg.signups.enable
          && (publicScheme == "https" || publicIsLoopback)
          && cfg.settings.AUTH_PASSWORD_ENABLED != false;
        defaultText = lib.literalMD "true with signups off, password sign-in on, and an https or loopback `publicUrl`";
        description = ''
          Let `rakazo first-account-link` print a one-time link (15 minutes) that
          creates the first account. It closes for good once any account exists.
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
          Emails or `@domain`s allowed to sign up, taken from here on every start,
          like `signups.enable`. A non-empty list makes users verify their email,
          which needs SMTP, so leave it empty on a loopback-only install. With
          `oidc`, it refuses users whose provider does not say `email_verified`.
        '';
      };
    };

    oidc = mkOption {
      default = null;
      description = ''
        Sign users in through an OpenID Connect provider (single sign-on). Register
        `<publicUrl>/api/auth/callback/oidc` there as the redirect URI.
      '';
      type = types.nullOr (
        types.submodule {
          options = {
            issuer = mkOption {
              type = types.strMatching "https://[^?#[:space:]]+";
              example = "https://auth.example.com/application/o/rakazo/";
              description = ''
                The provider's issuer, exactly as its discovery document
                (`<issuer>/.well-known/openid-configuration`) names it, with or
                without the trailing slash: the server compares the two.
              '';
            };
            clientId = mkOption {
              type = types.nonEmptyStr;
              example = "rakazo";
              description = "The client id the provider knows this server by.";
            };
            clientSecretFile = mkOption {
              type = absolutePath;
              example = "/run/secrets/rakazo-oidc";
              description = ''
                A file that holds the client secret and nothing else, outside the Nix
                store. The API gets it as a systemd credential, so root may own it.
              '';
            };
            name = mkOption {
              type = types.nonEmptyStr;
              default = "SSO";
              description = "What the sign-in button calls the provider.";
            };
            only = mkOption {
              type = types.bool;
              default = true;
              description = ''
                Allow no other sign-in: passwords are off, for sign-up and reset too.
                The server makes an account at a user's first sign-in only while
                signups are on, so this turns `signups.enable` on, and the provider
                decides who gets an account. Limit it there: with a provider anyone can
                join, anyone can sign up. `false` keeps passwords beside it, and leaves
                signups off, so only users who have an account can link it.
              '';
            };
          };
        }
      );
    };

    # Upstream's non-secret variables, by upstream's names. The typed keys are declared here;
    # the module assigns the keys it derives from other options, so a conflicting value for one
    # of those is an evaluation error.
    settings = mkOption {
      type = types.submodule {
        freeformType = types.attrsOf (
          types.oneOf [
            types.bool
            types.int
            types.str
            (types.listOf types.str)
          ]
        );
        options = {
          API_PORT = mkOption {
            type = types.port;
            default = 3100;
            description = "Port of the API (used by `rakazo-check`). Always bound to 127.0.0.1 only.";
          };
          AUTH_PASSWORD_ENABLED = mkOption {
            type = types.nullOr types.bool;
            default = null;
            description = ''
              Whether users may sign in with a password. Unset leaves upstream's
              default in place, which `signups.firstAccountSetup` takes to be on.
            '';
          };
          RAKAZO_LOCAL_MAX_TOKENS = mkOption {
            type = types.nullOr types.ints.positive;
            default = null;
            description = ''
              Maximum tokens per reply from the `localModels`. When `localModels`
              is set and this is unset, the module uses 4096.
            '';
          };
          RAKAZO_LOCAL_VISION_MODELS = mkOption {
            type = types.nullOr (types.listOf types.str);
            default = null;
            example = [ "qwen2.5-vl" ];
            description = ''
              Model ids from `localModels.models` that accept images (needed for
              screenshot tools).
            '';
          };
        };
      };
      default = { };
      example = {
        SANDBOX_IDLE_MS = "300000";
      };
      description = ''
        More non-secret upstream variables, by upstream's names. The api and
        worker services get all of them, and web gets the ones it already reads.
        Each value becomes an environment variable: `true` and `false` as they
        are, a list joined with commas, and `null` is left out. A variable a
        service already sets is overridden there too, so `RAKAZO_HOST` reaches
        web's host allowlist and `BETTER_AUTH_URL` replaces api's local default.
        They are written to the Nix store, so never put a key or password here.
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

    # nix-devops's migrate.{enable,snapshot,rollbackOnFailure,snapshotRetention},
    # as the sibling products name them. A submodule, because the library is a module
    # argument, which an option's name must not depend on.
    migrate = mkOption {
      default = { };
      description = "Migrating the database when a new build is deployed.";
      type = types.submodule {
        options = nixosLib.migrate.options {
          what = "the migrations (rakazo-migrate.service, before the api and worker start, which do not if it fails)";
          dumpTool = "pg_dump, custom format";
          where = "in `<stateDir>/premigrate`";
        };
      };
    };

    backup = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Daily local backups of the database (through `services.postgresqlBackup`) and
          the app data.
        '';
      };
      dir = mkOption {
        type = absolutePath;
        default = "/var/backups/rakazo";
        description = "Where backups go, one timestamped root-only folder per run.";
      };
    };

  };

  config = lib.mkIf cfg.enable {
    # The module's own settings. A conflicting value for one of these, set elsewhere, is an
    # evaluation error. The local model's token limit is a default that a host may change.
    services.rakazo.server.settings = {
      SIGNUPS_ENABLED = cfg.signups.enable;
      SIGNUP_ALLOWLIST = cfg.signups.allowlist;
    }
    // lib.optionalAttrs (cfg.oidc != null) {
      AUTH_PASSWORD_ENABLED = !cfg.oidc.only;
      OIDC_CLIENT_ID = cfg.oidc.clientId;
      OIDC_ISSUER = cfg.oidc.issuer;
      OIDC_NAME = cfg.oidc.name;
    }
    // lib.optionalAttrs (cfg.localModels != null) {
      RAKAZO_LOCAL_MODELS = cfg.localModels.models;
      RAKAZO_LOCAL_MODELS_URL = cfg.localModels.url;
      RAKAZO_LOCAL_CONTEXT_WINDOW = cfg.localModels.contextWindow;
      RAKAZO_LOCAL_MAX_TOKENS = lib.mkDefault 4096;
    };

    services.rakazo.server.units.api.credentials = lib.mkIf (cfg.oidc != null) {
      OIDC_CLIENT_SECRET = cfg.oidc.clientSecretFile;
    };

    warnings =
      lib.optional
        (cfg.oidc != null && !cfg.oidc.only && cfg.signups.enable && cfg.signups.allowlist == [ ])
        ''
          services.rakazo.server: with signups.enable and oidc.only = false, anyone who reaches
          the web UI can sign up with a password, whoever the OpenID Connect provider admits.
          Set oidc.only = true, or signups.allowlist.
        '';

    # api, worker and supervisor run as `rakazo`, which owns the app data. The web
    # server and the migration, which have no use for it, get users of their own.
    users.users.rakazo-web = {
      isSystemUser = true;
      group = "rakazo-web";
      description = "Rakazo's web server";
    };
    users.groups.rakazo-web = { };
    users.users.rakazo-migrate = {
      isSystemUser = true;
      group = "rakazo-migrate";
      description = "Rakazo's database migrations";
    };
    users.groups.rakazo-migrate = { };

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
      # Over the module default that follows system.stateVersion; a plain
      # `services.postgresql.package` of the host's own still wins.
      package = lib.mkOverride 900 pkgs.postgresql_18;
      # Rakazo's two roles only; everything else keeps the host's and NixOS's rules.
      # The owner (`rakazo`) logs in over the socket from the migration's own user,
      # and nowhere else: not from the `rakazo` user the api and worker run as.
      authentication = lib.mkBefore ''
        local all rakazo peer map=rakazo-owner
        host all rakazo all reject
        local rakazo rakazo_app scram-sha-256
        local all rakazo_app reject
        host all rakazo_app all reject
      '';
      identMap = ''
        rakazo-owner rakazo-migrate rakazo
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

    services.postgresqlBackup = lib.mkIf cfg.backup.enable {
      enable = true;
      databases = [ "rakazo" ];
      pgdumpOptions = lib.mkDefault "--format=custom";
      compression = lib.mkDefault "none";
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

    # The web UI's socket, held by systemd so connections that arrive while the web unit restarts wait
    # in it instead of failing: systemd creates it, sets who may use it, and removes it when the
    # socket stops. A request already in progress when the web unit stops is still cut.
    systemd.sockets.rakazo-web = lib.mkIf webSocketOn {
      description = "Rakazo's web UI socket";
      wantedBy = [ "sockets.target" ];
      # Creating the socket's parent directory as root would leave it root-owned, so the tmpfiles rule
      # that makes it rakazo-web's must run first.
      after = [ "systemd-tmpfiles-setup.service" ];
      partOf = [ "rakazo.target" ];
      socketConfig = {
        ListenStream = webSocket;
        SocketUser = "rakazo-web";
        SocketGroup = "rakazo-web";
        SocketMode = "0660";
        RemoveOnStop = true;
      };
    };

    systemd.services = {
      # Checks the secrets file before anything reads it, on every start of the stack.
      rakazo-secrets-valid = {
        description = "Check Rakazo's secrets file";
        partOf = [ "rakazo.target" ];
        before = [ "rakazo-migrate.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${rakazo-secrets}/bin/rakazo-secrets validate ${cfg.secretsFile}";
        }
        // harden { };
      };

      # Creates the schema and the runtime login, behind a snapshot that a failure is
      # rolled back to. The API and worker require it, so they stop before it runs again
      # and stay down if it fails.
      rakazo-migrate = {
        description = "Migrate Rakazo's database";
        partOf = [ "rakazo.target" ];
        requires = [
          "postgresql.service"
          "rakazo-secrets-valid.service"
        ];
        after = [
          "postgresql.target"
          "rakazo-secrets-valid.service"
        ];
        environment = {
          NODE_ENV = "production";
          RAKAZO_ENV_FILE = "none";
          RAKAZO_DB_PACKAGE_DIR = "${app}/packages/db";
          PRISMA_SCHEMA_ENGINE_BINARY = "${pkgs.prisma-engines}/bin/schema-engine";
          DATABASE_MIGRATION_URL = migrationUrl;
        };
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          User = "rakazo-migrate";
          Group = "rakazo-migrate";
          WorkingDirectory = "${app}/apps/api";
          TimeoutStartSec = migrateTimeout;
        }
        // hardenNode [ snapshotDir ]
        // secretsFor "migrate" [ "DATABASE_URL" ] (
          # Also with migrate.enable = false: the api and worker then do not wait for it,
          # and `systemctl start rakazo-migrate` is how it is run by hand.
          lib.getExe migrateFlow
        );
      };

      rakazo-api = {
        description = "Rakazo API";
        partOf = [ "rakazo.target" ];
        requires = startRequires;
        after = [ "rakazo-migrate.service" ] ++ lib.remove "rakazo-migrate.service" startRequires;
        environment = apiEnvironment;
        serviceConfig = {
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = app;
          ExecStartPost = "${waitHttp}/bin/rakazo-wait-http ${apiUrl}/health";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (startTimeout + 30)}s";
          # Stop on SIGUSR2 so a run in progress can drain (upstream's stop signal).
          KillSignal = "SIGUSR2";
          TimeoutStopSec = "600s";
        }
        // hardenNode [ dataDir ]
        //
          secretsFor "api" (fileNamesOf "api")
            "${nodejs}/bin/node --enable-source-maps ${app}/apps/api/dist/index.js";
      };

      rakazo-worker = {
        description = "Rakazo background worker";
        partOf = [ "rakazo.target" ];
        requires = startRequires;
        after = [ "rakazo-migrate.service" ] ++ lib.remove "rakazo-migrate.service" startRequires;
        environment = workerEnvironment;
        serviceConfig = {
          User = "rakazo";
          Group = "rakazo";
          WorkingDirectory = app;
          ExecStartPost = "${waitWorker}";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (startTimeout + 30)}s";
          # The worker drains on SIGTERM, systemd's default. (It does not handle
          # the api's SIGUSR2, which would kill it where it stands.)
          TimeoutStopSec = "600s";
        }
        // hardenNode [ dataDir ]
        //
          secretsFor "worker" (fileNamesOf "worker")
            "${nodejs}/bin/node --enable-source-maps --max-semi-space-size=64 ${app}/apps/worker/dist/index.js";
      };

      rakazo-worker-health = {
        description = "Check the Rakazo worker's heartbeat";
        # The heartbeat is a file in the worker's private /tmp.
        unitConfig = {
          JoinsNamespaceOf = "rakazo-worker.service";
          OnFailure = "rakazo-worker-restart.service";
        };
        serviceConfig = {
          Type = "oneshot";
          User = "rakazo";
          Group = "rakazo";
          ExecStart = "${watchWorker}";
        }
        // hardenNode [ ];
      };

      rakazo-worker-restart = {
        description = "Restart an unhealthy Rakazo worker";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${pkgs.systemd}/bin/systemctl try-restart --no-block rakazo-worker.service";
        }
        // harden { };
      };

      rakazo-web = {
        description = "Rakazo web UI";
        partOf = [ "rakazo.target" ];
        requires = [ "rakazo-api.service" ] ++ lib.optional webSocketOn "rakazo-web.socket";
        after = [ "rakazo-api.service" ] ++ lib.optional webSocketOn "rakazo-web.socket";
        environment = webEnvironment;
        serviceConfig = {
          User = "rakazo-web";
          Group = "rakazo-web";
          WorkingDirectory = "${app}/apps/web";
          # The asset archive is written inside the (read-only) package; bind the
          # state folder over the directory the package ships for it.
          BindPaths = [ "${webAssetsDir}:${app}/apps/web/asset-archive" ];
          ExecStartPost = "${waitHttp}/bin/rakazo-wait-http ${webHealthCheck}";
          Restart = "on-failure";
          RestartSec = 5;
          TimeoutStartSec = "${toString (startTimeout + 30)}s";
        }
        // hardenNode [ webAssetsDir ]
        // secretsFor "web" (fileNamesOf "web") webCommand;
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
        }
        // harden {
          capabilities = [ "CAP_NET_ADMIN" ];
          addressFamilies = [
            "AF_UNIX"
            "AF_NETLINK"
          ];
        };
      };

      rakazo-backup = lib.mkIf cfg.backup.enable {
        description = "Back up Rakazo's database and app data";
        requires = [ "postgresqlBackup-rakazo.service" ];
        after = [
          "postgresqlBackup-rakazo.service"
          "rakazo.target"
        ];
        serviceConfig = {
          Type = "oneshot";
          UMask = "0077";
          ExecStart = "${backup}/bin/rakazo-backup";
        }
        // harden {
          readWritePaths = [ cfg.backup.dir ];
          # Reads the app data and the dump, which belong to other users.
          capabilities = [ "CAP_DAC_READ_SEARCH" ];
        };
      };

      postgresqlBackup-rakazo = lib.mkIf cfg.backup.enable {
        serviceConfig = harden {
          readWritePaths = [ (toString pgBackup.location) ];
          # The server's own user: leave its shared memory alone.
          overrides.RemoveIPC = false;
        };
      };
    };

    systemd.timers.rakazo-worker-health = {
      wantedBy = [ "rakazo.target" ];
      partOf = [ "rakazo.target" ];
      timerConfig = {
        OnActiveSec = "2min";
        OnUnitActiveSec = "1min";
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
      "d ${webAssetsDir} 0700 rakazo-web rakazo-web -"
      "Z ${webAssetsDir} - rakazo-web rakazo-web -"
      "d ${snapshotDir} 0700 rakazo-migrate rakazo-migrate -"
    ]
    ++ lib.optional cfg.backup.enable "d ${cfg.backup.dir} 0755 root root -"
    # The ':' prefix leaves the mode and owner of an existing directory alone: a socket placed in a
    # directory another service made must not re-own it, and a new directory gets these settings.
    ++ lib.optional webSocketOn "d ${builtins.dirOf webSocket} :0750 :rakazo-web :rakazo-web -";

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
          services.rakazo.server: the image lock is at commit ${imageLock.rev} but
          services.rakazo.server.upstream is at ${cfg.upstream.rev or "(no rev)"}. The
          bot computer image and the server must come from the same commit:
          run rakazo-update in this repo to move both together, or point
          services.rakazo.server.upstream at the commit image-lock.json records.
        '';
      }
      {
        assertion = publicUrlMatch != null;
        message = ''
          services.rakazo.server.publicUrl must be an origin such as
          "https://rakazo.example.com": a scheme, a host and an optional port,
          with no path or trailing slash.
        '';
      }
      {
        assertion = !(lib.hasPrefix builtins.storeDir cfg.secretsFile);
        message = "services.rakazo.server.secretsFile is in the Nix store, which every user can read.";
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
          services.rakazo.server.units.*.credentials takes environment variable names, and
          paths outside the Nix store (which every user can read).
        '';
      }
      {
        assertion = !webSocketOn || builtins.stringLength webSocket < 108;
        message = "services.rakazo.server.webSocketPath is too long: a unix socket path must be shorter than 108 bytes.";
      }
      {
        # systemd reads the path as a word of the health check's command line, so nothing that
        # would split or expand it (spaces, quotes, `%`, `$`) is allowed.
        assertion = !webSocketOn || builtins.match "/[A-Za-z0-9._/+-]+" webSocket != null;
        message = "services.rakazo.server.webSocketPath may contain only letters, digits and . _ / + -.";
      }
      {
        assertion = !webSocketOn || !(lib.hasPrefix "${cfg.stateDir}/" webSocket);
        message = "services.rakazo.server.webSocketPath must not be inside services.rakazo.server.stateDir, whose folders have rules of their own.";
      }
      {
        # The vision models are picked from the models the server offers.
        assertion =
          cfg.localModels == null
          || cfg.settings.RAKAZO_LOCAL_VISION_MODELS == null
          || lib.all (m: lib.elem m cfg.localModels.models) cfg.settings.RAKAZO_LOCAL_VISION_MODELS;
        message = ''
          services.rakazo.server.settings.RAKAZO_LOCAL_VISION_MODELS names a model that is not in
          services.rakazo.server.localModels.models: every vision model must be one the server offers.
        '';
      }
    ]
    ++ sockets.assertions;
  };
}
