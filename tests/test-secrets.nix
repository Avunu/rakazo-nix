# Test-only: stands in for agenix in the VM tests. A oneshot writes the
# secrets file with `rakazo-secrets generate` before anything reads it, so
# the values are random at boot and never in the Nix store, and points
# `services.rakazo.secretsFile` at it. Bridge keys are made the same way.
{ pkgs, ... }:
let
  rakazo-secrets = pkgs.callPackage ../pkgs/rakazo-secrets.nix { };
  dir = "/var/lib/rakazo-test-secrets";
  # The units that read the secrets file, before any of them starts.
  readers = [
    "rakazo-secrets-valid"
    "rakazo-db-password"
    "rakazo-migrate"
    "rakazo-api"
    "rakazo-worker"
    "rakazo-web"
    "rakazo-supervisor"
  ];
in
{
  services.rakazo = {
    secretsFile = "${dir}/rakazo.env";
    beeperBridge.keyFile = "${dir}/beeper-bridge.key";
    lifeosBridge.keyFile = "${dir}/lifeos-bridge.key";
  };

  systemd.services.rakazo-test-secrets = {
    description = "Write test secrets, as agenix would decrypt them";
    wantedBy = [ "multi-user.target" ];
    before = [
      "rakazo.target"
      "beeper-bridge.service"
      "lifeos-bridge.service"
    ]
    ++ map (s: "${s}.service") readers;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      UMask = "0077";
    };
    script = ''
      ${rakazo-secrets}/bin/rakazo-secrets generate ${dir}/rakazo.env
      for key in beeper-bridge lifeos-bridge; do
        [ -s ${dir}/$key.key ] || ${pkgs.openssl}/bin/openssl rand -hex 32 >${dir}/$key.key
      done
    '';
  };
}
