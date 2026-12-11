# Test-only: the Beeper connector's key, made at boot as agenix would decrypt it.
{ pkgs, ... }:
let
  keyFile = "/var/lib/rakazo-test-secrets/beeper-bridge.key";
in
{
  services.rakazo-nix.connectors.beeper.keyFile = keyFile;

  systemd.services.rakazo-test-connector-key = {
    wantedBy = [ "multi-user.target" ];
    before = [ "beeper-bridge.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      UMask = "0077";
    };
    script = ''
      mkdir -p "$(dirname ${keyFile})"
      [ -s ${keyFile} ] || ${pkgs.openssl}/bin/openssl rand -hex 32 >${keyFile}
    '';
  };
}
