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
      # Upstream's infra/compose/docker-daemon.json: live restore, bounded
      # local logs, no-new-privileges by default, and kernel NAT instead of
      # the userland proxy.
      logDriver = "local";
      daemon.settings = {
        live-restore = true;
        log-opts = {
          max-size = "10m";
          max-file = "3";
        };
        no-new-privileges = true;
        userland-proxy = false;
      };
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
