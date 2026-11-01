# The Compose-to-Nix translation: one attrset per long-running service in
# upstream's `docker-compose.images.yml`, recording what that file says —
# image key, command, user, init, environment (names plus the values we
# pass; `null` means the value comes from the secrets file), `env_file`
# use, volumes, networks, ports, health check, dependencies with their
# Compose conditions, limits and security options. The module builds the
# `oci-containers` entries from this and nothing else; the drift check
# (ticket 04) diffs this, as JSON, against upstream's Compose file.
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
  appTag, # the tag the lock pins, e.g. sha-<rev>
}:
let
  computerImage = "ghcr.io/elie222/rakazo/computer:${appTag}";
  # The app services that upstream gives `env_file: .env` share these
  # non-secret entries; api and worker each add their own on top.
  appServiceEnvironment = {
    NODE_ENV = "production";
    DATA_DIR = "/data";
    SANDBOX_PROVIDER = "docker";
    CLOUD_AGENT_PROVIDER = "none";
    CLOUD_AGENT_SPACE_ID = "";
    CURSOR_API_KEY = "";
    SANDBOX_SUPERVISOR_URL = "http://supervisor:7091";
    WAKEUP_DRIVER = "graphile";
    AGENT_RUNTIME = "pi";
    HTTP_PROXY = "";
    HTTPS_PROXY = "";
    NO_PROXY = "";
    http_proxy = "";
    https_proxy = "";
    no_proxy = "";
  };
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
      test = "pg_isready -U rakazo -d rakazo";
      interval = "5s";
      timeout = "5s";
      retries = 20;
    };
    # The Compose condition was `service_healthy`; ticket 03 adds the wait.
    dependsOn = { };
    securityOptions = [ "no-new-privileges:true" ];
    capDrop = [ ];
    pidsLimit = "200";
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
      SANDBOX_SUPERVISOR_TOKEN = null; # from the secrets file
      SANDBOX_SCREEN_NETWORK = "isolated";
      SANDBOX_COMPUTER_EGRESS = "open";
      LOG_LEVEL = "info";
      LOG_FORMAT = "";
      AXIOM_TOKEN = "";
      AXIOM_DATASET = "";
      AXIOM_EDGE = "";
      AXIOM_EDGE_URL = "";
    };
    volumes = [
      "/var/run/docker.sock:/var/run/docker.sock"
      "rakazo_appdata:/data"
    ];
    networks = [ "app" ];
    ports = [ ];
    healthcheck = {
      test = "node -e \"fetch('http://127.0.0.1:7091/health').then(r=>{if(!r.ok)process.exit(1)}).catch(()=>process.exit(1))\"";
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
    securityOptions = [ "no-new-privileges:true" ];
    capDrop = [ ];
    pidsLimit = "256";
    memLimit = "512m";
  };

  api = {
    image = "app";
    cmd = [
      "bash"
      "-lc"
      "pnpm --filter @rakazo/db exec prisma migrate deploy && pnpm --filter @rakazo/api start"
    ];
    user = null;
    init = true;
    # Upstream's `env_file: .env`: the joined settings and secrets.
    env_file = true;
    environment = appServiceEnvironment // {
      API_HOST = "0.0.0.0";
      RAKAZO_DESKTOP_STACK_TOKEN = "";
      BETTER_AUTH_URL = "http://127.0.0.1:${toString webPort}";
      WEB_ORIGIN = "http://127.0.0.1:${toString webPort}";
      API_URL = "http://127.0.0.1:${toString webPort}";
      DATABASE_URL = null; # from the secrets file
    };
    volumes = [ "rakazo_appdata:/data" ];
    # Compose's order. Docker puts a container's service-name alias on the
    # first network listed, and web, worker and the supervisor reach api by
    # name over `app`.
    networks = [
      "app"
      "data"
    ];
    ports = [ "127.0.0.1:${toString apiPort}:3100" ];
    healthcheck = {
      test = "node -e \"fetch('http://127.0.0.1:3100/health').then(r=>{if(!r.ok)process.exit(1)}).catch(()=>process.exit(1))\"";
      interval = "10s";
      timeout = "5s";
      retries = 20;
    };
    dependsOn = {
      postgres = "service_healthy";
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
      "pnpm"
      "--filter"
      "@rakazo/worker"
      "start"
    ];
    user = null;
    init = true;
    env_file = true;
    # Upstream sets these two to empty strings to mask the secrets a worker
    # shouldn't see even though it reads .env.
    environment = appServiceEnvironment // {
      BETTER_AUTH_SECRET = "";
      SCREEN_PROXY_SECRET = "";
      DATABASE_URL = null; # from the secrets file
    };
    volumes = [ "rakazo_appdata:/data" ];
    networks = [ "app" "data" ];
    ports = [ ];
    healthcheck = null;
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
      "pnpm"
      "--filter"
      "@rakazo/web"
      "preview"
      "--host"
      "0.0.0.0"
      "--port"
      "5173"
    ];
    user = null;
    init = true;
    env_file = false;
    environment = {
      NODE_ENV = "production";
      API_PROXY_TARGET = "http://api:3100";
      RAKAZO_HOST = "localhost";
      RAKAZO_DESKTOP_STACK_TOKEN = "";
      RAKAZO_IMAGE_TAG = appTag;
      SCREEN_PROXY_SECRET = null; # from the secrets file
    };
    volumes = [ ];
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
        "chown"
        "-R"
        "1000:1000"
        "/data"
      ];
      volumes = [ "rakazo_appdata:/data" ];
      networkMode = "none";
      restart = "no";
    };
  };

  # Compose's top-level `volumes` and `networks` (names without the
  # project prefix; the module creates the networks itself, with subnets).
  topLevel = {
    volumes = [
      "appdata"
      "pgdata"
    ];
    networks = {
      app.internal = false;
      data.internal = true;
    };
  };
}
