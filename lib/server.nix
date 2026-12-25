# What the server module's parts (modules/nixos.nix, modules/server/ and
# modules/incus.nix) share.
{
  config,
  lib,
  pkgs,
}:
let
  cfg = config.services.rakazo.server;
  types = import ./types.nix { inherit lib; };

  # The image lock: the upstream commit this repo pins, and the bot computer image
  # (the one Docker runs for each bot) with its registry name, tag, digest and the Nix
  # hash of the tarball. rakazo-update writes it; review it together with flake.lock.
  imageLock = lib.importJSON ../image-lock.json;
  computerImage = imageLock.images.computer;

  # Upstream reads "none" as no cap, which is what a null memory or pidsLimit means.
  orNone = value: if value == null then "none" else toString value;

  # The Compose translation: upstream's environment for each service, by variable name. The
  # native services start from these values and replace the container-only ones (paths,
  # host names). The drift check keeps this in step with the Compose file.
  manifest = import ./manifest.nix {
    inherit (cfg) webPort;
    apiPort = cfg.settings.API_PORT;
    computerMemory = orNone cfg.computer.memory;
    computerCpus = orNone cfg.computer.cpus;
    computerPidsLimit = orNone cfg.computer.pidsLimit;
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

  # How long a unit waits for its health URL. Not an option: a unit's TimeoutStartSec is
  # this plus 30 seconds.
  startTimeout = 300;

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
    startTimeout
    ;
  rakazoEnv = rakazo-env;
  inherit databaseUrlTemplate;
  inherit (types) absolutePath settingsEnv;
  computerRef = "${computerImage.name}:${computerImage.tag}";
  # The Node the server was built with and checked against (pkgs/server), whatever the host's
  # nixpkgs has: upstream raises its minimum for security releases, sooner than a host moves.
  # A package without one, such as a test's stand-in, runs on the host's.
  nodejs = cfg.package.nodejs or pkgs.nodejs_24;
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
  # `rakazo-wait-http [--unix-socket PATH] URL`.
  waitHttp = pkgs.writeShellApplication {
    name = "rakazo-wait-http";
    runtimeInputs = [ pkgs.curl ];
    text = ''
      socket=()
      if [ "''${1:-}" = --unix-socket ]; then
        socket=(--unix-socket "$2")
        shift 2
      fi
      url=$1
      deadline=$((SECONDS + ${toString startTimeout}))
      until curl -fsS "''${socket[@]}" -o /dev/null --max-time 5 "$url"; do
        if [ "$SECONDS" -ge "$deadline" ]; then
          echo "rakazo: $url did not answer within ${toString startTimeout}s" >&2
          exit 1
        fi
        sleep 1
      done
    '';
  };
}
