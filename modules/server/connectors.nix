# Connectors on a private network (a tailnet, a LAN): the exact hostnames the api and worker
# may reach there, without MCP_ALLOW_PRIVATE_ENDPOINT. Needs patches/0001.
# docs/production/connectors.md.
{ config, lib, ... }:
let
  cfg = config.services.rakazo-nix;
  hosts = cfg.connectors.privateHosts;
  # A bare DNS name whose last label is not a number, so no IP address in any spelling.
  isHostname =
    name:
    builtins.match "([A-Za-z0-9_-]+\\.)*[A-Za-z0-9_-]+" name != null
    && builtins.match "(.*\\.)?([0-9]+|0[xX][0-9A-Fa-f]*)" name == null;
  invalid = lib.filter (name: !isHostname name) hosts;
in
{
  options.services.rakazo-nix.connectors.privateHosts = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    example = [ "workstation.example.ts.net" ];
    description = ''
      Exact hostnames of MCP servers that may resolve to private, CGNAT (tailnet) or IPv6
      unique-local addresses, over HTTPS only. Every user of the instance can reach every
      port and path on a listed host. Loopback, link-local and cloud metadata addresses
      stay blocked, and nothing but MCP reads the list. Use the ASCII (punycode) form.
    '';
  };

  config = lib.mkIf (cfg.enable && hosts != [ ]) {
    assertions = [
      {
        assertion = invalid == [ ];
        message = ''
          services.rakazo-nix.connectors.privateHosts takes bare DNS names (no scheme, port,
          path, wildcard, trailing dot or IP address): ${lib.concatStringsSep ", " invalid}
        '';
      }
    ];
    services.rakazo-nix.units = lib.genAttrs [ "api" "worker" ] (_: {
      environment.MCP_PRIVATE_HOSTS = lib.concatStringsSep "," hosts;
    });
  };
}
