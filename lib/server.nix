# What the server module's parts (modules/nixos.nix, modules/server/ and
# modules/incus.nix) share.
{
  config,
  lib,
  pkgs,
}:
let
  cfg = config.services.rakazo-nix;

  # The image lock: the upstream commit this repo pins, and the bot computer image
  # (the one Docker runs for each bot) with its registry name, tag, digest and the Nix
  # hash of the tarball. rakazo-update writes it; review it together with flake.lock.
  imageLock = lib.importJSON ../image-lock.json;
  computerImage = imageLock.images.computer;

  # The Compose translation: upstream's environment for each service, by variable name. The
  # native services start from these values and replace the container-only ones (paths,
  # host names). The drift check keeps this in step with the Compose file.
  manifest = import ./manifest.nix {
    inherit (cfg) webPort apiPort;
    computerMemory = cfg.computer.memory;
    computerCpus = toString cfg.computer.cpus;
    computerPidsLimit = toString cfg.computer.pidsLimit;
    # The Docker provider confines bot computers with its own nftables table
    # (computer.network.isolate), which upstream can't see, so `open` is the honest setting.
    computerEgress = "open";
    appTag = "sha-${imageLock.rev}";
  };

  # What a service reads from the secrets file: every name upstream gives it, except the
  # database owner's own logins, which only the database setup and the migration hold.
  ownerOnly = [
    "POSTGRES_PASSWORD"
    "POSTGRES_APP_PASSWORD"
    "DATABASE_MIGRATION_URL"
  ];

  rakazo-env = pkgs.callPackage ../pkgs/rakazo-env.nix { };

  supervisorPort = 7091;

  # The app login is on this host's database, so its URL is made from the password in the
  # secrets file (a DATABASE_URL the unit or a credential sets wins). `rakazo-env` fills
  # in `{password}`.
  databaseUrlTemplate = "postgres://rakazo_app:{password}@localhost:${toString config.services.postgresql.settings.port}/rakazo?host=/run/postgresql";
in
{
  inherit
    cfg
    imageLock
    computerImage
    manifest
    supervisorPort
    ;
  rakazoEnv = rakazo-env;
  inherit databaseUrlTemplate;
  computerRef = "${computerImage.name}:${computerImage.tag}";
  nodejs = pkgs.nodejs_24;
  supervisorUrl = "http://127.0.0.1:${toString supervisorPort}";
  dataDir = "${cfg.stateDir}/appdata";

  fileNamesOf =
    service:
    lib.subtractLists ownerOnly (
      lib.attrNames manifest.${service}.environment ++ manifest.${service}.passthrough or [ ]
    );

  # The serviceConfig of a unit that reads secrets: `names` from the secrets file, and
  # whatever a module contributed in units.<unit>.credentials.
  secretsFor =
    unit: names: command:
    let
      credentials = cfg.units.${unit}.credentials or { };
    in
    {
      LoadCredential = [
        "secrets:${cfg.secretsFile}"
      ]
      ++ lib.mapAttrsToList (name: path: "${name}:${path}") credentials;
      ExecStart = lib.concatStringsSep " " (
        [ "${rakazo-env}/bin/rakazo-env ${lib.concatStringsSep "," names} %d/secrets" ]
        ++ map (name: "--credential ${name}") (lib.attrNames credentials)
        ++ lib.optional (lib.elem "DATABASE_URL" names) "--database-url ${databaseUrlTemplate}"
        ++ [ "-- ${command}" ]
      );
    };

  # The health wait runs as the unit's ExecStartPost, so the unit counts as started only
  # once the URL answers. It fails the unit at the deadline, instead of hanging the switch.
  waitHttp = pkgs.writeShellApplication {
    name = "rakazo-wait-http";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      url=$1
      deadline=$((SECONDS + ${toString cfg.startTimeout}))
      until curl -fsS -o /dev/null --max-time 5 "$url"; do
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "rakazo: $url did not answer within ${toString cfg.startTimeout}s" >&2
          exit 1
        fi
        sleep 1
      done
    '';
  };
}
