# Evaluates minimal NixOS systems with the module, without building them.
# Forcing each toplevel's drvPath runs every module assertion.
{
  lib,
  nixpkgs,
  rakazoModule,
  runCommand,
  system,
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

  daemon = enabled.virtualisation.docker.daemon.settings;

  expect = name: ok: if ok then name else throw "rakazo eval check failed: ${name}";

  results = [
    (expect "enabled system evaluates" (evaluates enabled != ""))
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
    (expect "Podman socket turned back on fails with a message naming services.rakazo" (
      lib.any (lib.hasInfix "services.rakazo") (failedAssertions podmanSocketBack)
    ))
  ];
in
runCommand "rakazo-eval" { } ''
  printf '%s\n' ${lib.escapeShellArgs results}
  touch $out
''
