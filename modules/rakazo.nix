{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.rakazo;
  podman = config.virtualisation.podman;
in
{
  options.services.rakazo = {
    enable = lib.mkEnableOption "Rakazo's published-images stack on real Docker";

    upstream = lib.mkOption {
      type = lib.types.attrs;
      description = ''
        Upstream Rakazo source at the pinned commit: a flake input with
        `outPath` and `rev`. The flake sets it from its `rakazo` input, so a
        consumer updates it with `nix flake update rakazo`.
      '';
    };

    dockerUsers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "alice" ];
      description = ''
        Users added to the `docker` group. The group is root-equivalent:
        its members can start privileged containers.
      '';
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
      daemon.settings = lib.importJSON "${cfg.upstream}/infra/compose/docker-daemon.json";
    };

    users.groups.docker.members = cfg.dockerUsers;

    environment.systemPackages = [ (pkgs.callPackage ../pkgs/rakazo-check.nix { }) ];

    # nixpkgs already rejects Podman's socket next to Docker, but its message
    # doesn't say who needs Docker. Name the option to flip instead.
    assertions = [
      {
        assertion = !podman.dockerCompat && !podman.dockerSocket.enable;
        message = ''
          services.rakazo needs real Docker on /run/docker.sock, but
          virtualisation.podman.dockerCompat or dockerSocket.enable is back on.
          Something set it with mkForce or a higher priority; remove that, or
          disable services.rakazo.
        '';
      }
    ];
  };
}
