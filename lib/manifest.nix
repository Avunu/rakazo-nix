# Derived from Rakazo's infra/compose/docker-compose.images.yml (Apache-2.0,
# Copyright 2026 Rakazo contributors), translated to Nix and modified. See
# THIRD_PARTY_NOTICES.md.
#
# The Compose-to-Nix translation: one attrset per service in upstream's
# `docker-compose.images.yml`, recording what that file says — image key,
# command, working directory, user, init, restart policy, environment,
# volumes, networks, ports, extra hosts, health check, dependencies with
# their Compose conditions, limits and security options. The module builds
# the `oci-containers` entries from this and nothing else; the drift check
# (ticket 04) diffs this, as JSON, against upstream's Compose file.
#
# Variables come in three kinds, as upstream writes them:
#   environment = { NAME = "value"; }  a literal (upstream's default, or a
#                                      module value where an option sets it)
#   environment = { NAME = null; }     `${NAME:?}`: from the secrets file
#   passthrough = [ "NAME" ]           no value, or an empty default: the
#                                      container gets it only when it's set
#                                      (in the secrets file, or `settings`),
#                                      else it stays unset. The names are in
#                                      pins/compose-passthrough.json
#
# Upstream's `computer` and `data-init` services are deliberately not
# translated; the `ignored` attrset records why and what they say, and each
# service's `ignoredDependsOn` lists the dependencies on them that the
# module meets another way. `topLevel` is Compose's own volumes and networks.
{
  webPort ? 5173,
  apiPort ? 3100,
  # The defaults below are upstream's: the drift check imports this file with
  # no arguments (bar the tag) and diffs it against the Compose file, so a
  # changed upstream default shows up. The module passes its own values.
  computerMemory ? "2g",
  computerCpus ? "2",
  computerPidsLimit ? "2048",
  computerEgress ? "auto",
  appTag, # the tag the lock pins, e.g. sha-<rev>
}:
let
  computerImage = "ghcr.io/elie222/rakazo/computer:${appTag}";
  # The variables passed through only when set, by service. Data, not translation: a new one
  # changes nothing until someone sets it, so rakazo-update writes the file from the Compose
  # file (`compose-drift --passthrough`) and only the rest of a drift needs a person.
  passthrough = builtins.fromJSON (builtins.readFile ../pins/compose-passthrough.json);

  # Upstream's `x-app-environment` anchor, which api and worker both merge
  # in: the literals.
  appEnvironment = {
    NODE_ENV = "production";
    DATA_DIR = "/data";
    # The app's own login, subject to row-level security: postgres://rakazo_app:…
    DATABASE_URL = null;
    CONTENT_ENCRYPTION = "on";
    WAKEUP_DRIVER = "graphile";
    AGENT_RUNTIME = "pi";
    API_URL = "http://127.0.0.1:${toString webPort}";
    SECRET_STORE = "encrypted";
    INFISICAL_ALLOW_INSECURE_HTTP = "false";
    SANDBOX_PROVIDER = "docker";
    SANDBOX_SUPERVISOR_URL = "http://supervisor:7091";
    SANDBOX_SUPERVISOR_TOKEN = null;
    CLOUD_AGENT_PROVIDER = "none";
    PAYMENT_WALLET_PROVIDER = "none";
    EMAIL_COPY_DIR = "/app/email-copy";
    RAKAZO_LOOPBACK_HOST = "host.docker.internal";
  };

  # Node's own health probe, as upstream writes it for the supervisor and api.
  fetchHealth =
    port:
    "node -e \"fetch('http://127.0.0.1:${toString port}/health').then(r=>{if(!r.ok)process.exit(1)}).catch(()=>process.exit(1))\"";
