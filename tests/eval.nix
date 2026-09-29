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
  evalHost =
    extra:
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
        }
        extra
      ];
    }).config;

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
      openrouterKeyFile = "/var/lib/rakazo/openrouter-key";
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
    };
  };
  # A local checkout has no rev, so the tag can't be derived from it.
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
  edgeTag = evalHost {
    services.rakazo = {
      enable = true;
      imageTag = "edge";
    };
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
  unit = config: config.systemd.services.rakazo;
  # The settings env file the unit's prepare script concatenates.
  settingsOf =
    config:
    let
      prepare = lib.head (lib.splitString "/bin/" (unit config).serviceConfig.ExecStartPre);
      script = builtins.readFile "${prepare}/bin/rakazo-prepare";
      file = lib.head (builtins.match ".*cat (/nix/store/[^ \n]*-rakazo-settings.env).*" script);
    in
    builtins.readFile file;
  enabledSettings = settingsOf enabled;
  configuredSettings = settingsOf configured;
  has = settings: line: lib.elem line (lib.splitString "\n" settings);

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
    (expect "imageTag defaults to sha- plus the locked rakazo rev" (
      enabled.services.rakazo.imageTag == "sha-${upstreamRev}"
      && enabled.services.rakazo.computerImageTag == "sha-${upstreamRev}"
      && has enabledSettings "RAKAZO_IMAGE_TAG=sha-${upstreamRev}"
      && has enabledSettings "RAKAZO_COMPUTER_IMAGE_TAG=sha-${upstreamRev}"
    ))
    (expect "an upstream without rev asks for an explicit imageTag" (
      !(builtins.tryEval noRev.services.rakazo.imageTag).success
    ))
    (expect "the edge tag is refused" (lib.any (lib.hasInfix "edge") (failedAssertions edgeTag)))
    (expect "default settings: loopback origin, lowered computer memory, signups on" (
      has enabledSettings "RAKAZO_WEB_PORT=5173"
      && has enabledSettings "BETTER_AUTH_URL=http://127.0.0.1:5173"
      && has enabledSettings "RAKAZO_COMPUTER_MEMORY=1536m"
      && has enabledSettings "RAKAZO_COMPUTER_CPUS=2"
      && has enabledSettings "RAKAZO_COMPUTER_PIDS_LIMIT=2048"
      && has enabledSettings "SIGNUPS_ENABLED=true"
      && !(lib.hasInfix "RAKAZO_LOCAL_MODELS" enabledSettings)
    ))
    (expect "options reach the settings file" (
      has configuredSettings "RAKAZO_COMPUTER_MEMORY=none"
      && has configuredSettings "RAKAZO_LOCAL_MODELS=qwen3:4b,qwen3-vl"
      && has configuredSettings "RAKAZO_LOCAL_MODELS_URL=http://192.168.1.10:11434/v1"
      && has configuredSettings "RAKAZO_LOCAL_VISION_MODELS=qwen3-vl"
      && has configuredSettings "SIGNUPS_ENABLED=false"
      && has configuredSettings "SIGNUP_ALLOWLIST=@example.com"
    ))
    (expect "the OpenRouter key is read at start, never written to the store" (
      !(lib.hasInfix "OPENROUTER" configuredSettings)
      && lib.hasInfix "/var/lib/rakazo/openrouter-key" (
        builtins.readFile "${lib.head (lib.splitString "/bin/" (unit configured).serviceConfig.ExecStartPre)}/bin/rakazo-prepare"
      )
    ))
    (expect "the unit reloads on change instead of restarting" (
      (unit enabled).reloadIfChanged
      && lib.elem "docker.service" (unit enabled).requires
      && lib.elem "multi-user.target" (unit enabled).wantedBy
      && !(lib.hasInfix " -v" (unit enabled).serviceConfig.ExecStop)
    ))
    (expect "backups: a daily timer by default, none when disabled" (
      enabled.systemd.timers ? rakazo-backup
      && enabled.systemd.timers.rakazo-backup.timerConfig.OnCalendar == "daily"
      && !(configured.systemd.timers ? rakazo-backup)
      && !(configured.systemd.services ? rakazo-backup)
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
      && lib.hasInfix "rakazo-networks.yml" (unit enabled).serviceConfig.ExecStop
    ))
    (expect "isolation off leaves Docker's pools, the firewall and the stack networks alone" (
      !(notIsolated.virtualisation.docker.daemon.settings ? default-address-pools)
      && !(notIsolated.systemd.services ? rakazo-computer-firewall)
      && !(lib.hasInfix "rakazo-networks.yml" (unit notIsolated).serviceConfig.ExecStop)
    ))
    (expect "a pool smaller than /24 is refused" (
      lib.any (lib.hasInfix "computer.network.pool") (failedAssertions badPool)
    ))
    (expect "images are never auto-pruned" (!enabled.virtualisation.docker.autoPrune.enable))
    (expect "image options default to the lock's digest, tag and hash" (
      lib.all (
        k:
        let
          d = enabled.services.rakazo.images.${k};
          l = imageLock.images.${k};
        in
        d.imageName == l.name && d.imageDigest == l.digest && d.imageTag == l.tag && d.outputHash == l.hash
      ) (lib.attrNames imageLock.images)
      && lib.elem enabled.services.rakazo.images.app enabled.system.extraDependencies
    ))
    (expect "a lock/upstream commit mismatch fails naming both commits" (
      lib.any (
        m: lib.hasInfix "commit ${imageLock.rev} but" m && lib.hasInfix "upstream is at ${otherCommit}" m
      ) (failedAssertions revMismatch)
    ))
    (expect "image options are plain packages that can be swapped" (
      swapped.services.rakazo.images.app.name == "fake-app-image"
      && evaluates swapped != ""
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
