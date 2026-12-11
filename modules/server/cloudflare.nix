# A Cloudflare tunnel to the web UI, through NixOS's own services.cloudflared. TLS ends at
# Cloudflare, nothing is opened on this host, and `publicUrl` follows the host name.
{ config, lib, ... }:
let
  cfg = config.services.rakazo-nix;
  inherit (lib) mkOption types;
in
{
  options.services.rakazo-nix.cloudflare = {
    enable = lib.mkEnableOption "a Cloudflare tunnel to Rakazo's web UI";
    tunnel = mkOption {
      type = types.str;
      example = "00000000-0000-0000-0000-000000000000";
      description = "The tunnel's UUID (or name), as `services.cloudflared.tunnels` keys it.";
    };
    credentialsFile = mkOption {
      type = types.str;
      example = "/run/secrets/cloudflared.json";
      description = ''
        The tunnel's credentials JSON, outside the Nix store. systemd hands it to
        cloudflared, so it can stay readable by root only.
      '';
    };
    hostname = mkOption {
      type = types.str;
      example = "rakazo.example.com";
      description = ''
        The public host name. Point its DNS record at the tunnel
        (`<tunnel>.cfargotunnel.com`).
      '';
    };
  };

  config = lib.mkIf (cfg.enable && cfg.cloudflare.enable) {
    services.rakazo-nix.publicUrl = lib.mkDefault "https://${cfg.cloudflare.hostname}";

    services.cloudflared = {
      enable = true;
      tunnels.${cfg.cloudflare.tunnel} = {
        inherit (cfg.cloudflare) credentialsFile;
        default = "http_status:404";
        ingress.${cfg.cloudflare.hostname} = "http://127.0.0.1:${toString cfg.webPort}";
      };
    };

    assertions = [
      {
        assertion = !(lib.hasPrefix builtins.storeDir cfg.cloudflare.credentialsFile);
        message = "services.rakazo-nix.cloudflare.credentialsFile is in the Nix store, which every user can read.";
      }
    ];
  };
}
