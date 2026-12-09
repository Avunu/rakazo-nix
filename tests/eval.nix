# Evaluates minimal NixOS systems with the module, without building them.
# Forcing each toplevel's drvPath runs every module assertion.
{
  lib,
  nixpkgs,
  rakazoModule,
  runCommand,
  system,
  upstreamRev,
  # The image lock, at the repo root. Kept in sync with the module's copy by
  # the lock/upstream assertion this file checks.
  imageLock ? builtins.fromJSON (builtins.readFile ../image-lock.json),
}:
let
  secretsFile = "/run/agenix/rakazo.env";

  evalHostWith =
    base: extra:
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        rakazoModule
        {
          boot.loader.grub.device = "nodev";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "26.11";
          # What my-workstation-module turns on.
          virtualisation.podman = {
            enable = true;
            dockerCompat = true;
            dockerSocket.enable = true;
          };
          virtualisation.oci-containers.backend = "podman";
        }
        base
        extra
      ];
    }).config;
  # What agenix gives a real host.
  evalHost = evalHostWith { services.rakazo.secretsFile = secretsFile; };

  evaluates = config: builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath;

  failedAssertions = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);

  enabled = evalHost {
    services.rakazo = {
      enable = true;
      dockerUsers = [ "alice" ];
    };
    users.users.alice.isNormalUser = true;
  };
  disabled = evalHost { };
  podmanSocketBack = evalHost {
    services.rakazo.enable = true;
    virtualisation.podman.dockerSocket.enable = lib.mkOverride 10 true;
  };

  configured = evalHost {
    services.rakazo = {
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
  # A local checkout has no rev; the lock pins the images, so evaluation
  # doesn't need one.
  noRev = evalHost {
    services.rakazo = {
      enable = true;
      upstream = lib.mkForce { outPath = enabled.services.rakazo.upstream.outPath; };
    };
  };
  notIsolated = evalHost {
    services.rakazo = {
      enable = true;
      computer.network.isolate = false;
    };
  };
  badPool = evalHost {
    services.rakazo = {
      enable = true;
      computer.network.pool = "172.30.0.0/25";
    };
  };
  # Options that no longer mean anything fail with what replaced them.
  removedOption = name: evalHost {
    services.rakazo = {
      enable = true;
      ${name} = "stale";
    };
  };
  staleComposeFile = removedOption "composeFile";
  staleImageTag = removedOption "imageTag";
  staleComputerImageTag = removedOption "computerImageTag";
  staleOpenrouterKeyFile = removedOption "openrouterKeyFile";
  staleBusybox = evalHost {
    services.rakazo = {
      enable = true;
      images.busybox = nixpkgs.legacyPackages.${system}.hello;
    };
  };

  # Secrets come only from secretsFile; there is no generated fallback.
  noSecretsFile = evalHostWith { } { services.rakazo.enable = true; };
  # The bridges make no key of their own either.
  bridgeWithoutKey = evalHost {
    services.rakazo = {
      enable = true;
      beeperBridge.enable = true;
      beeperBridge.keyFile = lib.mkForce null;
    };
  };
  bridgesWithKeys = evalHost {
    services.rakazo = {
      enable = true;
      beeperBridge = {
        enable = true;
        keyFile = "/run/agenix/beeper-bridge-key";
      };
      lifeosBridge = {
        enable = true;
        user = "alice";
        keyFile = "/run/agenix/lifeos-bridge-key";
      };
    };
    users.users.alice.isNormalUser = true;
  };

  # The lock and the upstream pin must agree: here upstream is moved while
  # the lock still records the old commit.
  otherCommit = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
  revMismatch = evalHost {
    services.rakazo = {
      enable = true;
      upstream = lib.mkForce { outPath = enabled.services.rakazo.upstream.outPath; rev = otherCommit; };
    };
  };
  # The images are packages: any image tarball can replace one.
  swapped = evalHost {
    services.rakazo = {
      enable = true;
      images.app = (nixpkgs.legacyPackages.${system}.runCommand "fake-app-image" { } "touch $out");
    };
  };

  daemon = enabled.virtualisation.docker.daemon.settings;
  containersOf = config: config.virtualisation.oci-containers.containers;
  container = config: name: (containersOf config)."rakazo-${name}";
  names = [
    "postgres"
    "supervisor"
    "migrate"
    "api"
    "worker"
    "web"
  ];
  imageRefOf =
    key:
    let
      l = imageLock.images.${key};
    in
    "${l.name}:${l.tag}";
  unit = config: name: config.systemd.services."docker-rakazo-${name}";
  envOf = config: name: (container config name).environment;
  has = env: name: value: env ? ${name} && env.${name} == value;

  expect = name: ok: if ok then name else throw "rakazo eval check failed: ${name}";

  results = [
    (expect "enabled system evaluates" (evaluates enabled != ""))
    (expect "configured system evaluates" (evaluates configured != ""))
    (expect "disabled system evaluates" (evaluates disabled != ""))
    (expect "disabled leaves Podman's docker socket alone" (
      disabled.virtualisation.podman.dockerSocket.enable && !disabled.virtualisation.docker.enable
    ))
    (expect "enabled runs Docker and keeps Podman" (
      enabled.virtualisation.docker.enable
      && enabled.virtualisation.podman.enable
      && !enabled.virtualisation.podman.dockerCompat
      && !enabled.virtualisation.podman.dockerSocket.enable
    ))
    (expect "the containers run on the Docker backend" (enabled.virtualisation.oci-containers.backend == "docker"))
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
    (expect "every container is named rakazo-<service> and pins its image" (
      lib.all (
        service:
        let
          c = container enabled service;
          key = if service == "postgres" then "postgres" else "app";
        in
        c.pull == "never" && c.image == imageRefOf key && c.autoStart
      ) names
    ))
    (expect "one container per image loads it, and the others on that image start after it" (
      (container enabled "postgres").imageFile == enabled.services.rakazo.images.postgres
      && (container enabled "supervisor").imageFile == enabled.services.rakazo.images.app
      && lib.all (
        s:
        (container enabled s).imageFile == null
        && lib.elem "docker-rakazo-supervisor.service" (unit enabled s).after
      ) [
        "migrate"
        "api"
        "worker"
        "web"
      ]
      && !(enabled.systemd.services ? rakazo-images)
    ))
    (expect "rakazo.target pulls in every container" (
      enabled.systemd.targets.rakazo.wantedBy == [ "multi-user.target" ]
      && lib.all (
        service:
        lib.elem "rakazo.target" enabled.systemd.services."docker-rakazo-${service}".wantedBy
        && lib.elem "rakazo.target" enabled.systemd.services."docker-rakazo-${service}".partOf
      ) names
      && lib.all (
        s: lib.elem "${s}.service" enabled.systemd.targets.rakazo.wants
      ) [
        "rakazo-networks"
        "rakazo-computer-image"
      ]
    ))
    (expect "the API environment carries the settings" (
      let
        env = envOf enabled "api";
      in
      has env "BETTER_AUTH_URL" "http://127.0.0.1:5173"
      && has env "SIGNUPS_ENABLED" "true"
      && has env "CONTENT_ENCRYPTION" "on"
      && has env "SECRET_STORE" "encrypted"
      && !(env ? RAKAZO_LOCAL_MODELS)
      # Settings reach only the containers that read them.
      && (envOf enabled "web").SIGNUPS_ENABLED or "" == ""

    ))
    (expect "options reach the API environment" (
      let
        env = envOf configured "api";
      in
      has (envOf configured "supervisor") "RAKAZO_COMPUTER_MEMORY" "none"
      && has env "RAKAZO_LOCAL_MODELS" "qwen3:4b,qwen3-vl"
      && has env "RAKAZO_LOCAL_MODELS_URL" "http://192.168.1.10:11434/v1"
      && has env "RAKAZO_LOCAL_VISION_MODELS" "qwen3-vl"
      && has env "SIGNUPS_ENABLED" "false"
      && has env "SIGNUP_ALLOWLIST" "@example.com"
    ))
    (expect "extraSettings override the manifest's own variables" (
      has (envOf configured "web") "RAKAZO_HOST" "host.tailnet.ts.net"
      && has (envOf configured "api") "BETTER_AUTH_URL" "https://host.tailnet.ts.net"
      && has (envOf configured "api") "SANDBOX_IDLE_MS" "300000"
      && (envOf configured "web").SANDBOX_IDLE_MS or "" == ""
    ))
    (expect "the worker never sees the auth or screen-proxy secrets" (
      has (envOf enabled "worker") "BETTER_AUTH_SECRET" ""
      && has (envOf enabled "worker") "SCREEN_PROXY_SECRET" ""
    ))
    (expect "only migrate gets the owner login; nobody gets a secret upstream doesn't give it" (
      lib.all (s: has (envOf enabled s) "DATABASE_MIGRATION_URL" "") [ "postgres" "supervisor" "api" "worker" "web" ]
      && !((envOf enabled "migrate") ? DATABASE_MIGRATION_URL)
      && !((envOf enabled "api") ? DATABASE_URL)
      && lib.all (s: has (envOf enabled s) "POSTGRES_APP_PASSWORD" "") names
      && has (envOf enabled "api") "POSTGRES_PASSWORD" ""
      && !((envOf enabled "postgres") ? POSTGRES_PASSWORD)
      && !((envOf enabled "api") ? OPENROUTER_API_KEY)
      && has (envOf enabled "web") "OPENROUTER_API_KEY" ""
    ))
    (expect "migrate is a one-shot that api requires and nothing upholds" (
      (unit enabled "migrate").serviceConfig.Type == "oneshot"
      && (unit enabled "migrate").serviceConfig.RemainAfterExit
      && (unit enabled "migrate").serviceConfig.Restart == "no"
      && lib.elem "docker-rakazo-migrate.service" (unit enabled "api").requires
      && lib.elem "docker-rakazo-migrate.service" (unit enabled "api").after
      && !(lib.elem "docker-rakazo-migrate.service" enabled.systemd.targets.rakazo.upholds)
      && (container enabled "migrate").workdir == "/app/apps/api"
    ))
    (expect "upstream's new container options carry over" (
      (container enabled "api").workdir == "/app/apps/api"
      && (container enabled "worker").workdir == "/app/apps/worker"
      && lib.elem "--add-host=host.docker.internal:host-gateway" (container enabled "api").extraOptions
      && lib.elem "--health-start-period=2m" (container enabled "worker").extraOptions
      && lib.elem "/var/lib/rakazo/webassets:/app/apps/web/asset-archive" (container enabled "web").volumes
      && lib.elem "d /var/lib/rakazo/webassets 0700 1000 1000 -" enabled.systemd.tmpfiles.rules
      # The module's own nftables table confines computers, which upstream's
      # `auto` can't see.
      && has (envOf enabled "supervisor") "SANDBOX_COMPUTER_EGRESS" "open"
    ))
    (expect "the supervisor asks for the locked computer image and limits" (
      has (envOf enabled "supervisor") "RAKAZO_COMPUTER_IMAGE" (imageRefOf "computer")
      && has (envOf enabled "supervisor") "RAKAZO_COMPUTER_MEMORY" "1536m"
      && has (envOf enabled "supervisor") "DOCKER_SOCKET" "/var/run/docker.sock"
    ))
    (expect "secrets reach containers only from secretsFile" (
      lib.all (service: (container enabled service).environmentFiles == [ secretsFile ]) names
      && lib.all (service: (envOf enabled service).DATABASE_URL or "" == "") names
    ))
    (expect "ports stay loopback-only" (
      lib.elem "127.0.0.1:3100:3100" (container enabled "api").ports
      && lib.elem "127.0.0.1:5173:5173" (container enabled "web").ports
      && (container enabled "postgres").ports == [ ]
    ))
    (expect "the web and API ports follow the options" (
      lib.elem "127.0.0.1:4321:3100" ((container (evalHost {
        services.rakazo = {
          enable = true;
          apiPort = 4321;
        };
      }) "api").ports)
    ))
    (expect "nothing generates or derives secrets at boot; each container validates them first" (
      !(enabled.systemd.services ? rakazo-env)
      && lib.all (
        service:
        lib.hasInfix "rakazo-secrets validate ${secretsFile}" (unit enabled service).preStart
      ) names
    ))
    (expect "secretsFile is required" (!(builtins.tryEval (evaluates noSecretsFile)).success))
    (expect "the bridges read agenix keys and generate none" (
      !(bridgesWithKeys.systemd.services ? beeper-bridge-key)
      && !(bridgesWithKeys.systemd.services ? lifeos-bridge-key)
      && lib.elem "bridge-key:/run/agenix/beeper-bridge-key" bridgesWithKeys.systemd.services.beeper-bridge.serviceConfig.LoadCredential
      && lib.elem "bridge-key:/run/agenix/lifeos-bridge-key" bridgesWithKeys.systemd.services.lifeos-bridge.serviceConfig.LoadCredential
      && evaluates bridgesWithKeys != ""
      && lib.any (lib.hasInfix "beeperBridge.keyFile") (failedAssertions bridgeWithoutKey)
    ))
    (expect "rakazo-networks pins both fixed subnets and marks data internal" (
      let
        script = builtins.readFile enabled.systemd.services.rakazo-networks.serviceConfig.ExecStart;
      in
      lib.hasInfix "172.29.0.0/24" script
      && lib.hasInfix "172.29.1.0/24" script
      && lib.hasInfix "--internal" script
      && lib.hasInfix "exists as" script
    ))
    (expect "the computer image is loaded before the supervisor and after every prune" (
      lib.elem "docker-prune.service" enabled.systemd.services.rakazo-computer-image.wantedBy
      && lib.elem "docker-rakazo-supervisor.service" enabled.systemd.services.rakazo-computer-image.before
      && lib.elem "rakazo-computer-image.service" (
        enabled.systemd.services."docker-rakazo-supervisor".after
      )
      && lib.hasInfix "rakazo-computer-image" (
        enabled.systemd.services.rakazo-computer-image.serviceConfig.ExecStart
      )
    ))
    (expect "app data is a tmpfiles-owned host folder bind-mounted at /data; no chown container" (
      lib.elem "d /var/lib/rakazo/appdata 0700 1000 1000 -" enabled.systemd.tmpfiles.rules
      && lib.elem "Z /var/lib/rakazo/appdata - 1000 1000 -" enabled.systemd.tmpfiles.rules
      && lib.all (s: lib.elem "/var/lib/rakazo/appdata:/data" (container enabled s).volumes) [
        "supervisor"
        "api"
        "worker"
      ]
      && !(lib.hasInfix "chown" enabled.systemd.services."docker-rakazo-supervisor".preStart)

    ))
    (expect "every container with a health check waits inside its start job; web waits for the UI" (
      lib.all (
        s:
        let
          sc = enabled.systemd.services."docker-rakazo-${s}".serviceConfig;
        in
        if s == "migrate" then
          !(sc ? ExecStartPost)
        else if s == "web" then
          lib.hasInfix "127.0.0.1:5173/" (builtins.readFile sc.ExecStartPost)
        else
          lib.hasInfix "rakazo-wait-healthy rakazo-${s}" sc.ExecStartPost
      ) names
      && lib.all (
        s:
        enabled.systemd.services."docker-rakazo-${s}".serviceConfig.TimeoutStartSec
        == (if s == "migrate" then "30min" else "330s")
      ) names
    ))
    (expect "docker auto-prune is on, weekly, all, and never touches volumes" (
      enabled.virtualisation.docker.autoPrune.enable
      && enabled.virtualisation.docker.autoPrune.dates == "weekly"
      && enabled.virtualisation.docker.autoPrune.flags == [ "--all" ]
      && !enabled.virtualisation.docker.autoPrune.allVolumes.enable
      && !(lib.elem "--volumes" enabled.virtualisation.docker.autoPrune.flags)
    ))
    (expect "the old Compose unit is gone" (
      !(enabled.systemd.services ? rakazo)
      && !(enabled.systemd.services ? rakazo-prepare)
      && !(builtins.tryEval (enabled.services.rakazo.composeFile or "missing")).success
    ))
    (expect "removed options fail naming their replacement" (
      let
        mentions = config: fragment: lib.any (m: lib.hasInfix fragment m) (failedAssertions config);
      in
      mentions staleComposeFile "no longer has any effect"
      && mentions staleComposeFile "composeFile"
      && mentions staleImageTag "services.rakazo.images"
      && mentions staleImageTag "image-lock"
      && mentions staleComputerImageTag "computerImageTag"
      && mentions staleOpenrouterKeyFile "OPENROUTER_API_KEY"
      && mentions staleOpenrouterKeyFile "secretsFile"
      && mentions staleBusybox "tmpfiles"
    ))
    (expect "a lock/upstream commit mismatch fails naming both commits" (
      lib.any (
        m: lib.hasInfix "commit ${imageLock.rev} but" m && lib.hasInfix "upstream is at ${otherCommit}" m
      ) (failedAssertions revMismatch)
    ))
    (expect "image options are plain packages that can be swapped" (
      swapped.services.rakazo.images.app.name == "fake-app-image"
      && (container swapped "supervisor").imageFile == swapped.services.rakazo.images.app
      && evaluates swapped != ""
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
    ))
    (expect "Podman socket turned back on fails with a message naming services.rakazo" (
      lib.any (lib.hasInfix "services.rakazo") (failedAssertions podmanSocketBack)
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