in
{
  postgres = {
    image = "postgres";
    cmd = null;
    user = null;
    init = false;
    env_file = false;
    environment = {
      POSTGRES_USER = "rakazo";
      POSTGRES_PASSWORD = null;
      POSTGRES_DB = "rakazo";
    };
    volumes = [ "rakazo_pgdata:/var/lib/postgresql/data" ];
    networks = [ "data" ];
    ports = [ ];
    healthcheck = {
      test = "pg_isready -h 127.0.0.1 -U rakazo -d rakazo";
      interval = "5s";
      timeout = "5s";
      retries = 20;
    };
    dependsOn = { };
    securityOptions = [ "no-new-privileges:true" ];
    capDrop = [ ];
    pidsLimit = "512";
    memLimit = "2g";
  };

  supervisor = {
    image = "app";
    cmd = [
      "pnpm"
      "--filter"
      "@rakazo/sandbox-supervisor"
      "start"
    ];
    user = "root";
    init = true;
    env_file = false;
    environment = {
      MAX_UPLOAD_SIZE_MB = "10";
      NODE_ENV = "production";
      DATA_DIR = "/data";
      SUPERVISOR_HOST = "0.0.0.0";
      SUPERVISOR_PORT = "7091";
      DOCKER_SOCKET = "/var/run/docker.sock";
      RAKAZO_COMPUTER_IMAGE = computerImage;
      RAKAZO_COMPUTER_MEMORY = computerMemory;
      RAKAZO_COMPUTER_CPUS = computerCpus;
      RAKAZO_COMPUTER_PIDS_LIMIT = computerPidsLimit;
      SANDBOX_COMMAND_TIMEOUT_MS = "300000";
      SANDBOX_SUPERVISOR_TOKEN = null;
      SANDBOX_SCREEN_NETWORK = "isolated";
      SANDBOX_COMPUTER_EGRESS = computerEgress;
      LOG_LEVEL = "info";
      RAKAZO_COMPUTER_SWAP = "0";
      SANDBOX_MAX_COMPUTERS_PER_SPACE = "0";
      SANDBOX_TEAM_SCREEN_LIMIT = "0";
    };
    passthrough = passthrough.supervisor;
    volumes = [
      "/var/run/docker.sock:/var/run/docker.sock"
      "rakazo_appdata:/data"
    ];
    networks = [ "app" ];
    ports = [ ];
    healthcheck = {
      test = fetchHealth 7091;
      interval = "10s";
      timeout = "5s";
      retries = 20;
    };
    # Upstream's `computer` (pull-only stub) and `data-init` (one-time chown)
    # dependencies are provided by `rakazo-computer-image` and the app data
    # folder's tmpfiles rules instead.
    dependsOn = { };
    ignoredDependsOn = {
      computer = "service_completed_successfully";
      data-init = "service_completed_successfully";
    };
    securityOptions = [
      "no-new-privileges:true"
      # For the Docker socket under SELinux; the module's supervisor is not a container.
      "label=disable"
    ];
    capDrop = [ ];
    pidsLimit = "256";
    memLimit = "512m";
  };

  # One-shot: applies migrations as the database owner, creates (or updates)
  # the rakazo_app login from DATABASE_URL, and exits. Only this container
  # gets the owner login; api and worker connect as rakazo_app, which
  # row-level security binds.
  migrate = {
    image = "app";
    cmd = [
      "pnpm"
      "db:deploy"
    ];
    workdir = "/app/apps/api";
    restart = "no";
    user = null;
    init = false;
    env_file = false;
    environment = {
      DATABASE_URL = null;
      # The owner login: postgres://rakazo:<POSTGRES_PASSWORD>@…
      DATABASE_MIGRATION_URL = null;
    };
    # RAKAZO_DEPLOYED_MIGRATIONS: for a deploy that keeps the old release running while it
    # migrates. This module stops it first, and unset means every migration runs.
    passthrough = passthrough.migrate;
    volumes = [ ];
    networks = [ "data" ];
    ports = [ ];
    healthcheck = null;
    dependsOn = {
      postgres = "service_healthy";
    };
    securityOptions = [ "no-new-privileges:true" ];
    capDrop = [ "ALL" ];
    pidsLimit = "256";
    memLimit = "1536m";
  };

  api = {
    image = "app";
    cmd = [
      "node"
      "--enable-source-maps"
      "dist/index.js"
    ];
    workdir = "/app/apps/api";
    user = null;
    init = true;
    env_file = false;
    environment = appEnvironment // {
      API_HOST = "0.0.0.0";
      BETTER_AUTH_URL = "http://127.0.0.1:${toString webPort}";
      WEB_ORIGIN = "http://127.0.0.1:${toString webPort}";
      AUTH_PASSWORD_ENABLED = "true";
      AUTH_BREACHED_PASSWORD_CHECK_ENABLED = "false";
      OIDC_NAME = "SSO";
      OIDC_SCOPES = "openid email profile";
      OIDC_ALLOW_SIGNUP_BYPASS = "false";
      SCREEN_PROXY_SECRET = null;
      INGRESS_UPSTREAM_URL = "http://api:3101";
      RAKAZO_UPDATER_URL = "http://updater:7092";
    };
    passthrough = passthrough.api;
    volumes = [
      "rakazo_appdata:/data"
      "rakazo_ingress:/run/ingress"
    ];
    # Compose's order. Docker puts a container's service-name alias on the
    # first network listed, and web, worker and the supervisor reach api by
    # name over `app`.
    networks = [
      "app"
      "data"
      "control"
    ];
    ports = [ "127.0.0.1:${toString apiPort}:3100" ];
    extraHosts = [ "host.docker.internal:host-gateway" ];
    healthcheck = {
      test = fetchHealth 3100;
      interval = "10s";
      timeout = "5s";
      retries = 20;
    };
    dependsOn = {
      postgres = "service_healthy";
      migrate = "service_completed_successfully";
      supervisor = "service_healthy";
    };
    ignoredDependsOn.data-init = "service_completed_successfully";
    securityOptions = [ "no-new-privileges:true" ];
    capDrop = [ "ALL" ];
    pidsLimit = "256";
    memLimit = "1536m";
  };

  worker = {
    image = "app";
    cmd = [
      "node"
      "--enable-source-maps"
      "--max-semi-space-size=64"
      "dist/index.js"
    ];
    workdir = "/app/apps/worker";
    user = null;
    init = true;
    env_file = false;
    environment = appEnvironment // {
      WEB_ORIGIN = "http://127.0.0.1:${toString webPort}";
    };
    passthrough = passthrough.worker;
    volumes = [ "rakazo_appdata:/data" ];
    networks = [
      "app"
      "data"
    ];
    ports = [ ];
    extraHosts = [ "host.docker.internal:host-gateway" ];
    healthcheck = {
      test = "node dist/health-check.js";
      interval = "30s";
      timeout = "5s";
      retries = 3;
      startPeriod = "2m";
    };
    dependsOn = {
      postgres = "service_healthy";
      supervisor = "service_healthy";
      api = "service_healthy";
    };
    ignoredDependsOn.data-init = "service_completed_successfully";
    securityOptions = [ "no-new-privileges:true" ];
    capDrop = [ "ALL" ];
    pidsLimit = "512";
    memLimit = "2g";
  };

  web = {
    image = "app";
    cmd = [
      "node_modules/.bin/vite"
      "preview"
      "--host"
      "0.0.0.0"
      "--port"
      "5173"
    ];
    workdir = "/app/apps/web";
    user = null;
    init = true;
    env_file = false;
    environment = {
      NODE_ENV = "production";
      RAYON_NUM_THREADS = "4";
      API_PROXY_TARGET = "http://api:3100";
      RAKAZO_HOST = "localhost";
      RAKAZO_IMAGE_TAG = appTag;
      SCREEN_PROXY_SECRET = null;
    };
    passthrough = passthrough.web;
    # Recent builds' hashed assets, so open tabs keep loading after a deploy.
    volumes = [ "rakazo_webassets:/app/apps/web/asset-archive" ];
    networks = [ "app" ];
    ports = [ "127.0.0.1:${toString webPort}:5173" ];
    healthcheck = null;
    dependsOn = {
      api = "service_healthy";
    };
    securityOptions = [ "no-new-privileges:true" ];
    capDrop = [ "ALL" ];
    pidsLimit = "128";
    memLimit = "512m";
  };

  # Compose-only services that don't become containers, and why.
  ignored = {
    # Pull-only stub: the computer image is loaded from the store under the
    # tag the supervisor asks for, so there is nothing to pull.
    computer = {
      reason = "pull-only stub; the image is loaded by rakazo-computer-image";
      image = "computer";
      cmd = [ "true" ];
      volumes = [ ];
      networkMode = "none";
      restart = "no";
    };
    # One-time chown of the appdata volume. The module keeps app data in a
    # host folder that systemd.tmpfiles owns (`d` + `Z` to uid 1000) instead.
    data-init = {
      reason = "one-time chown of the appdata volume; systemd.tmpfiles owns the folder instead";
      image = "busybox:1";
      cmd = [
        "find"
        "/data"
        "!"
        "("
        "-user"
        "1000"
        "-group"
        "1000"
        ")"
        "-exec"
        "chown"
        "-h"
        "1000:1000"
        "{}"
        "+"
      ];
      volumes = [ "rakazo_appdata:/data" ];
      networkMode = "none";
      restart = "no";
    };
    tailscale = {
      reason = "Tailscale node for remote access; the native module does not run it (see README: tailscale serve)";
      image = "tailscale/tailscale:v1.94.2@sha256:95e528798bebe75f39b10e74e7051cf51188ee615934f232ba7ad06a3390ffa1";
      cmd = null;
      volumes = [ "rakazo_tailscale-state:/var/lib/tailscale" ];
      networkMode = null;
      restart = "unless-stopped";
    };
    "tailscale-ingress" = {
      reason = "Tailscale ingress that publishes the API; the native module does not run it (see README: tailscale serve)";
      image = "tailscale/tailscale:v1.94.2@sha256:95e528798bebe75f39b10e74e7051cf51188ee615934f232ba7ad06a3390ffa1";
      cmd = null;
      volumes = [
        "rakazo_tailscale-ingress-state:/var/lib/tailscale"
        "rakazo_ingress:/var/run/tailscale"
      ];
      networkMode = null;
      restart = "unless-stopped";
    };
    updater = {
      reason = "Upstream's self-updater, which rewrites the Compose stack; native updates come from rakazo-update";
      image = "ghcr.io/elie222/rakazo/updater:latest";
      cmd = null;
      volumes = [
        "/var/run/docker.sock:/var/run/docker.sock"
        "/srv/rakazo:/srv/rakazo"
      ];
      networkMode = null;
      restart = "unless-stopped";
    };
  };

  # Compose's top-level `volumes` and `networks` (names without the
  # project prefix; the module creates the networks itself, with subnets).
  topLevel = {
    volumes = [
      "appdata"
      "ingress"
      "pgdata"
      "tailscale-ingress-state"
      "tailscale-state"
      "webassets"
    ];
    networks = {
      app.internal = false;
      data.internal = true;
      control.internal = false;
    };
  };
}
