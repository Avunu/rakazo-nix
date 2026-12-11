# Gives a connector an HTTPS address on the tailnet, https://<machine>.<tailnet>.ts.net,
# for a Rakazo server to call. The connector itself keeps listening on 127.0.0.1 only.
#
# Not nixpkgs' services.tailscale.serve: that one configures Tailscale Services (svc:
# names of their own, set up in the admin console), not this machine's own name.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkEnableOption mkOption types;
  connectors = config.services.rakazo-nix.connectors;
  # Each connector here has an `enable` and a loopback `port`, and a unit of this name.
  units = {
    beeper = "beeper-bridge.service";
  };
  names = lib.attrNames units;
  exposed = name: connectors.${name}.tailscale.enable;
  tailscale = lib.getExe config.services.tailscale.package;
in
{
  options.services.rakazo-nix.connectors = lib.genAttrs names (name: {
    tailscale = {
      enable = mkEnableOption ''
        publishing the ${name} connector to the tailnet with `tailscale serve`, as
        `https://<machine>.<tailnet>.ts.net:<port>`. Needs MagicDNS and HTTPS
        certificates turned on for the tailnet. Turns on `services.tailscale`
      '';
      port = mkOption {
        type = types.port;
        default = 8443;
        description = "HTTPS port on the machine's tailnet address.";
      };
    };
  });

  config = {
    services.tailscale.enable = lib.mkIf (lib.any exposed names) (lib.mkDefault true);

    systemd.services = lib.listToAttrs (
      map (name: {
        name = "rakazo-tailscale-${name}";
        value = lib.mkIf (exposed name) {
          description = "Publish the ${name} connector on the tailnet";
          wantedBy = [ "multi-user.target" ];
          wants = [ "tailscaled.service" ];
          after = [
            "tailscaled.service"
            "tailscaled-autoconnect.service"
            "tailscaled-set.service"
            units.${name}
          ];
          path = [
            config.services.tailscale.package
            pkgs.jq
          ];
          # Not a oneshot: a machine that is not logged in yet must not hold up the boot or
          # a rebuild. If the tailnet has HTTPS certificates off, `serve` says so in the
          # journal, and a failure is retried.
          script = ''
            until tailscale status --json --peers=false 2>/dev/null |
              jq -e '.BackendState == "Running"' >/dev/null 2>&1; do
              sleep 5
            done
            exec tailscale serve --bg --https=${toString connectors.${name}.tailscale.port} \
              http://127.0.0.1:${toString connectors.${name}.port}
          '';
          serviceConfig = {
            RemainAfterExit = true;
            # `serve --bg` is saved in tailscaled's state, so take it back when this unit
            # stops: turned off, or about to move to another port.
            ExecStop = "-${tailscale} serve --https=${toString connectors.${name}.tailscale.port} off";
            Restart = "on-failure";
            RestartSec = 30;
          };
        };
      }) names
    );

    assertions = lib.concatMap (name: [
      {
        assertion = !exposed name || connectors.${name}.enable;
        message = "services.rakazo-nix.connectors.${name}.tailscale.enable needs services.rakazo-nix.connectors.${name}.enable.";
      }
      {
        assertion = !exposed name || config.services.tailscale.enable;
        message = "services.rakazo-nix.connectors.${name}.tailscale.enable needs services.tailscale.enable.";
      }
    ]) names;
  };
}
