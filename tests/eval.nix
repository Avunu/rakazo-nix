# Evaluates minimal NixOS systems with the module, without building them.
# Forcing each toplevel's drvPath runs every module assertion.
{
  lib,
  nixpkgs,
  nixosModules,
  runCommand,
  system,
  # The image lock, at the repo root. Kept in sync with the module's copy by
  # the lock/upstream assertion this file checks.
  imageLock,
}:
let
  rakazoModule = nixosModules.server;
  secretsFile = "/run/agenix/rakazo.env";

  evalHostWith =
    base: extra:
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        rakazoModule
        nixosModules.desktop
        {
          boot.loader.grub.device = "nodev";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "26.11";
          # What a desktop host's module turns on. The module turns the socket back off.
          virtualisation.podman = {
            enable = true;
            dockerCompat = true;
            dockerSocket.enable = true;
          };
        }
        base
        extra
      ];
    }).config;
  # What agenix gives a real host.
  evalHost = evalHostWith { services.rakazo-nix.secretsFile = secretsFile; };

  evaluates = config: builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath;

  failedAssertions = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);

  enabled = evalHost {
    services.rakazo-nix = {
      enable = true;
      dockerUsers = [ "alice" ];
    };
    users.users.alice.isNormalUser = true;
  };
  disabled = evalHost { };
  podmanSocketBack = evalHost {
    services.rakazo-nix.enable = true;
    virtualisation.podman.dockerSocket.enable = lib.mkOverride 10 true;
  };

  configured = evalHost {
    services.rakazo-nix = {
      enable = true;
      computer.memory = "none";
      localModels = {
        models = [
          "qwen3:4b"
          "qwen3-vl"
        ];
        url = "http://192.168.1.10:11434/v1";
        visionModels = [ "qwen3-vl" ];
      };
      signups = {
        enable = false;
        allowlist = [ "@example.com" ];
      };
      backup.enable = false;
      extraSettings = {
        RAKAZO_HOST = "host.tailnet.ts.net";
        BETTER_AUTH_URL = "https://host.tailnet.ts.net";
        SANDBOX_IDLE_MS = "300000";
      };
    };
  };
  altPort = evalHost {
    services.rakazo-nix = {
      enable = true;
      apiPort = 4321;
    };
  };
  openSignups = evalHost {
    services.rakazo-nix = {
      enable = true;
      signups.enable = true;
    };
  };
  noMigrate = evalHost {
    services.rakazo-nix = {
      enable = true;
      migrate.enable = false;
    };
  };
  published = evalHost {
    services.rakazo-nix = {
      enable = true;
      publicUrl = "https://rakazo.example.com";
    };
  };
  pathUrl = evalHost {
    services.rakazo-nix = {
      enable = true;
      publicUrl = "https://rakazo.example.com/app";
    };
  };
  tunnelled = evalHost {
    services.rakazo-nix = {
      enable = true;
      cloudflare = {
        enable = true;
        tunnel = "example";
        credentialsFile = "/run/secrets/cloudflared.json";
        hostname = "rakazo.example.com";
      };
    };
  };
  # A local checkout has no rev; the lock pins the images, so evaluation
  # doesn't need one.
  noRev = evalHost {
    services.rakazo-nix = {
      enable = true;
      upstream = lib.mkForce { outPath = enabled.services.rakazo-nix.upstream.outPath; };
    };
  };
  notIsolated = evalHost {
    services.rakazo-nix = {
      enable = true;
      computer.network.isolate = false;
    };
  };
  badPool = evalHost {
    services.rakazo-nix = {
      enable = true;
      computer.network.pool = "172.30.0.0/25";
    };
  };
  # Secrets come only from secretsFile; there is no generated fallback.
  noSecretsFile = evalHostWith { } { services.rakazo-nix.enable = true; };
  # The bridges make no key of their own either.
  bridgeWithoutKey = evalHost {
    services.rakazo-nix = {
      enable = true;
      connectors.beeper.enable = true;
    };
  };
  bridgesWithKeys = evalHost {
    services.rakazo-nix = {
      enable = true;
      connectors.beeper = {
        enable = true;
        keyFile = "/run/agenix/beeper-bridge-key";
      };
    };
  };

  noComputers = evalHost {
    services.rakazo-nix = {
      enable = true;
      computers.provider = "none";
    };
  };
  # What another module adds to the api and worker. The names are made up, so that no real
  # module's definitions collide with these.
  contributed = evalHost {
    services.rakazo-nix = {
      enable = true;
      computers.provider = "none";
      units.api = {
        environment.EXAMPLE_URL = "https://127.0.0.1:8443";
        credentials.EXAMPLE_KEY = "/var/lib/example/client.key";
      };
      units.worker.environment.EXAMPLE_URL = "https://127.0.0.1:8443";
    };
  };
  incus = evalHost {
    services.rakazo-nix = {
      enable = true;
      computers.provider = "incus";
    };
  };
  # The connector's token lives in the server's state folder when both are on one host.
  movedState = evalHost {
    services.rakazo-nix = {
      enable = true;
      stateDir = "/srv/rakazo";
      connectors.beeper = {
        enable = true;
        keyFile = "/run/agenix/beeper-bridge-key";
      };
    };
  };
  storeCredential = evalHost {
    services.rakazo-nix = {
      enable = true;
      units.api.credentials.SOME_KEY = "${builtins.storeDir}/key";
    };
  };

  # A user's machine: the desktop module and no server.
  desktopOnly =
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        nixosModules.desktop
        {
          boot.loader.grub.device = "nodev";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "26.11";
          users.users.alice.isNormalUser = true;
          services.rakazo-nix = {
            connectors.beeper = {
              enable = true;
              keyFile = "/run/agenix/beeper-bridge-key";
            };
            meetings = {
              enable = true;
              user = "alice";
            };
          };
        }
      ];
    }).config;

  # The lock and the upstream pin must agree: here upstream is moved while
  # the lock still records the old commit.
  otherCommit = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
  revMismatch = evalHost {
    services.rakazo-nix = {
      enable = true;
      upstream = lib.mkForce {
        outPath = enabled.services.rakazo-nix.upstream.outPath;
        rev = otherCommit;
      };
    };
  };
  # The images are packages: any image tarball can replace the computer image.
  swapped = evalHost {
    services.rakazo-nix = {
      enable = true;
      images.computer =
        nixpkgs.legacyPackages.${system}.runCommand "fake-computer-image" { }
          "touch $out";
    };
  };

  daemon = enabled.virtualisation.docker.daemon.settings;
  unit = config: name: config.systemd.services."rakazo-${name}";
  envOf = config: name: (unit config name).environment;
  # The names a unit's secrets wrapper hands it: `rakazo-env <names> <file> -- <command>`.
  secretNames =
    config: name:
    lib.splitString "," (lib.elemAt (lib.splitString " " (unit config name).serviceConfig.ExecStart) 1);
  has =
    env: name: value:
    env ? ${name} && env.${name} == value;
  # The units that read the secrets file.
  secretUnits = [
    "migrate"
    "api"
    "worker"
    "web"
    "supervisor"
  ];

  expect = name: ok: if ok then name else throw "rakazo eval check failed: ${name}";

  imageRefOf =
    key:
    let
      l = imageLock.images.${key};
    in
    "${l.name}:${l.tag}";

  results = [
    (expect "enabled system evaluates" (evaluates enabled != ""))
    (expect "configured system evaluates" (evaluates configured != ""))
    (expect "disabled system evaluates" (evaluates disabled != ""))
    (expect "a local checkout without a rev evaluates" (evaluates noRev != ""))
    (expect "disabled leaves Podman's docker socket alone" (
      disabled.virtualisation.podman.dockerSocket.enable && !disabled.virtualisation.docker.enable
    ))
    (expect "enabled runs Docker and keeps Podman's compat socket off" (
      enabled.virtualisation.docker.enable
      && enabled.virtualisation.podman.enable
      && !enabled.virtualisation.podman.dockerCompat
      && !enabled.virtualisation.podman.dockerSocket.enable
    ))
    (expect "daemon matches upstream docker-daemon.json" (
      daemon.live-restore
      && daemon.log-driver == "local"
      &&
        daemon.log-opts == {
          max-size = "10m";
          max-file = "3";
        }
      && daemon.no-new-privileges
      && !daemon.userland-proxy
    ))
    (expect "dockerUsers join the docker group" (lib.elem "alice" enabled.users.groups.docker.members))
    (expect "the units start in order: secrets check, migration, then the services" (
      lib.elem "rakazo-migrate.service" enabled.systemd.services.rakazo-secrets-valid.before
      && lib.elem "rakazo-migrate.service" (unit enabled "api").requires
      && lib.elem "rakazo-migrate.service" (unit enabled "api").after
      && lib.elem "rakazo-migrate.service" (unit enabled "worker").requires
      && lib.elem "rakazo-migrate.service" (unit enabled "worker").after
      && lib.elem "rakazo-api.service" (unit enabled "web").after
      && lib.elem "rakazo-computer-image.service" (unit enabled "supervisor").after
      && lib.elem "rakazo-supervisor.service" (unit enabled "computer-image").before
    ))
    (expect "migrate is a one-shot that the API requires and the target doesn't start" (
      (unit enabled "migrate").serviceConfig.Type == "oneshot"
      && (unit enabled "migrate").serviceConfig.RemainAfterExit
      && lib.all (s: lib.elem "rakazo-${s}.service" enabled.systemd.targets.rakazo.wants) [
        "api"
        "worker"
        "web"
        "supervisor"
      ]
      && !(lib.elem "rakazo-migrate.service" enabled.systemd.targets.rakazo.wants)
    ))
    (expect "every unit that reads secrets gets the secrets file and nothing else" (
      lib.all (
        s: lib.elem "secrets:${secretsFile}" (unit enabled s).serviceConfig.LoadCredential
      ) secretUnits
    ))
    (expect "no unit gets an owner password, and the owner logs in by peer from the migrate user" (
      lib.all (
        s:
        !(lib.elem "DATABASE_MIGRATION_URL" (secretNames enabled s))
        && !(lib.elem "POSTGRES_PASSWORD" (secretNames enabled s))
      ) secretUnits
      && !(enabled.systemd.services ? rakazo-db-password)
      &&
        has (envOf enabled "migrate") "DATABASE_MIGRATION_URL"
          "postgres://rakazo@localhost:5432/rakazo?host=/run/postgresql"
      && (unit enabled "migrate").serviceConfig.User == "rakazo-migrate"
      && lib.hasInfix "rakazo-owner rakazo-migrate rakazo" enabled.services.postgresql.identMap
      && lib.hasInfix "local all rakazo peer map=rakazo-owner" enabled.services.postgresql.authentication
      && lib.hasInfix "host all rakazo all reject" enabled.services.postgresql.authentication
      && lib.hasInfix "local all rakazo_app reject" enabled.services.postgresql.authentication
      && lib.hasInfix "host all rakazo_app all reject" enabled.services.postgresql.authentication
    ))
    (expect "PostgreSQL 18, loopback only" (
      lib.versions.major enabled.services.postgresql.package.version == "18"
      && !enabled.services.postgresql.enableTCPIP
    ))
    (expect "web and the migration run as their own users" (
      (unit enabled "web").serviceConfig.User == "rakazo-web"
      && lib.all (s: (unit enabled s).serviceConfig.User == "rakazo") [
        "api"
        "worker"
        "supervisor"
      ]
    ))
    (expect "the worker never sees the auth or screen-proxy secrets" (
      !(lib.elem "BETTER_AUTH_SECRET" (secretNames enabled "worker"))
      && !(lib.elem "SCREEN_PROXY_SECRET" (secretNames enabled "worker"))
    ))
    (expect "each service gets the secrets it reads" (
      lib.elem "BETTER_AUTH_SECRET" (secretNames enabled "api")
      && lib.elem "DATABASE_URL" (secretNames enabled "api")
      && lib.elem "SCREEN_PROXY_SECRET" (secretNames enabled "web")
      && lib.elem "SANDBOX_SUPERVISOR_TOKEN" (secretNames enabled "supervisor")
      && !(lib.elem "DATABASE_URL" (secretNames enabled "supervisor"))
      && lib.all (s: lib.hasInfix " --database-url " (unit enabled s).serviceConfig.ExecStart) [
        "migrate"
        "api"
        "worker"
      ]
      && !(lib.hasInfix "--database-url" (unit enabled "web").serviceConfig.ExecStart)
    ))
    (expect "the secrets file is checked before anything reads it" (
      lib.elem "rakazo-supervisor.service" enabled.systemd.services.rakazo-secrets-valid.before
      && lib.hasInfix "rakazo-secrets validate ${secretsFile}" (unit enabled "secrets-valid")
      .serviceConfig.ExecStart
    ))
    (expect "every Rakazo unit is sandboxed" (
      lib.all
        (
          name:
          let
            c = enabled.systemd.services.${name}.serviceConfig;
          in
          c.ProtectSystem or "" == "strict" && c ? NoNewPrivileges && c ? CapabilityBoundingSet
        )
        (
          lib.filter (n: lib.hasPrefix "rakazo-" n || n == "postgresqlBackup-rakazo") (
            lib.attrNames enabled.systemd.services
          )
        )
    ))
    (expect "the worker drains on SIGTERM and gets 600s; the api keeps its drain signal" (
      !((unit enabled "worker").serviceConfig ? KillSignal)
      && (unit enabled "worker").serviceConfig.TimeoutStopSec == "600s"
      && (unit enabled "api").serviceConfig.KillSignal == "SIGUSR2"
      && has (envOf enabled "worker") "RUN_DRAIN_ENABLED" "true"
    ))
    (expect "the worker's health check is used at start and then by a timer" (
      (unit enabled "worker").serviceConfig ? ExecStartPost
      && enabled.systemd.timers ? rakazo-worker-health
      && (unit enabled "worker-health").unitConfig.JoinsNamespaceOf == "rakazo-worker.service"
    ))
    (expect "the migration runs behind the snapshot flow, which can be turned off" (
      lib.hasInfix "/bin/rakazo-migrate" (unit enabled "migrate").serviceConfig.ExecStart
      && enabled.services.rakazo-nix.migrate.snapshot
      && enabled.services.rakazo-nix.migrate.rollbackOnFailure
      && enabled.services.rakazo-nix.migrate.snapshotRetention == 3
      && !(lib.elem "rakazo-migrate.service" (unit noMigrate "api").requires)
      && evaluates noMigrate != ""
    ))
    (expect
      "migrate.enable = false still leaves a migration to run by hand, and the secrets are still checked"
      (
        lib.hasInfix "/bin/rakazo-migrate" (unit noMigrate "migrate").serviceConfig.ExecStart
        && (unit noMigrate "migrate").wantedBy == [ ]
        && lib.elem "rakazo-secrets-valid.service" (unit noMigrate "api").requires
        && lib.elem "rakazo-secrets-valid.service" (unit noMigrate "worker").requires
      )
    )
    (expect "signups are off by default, and the first account is made by a one-time link" (
      has (envOf enabled "api") "SIGNUPS_ENABLED" "false"
      && has (envOf enabled "api") "RAKAZO_FIRST_ACCOUNT_SETUP" "true"
      && !(envOf openSignups "api" ? RAKAZO_FIRST_ACCOUNT_SETUP)
    ))
    (expect "publicUrl is the origin of every link, and the web server accepts its host" (
      has (envOf enabled "api") "WEB_ORIGIN" "http://127.0.0.1:5173"
      && has (envOf enabled "web") "RAKAZO_HOST" "localhost"
      && has (envOf published "api") "WEB_ORIGIN" "https://rakazo.example.com"
      && has (envOf published "api") "BETTER_AUTH_URL" "https://rakazo.example.com"
      && has (envOf published "api") "API_URL" "https://rakazo.example.com"
      && has (envOf published "web") "RAKAZO_HOST" "rakazo.example.com"
      && lib.hasInfix "http://127.0.0.1:5173/" (unit published "web").serviceConfig.ExecStartPost
      && lib.any (lib.hasInfix "publicUrl") (failedAssertions pathUrl)
    ))
    (expect "the cloudflare option runs a tunnel to the loopback web server" (
      let
        c = tunnelled.services.cloudflared;
      in
      evaluates tunnelled != ""
      && c.enable
      && c.tunnels.example.credentialsFile == "/run/secrets/cloudflared.json"
      && c.tunnels.example.default == "http_status:404"
      && c.tunnels.example.ingress."rakazo.example.com" == "http://127.0.0.1:5173"
      && tunnelled.services.rakazo-nix.publicUrl == "https://rakazo.example.com"
      && !enabled.services.cloudflared.enable
    ))
    (expect "options reach the API and the supervisor" (
      has (envOf configured "supervisor") "RAKAZO_COMPUTER_MEMORY" "none"
      && has (envOf configured "api") "RAKAZO_LOCAL_MODELS" "qwen3:4b,qwen3-vl"
      && has (envOf configured "api") "RAKAZO_LOCAL_MODELS_URL" "http://192.168.1.10:11434/v1"
      && has (envOf configured "api") "RAKAZO_LOCAL_VISION_MODELS" "qwen3-vl"
      && has (envOf configured "api") "SIGNUPS_ENABLED" "false"
      && has (envOf openSignups "api") "SIGNUPS_ENABLED" "true"
      && has (envOf configured "api") "SIGNUP_ALLOWLIST" "@example.com"
    ))
    (expect "the API carries its settings and the web unit doesn't" (
      has (envOf enabled "api") "SECRET_STORE" "encrypted"
      && has (envOf enabled "api") "SECRET_STORE" "encrypted"
      && !(envOf enabled "api" ? RAKAZO_LOCAL_MODELS)
      && !(envOf enabled "web" ? SIGNUPS_ENABLED)
    ))
    (expect "extraSettings override the manifest's own variables" (
      has (envOf configured "web") "RAKAZO_HOST" "host.tailnet.ts.net"
      && has (envOf configured "api") "BETTER_AUTH_URL" "https://host.tailnet.ts.net"
      && has (envOf configured "api") "SANDBOX_IDLE_MS" "300000"
      && !(envOf configured "web" ? SANDBOX_IDLE_MS)
    ))
    (expect "Compose-only values stay out of the host units" (
      lib.all
        (
          s:
          !(envOf enabled s ? EMAIL_COPY_DIR)
          && !(envOf enabled s ? RAKAZO_LOOPBACK_HOST)
          && !(envOf enabled s ? INGRESS_UPSTREAM_URL)
          && !(envOf enabled s ? RAKAZO_UPDATER_URL)
        )
        [
          "api"
          "worker"
        ]
    ))
    (expect "services listen on loopback, on the configured ports" (
      has (envOf enabled "api") "API_HOST" "127.0.0.1"
      && has (envOf enabled "web") "WEB_HOST" "127.0.0.1"
      && has (envOf enabled "supervisor") "SUPERVISOR_HOST" "127.0.0.1"
      && has (envOf altPort "api") "API_PORT" "4321"
    ))
    (expect "the supervisor asks for the locked computer image and limits" (
      has (envOf enabled "supervisor") "RAKAZO_COMPUTER_IMAGE" (imageRefOf "computer")
      && has (envOf enabled "supervisor") "RAKAZO_COMPUTER_MEMORY" "1536m"
      && has (envOf enabled "supervisor") "DOCKER_SOCKET" "/var/run/docker.sock"
      && has (envOf enabled "supervisor") "SANDBOX_COMPUTER_EGRESS" "open"
      # Bot screens are published on loopback: the web server is a host process.
      && has (envOf enabled "supervisor") "SANDBOX_SCREEN_NETWORK" "published"
    ))
    (expect "the services wait for their health checks inside the start job" (
      lib.hasInfix "127.0.0.1:3100/health" (unit enabled "api").serviceConfig.ExecStartPost
      && lib.hasInfix "127.0.0.1:5173/" (unit enabled "web").serviceConfig.ExecStartPost
      && lib.hasInfix "127.0.0.1:7091/health" (unit enabled "supervisor").serviceConfig.ExecStartPost
      && (unit enabled "migrate").serviceConfig.TimeoutStartSec == "infinity"
      && lib.all (s: (unit enabled s).serviceConfig.TimeoutStartSec == "330s") [
        "api"
        "web"
        "supervisor"
      ]
    ))
    (expect "app data is a tmpfiles-owned host folder owned by the service user" (
      lib.elem "d /var/lib/rakazo/appdata 0700 rakazo rakazo -" enabled.systemd.tmpfiles.rules
      && lib.elem "Z /var/lib/rakazo/appdata - rakazo rakazo -" enabled.systemd.tmpfiles.rules
    ))
    (expect "the web's asset archive is a writable folder bound over the read-only package's" (
      lib.elem "/var/lib/rakazo/webassets:${enabled.services.rakazo-nix.package}/apps/web/asset-archive" (unit enabled "web")
      .serviceConfig.BindPaths
      && lib.elem "d /var/lib/rakazo/webassets 0700 rakazo-web rakazo-web -" enabled.systemd.tmpfiles.rules
    ))
    (expect "docker auto-prune is on, weekly, all, and never touches volumes" (
      enabled.virtualisation.docker.autoPrune.enable
      && enabled.virtualisation.docker.autoPrune.dates == "weekly"
      && enabled.virtualisation.docker.autoPrune.flags == [ "--all" ]
      && !enabled.virtualisation.docker.autoPrune.allVolumes.enable
      && !(lib.elem "--volumes" enabled.virtualisation.docker.autoPrune.flags)
    ))
    (expect "a lock/upstream commit mismatch fails naming both commits" (
      lib.any (
        m: lib.hasInfix "commit ${imageLock.rev} but" m && lib.hasInfix "upstream is at ${otherCommit}" m
      ) (failedAssertions revMismatch)
    ))
    (expect "the computer image is a plain package that can be swapped" (
      swapped.services.rakazo-nix.images.computer.name == "fake-computer-image" && evaluates swapped != ""
    ))
    (expect "secretsFile is required" (!(builtins.tryEval (evaluates noSecretsFile)).success))
    (expect "the bridges read agenix keys and generate none" (
      !(bridgesWithKeys.systemd.services ? beeper-bridge-key)
      && lib.elem "bridge-key:/run/agenix/beeper-bridge-key" bridgesWithKeys.systemd.services.beeper-bridge.serviceConfig.LoadCredential
      && evaluates bridgesWithKeys != ""
      && lib.any (lib.hasInfix "connectors.beeper.keyFile") (failedAssertions bridgeWithoutKey)
    ))
    (expect "the desktop module alone runs the connector and no server" (
      evaluates desktopOnly != ""
      && desktopOnly.systemd.services ? beeper-bridge
      && desktopOnly.systemd.services ? meeting-transcribe
      && !(desktopOnly.systemd.services ? rakazo-api)
      && !desktopOnly.virtualisation.docker.enable
      && lib.elem "d /var/lib/rakazo 0755 root root -" desktopOnly.systemd.tmpfiles.rules
    ))
    (expect "a server host's rakazo-check also checks its connector" (
      bridgesWithKeys.services.rakazo-nix.hostCheck.args.beeperBridgeUrl == "http://127.0.0.1:23380"
      && enabled.services.rakazo-nix.hostCheck.args == { }
    ))
    (expect "without the docker provider there is no Docker, supervisor, image or bot firewall" (
      evaluates noComputers != ""
      && !noComputers.virtualisation.docker.enable
      && noComputers.virtualisation.podman.dockerSocket.enable
      && lib.all (n: !(noComputers.systemd.services ? ${n})) [
        "rakazo-supervisor"
        "rakazo-computer-image"
        "rakazo-computer-firewall"
      ]
      && !(lib.elem "rakazo-supervisor.service" noComputers.systemd.targets.rakazo.wants)
      && !(lib.elem "rakazo-supervisor.service" (unit noComputers "api").after)
      && has (envOf noComputers "api") "SANDBOX_PROVIDER" "none"
      && has (envOf noComputers "worker") "SANDBOX_PROVIDER" "none"
      && has (envOf enabled "api") "SANDBOX_PROVIDER" "docker"
    ))
    (expect "the incus provider tells the api and worker, with no Docker" (
      evaluates incus != ""
      && !incus.virtualisation.docker.enable
      && has (envOf incus "api") "SANDBOX_PROVIDER" "incus"
      && has (envOf incus "worker") "SANDBOX_PROVIDER" "incus"
    ))
    (expect "the connector's token follows the server's stateDir" (
      lib.elem "beeper-token:/srv/rakazo/beeper-token" movedState.systemd.services.beeper-bridge.serviceConfig.LoadCredential
      && movedState.services.rakazo-nix.hostCheck.args.beeperTokenFile == "/srv/rakazo/beeper-token"
    ))
    (expect "a module's environment and credentials reach the units it names, and no other" (
      evaluates contributed != ""
      && has (envOf contributed "api") "EXAMPLE_URL" "https://127.0.0.1:8443"
      && has (envOf contributed "worker") "EXAMPLE_URL" "https://127.0.0.1:8443"
      && !(envOf contributed "web" ? EXAMPLE_URL)
      && lib.elem "EXAMPLE_KEY:/var/lib/example/client.key" (unit contributed "api")
      .serviceConfig.LoadCredential
      && lib.hasInfix " --credential EXAMPLE_KEY " (unit contributed "api").serviceConfig.ExecStart
      && !(lib.hasInfix "--credential" (unit contributed "worker").serviceConfig.ExecStart)
    ))
    (expect "a credential from the Nix store is refused" (
      lib.any (lib.hasInfix "units.*.credentials") (failedAssertions storeCredential)
    ))
    (expect "the computer image loads before the supervisor and after every prune" (
      lib.elem "docker-prune.service" enabled.systemd.services.rakazo-computer-image.wantedBy
      && lib.elem "rakazo-supervisor.service" enabled.systemd.services.rakazo-computer-image.before
      && lib.hasInfix "rakazo-computer-image" enabled.systemd.services.rakazo-computer-image.serviceConfig.ExecStart
    ))
    (expect "bot networks come from the pool and the firewall confines them" (
      daemon.default-address-pools == [
        {
          base = "172.30.0.0/16";
          size = 24;
        }
      ]
      && enabled.systemd.services ? rakazo-computer-firewall
      && lib.elem "docker.service" enabled.systemd.services.rakazo-computer-firewall.before
    ))
    (expect "host TCP mitigation drops IP-option TCP and turns mptcp off" (
      enabled.systemd.services ? rakazo-tcp-mitigation
      && enabled.boot.kernel.sysctl."net.mptcp.enabled" == 0
    ))
    (expect "isolation off leaves Docker's pools and the firewall alone" (
      !(notIsolated.virtualisation.docker.daemon.settings ? default-address-pools)
      && !(notIsolated.systemd.services ? rakazo-computer-firewall)
    ))
    (expect "a pool smaller than /24 is refused" (
      lib.any (lib.hasInfix "computer.network.pool") (failedAssertions badPool)
    ))
    (expect "backups: a daily timer by default, none when disabled" (
      enabled.systemd.timers ? rakazo-backup
      && enabled.systemd.timers.rakazo-backup.timerConfig.OnCalendar == "daily"
      && !(configured.systemd.timers ? rakazo-backup)
      && !(configured.systemd.services ? rakazo-backup)
      && enabled.services.postgresqlBackup.databases == [ "rakazo" ]
      && lib.elem "postgresqlBackup-rakazo.service" (unit enabled "backup").requires
      && !configured.services.postgresqlBackup.enable
    ))
    (expect "Podman socket turned back on fails with a message naming services.rakazo-nix" (
      lib.any (lib.hasInfix "services.rakazo-nix") (failedAssertions podmanSocketBack)
    ))
  ];

  # Building these proves the scripts pass shellcheck; the system itself is
  # only evaluated.
  wrapper = lib.findFirst (
    p: p.name or "" == "rakazo"
  ) (throw "no rakazo wrapper") enabled.environment.systemPackages;
  backupScript = enabled.systemd.services.rakazo-backup.serviceConfig.ExecStart;
in
runCommand "rakazo-eval" { } ''
  printf '%s\n' ${lib.escapeShellArgs results}
  test -x ${wrapper}/bin/rakazo
  test -x ${backupScript}
  touch $out
''
