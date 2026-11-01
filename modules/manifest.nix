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
#                                      (in the secrets file, `settings` or
#                                      `extraSettings`), else it stays unset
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
  words = text: builtins.sort builtins.lessThan (builtins.filter (w: builtins.isString w && w != "") (builtins.split "[[:space:]]+" text));

  # Upstream's `x-app-environment` anchor, which api and worker both merge
  # in: the literals, and the variables passed through only when set.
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
  };
  appPassthrough = words ''
    HTTP_PROXY HTTPS_PROXY NO_PROXY http_proxy https_proxy no_proxy
    AI_GATEWAY_API_KEY ANALYTICS_HOST ANALYTICS_KEY ANALYTICS_PROVIDER
    ANALYTICS_PSEUDONYM_SECRET ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
    ANTHROPIC_FEDERATION_RULE_ID ANTHROPIC_IDENTITY_TOKEN_FILE ANTHROPIC_OAUTH_TOKEN
    ANTHROPIC_ORGANIZATION_ID ANTHROPIC_SERVICE_ACCOUNT_ID ANTHROPIC_WORKSPACE_ID
    ANT_LING_API_KEY AUDIT_EVENT_RETENTION_DAYS AUDIT_LOG_WEBHOOK_AUTHORIZATION
    AUDIT_LOG_WEBHOOK_URL AWS_ACCESS_KEY_ID AWS_BEARER_TOKEN_BEDROCK
    AWS_CONTAINER_CREDENTIALS_FULL_URI AWS_CONTAINER_CREDENTIALS_RELATIVE_URI AWS_DEFAULT_REGION
    AWS_KMS_ACCESS_KEY_ID AWS_KMS_KEY_ARN AWS_KMS_SECRET_ACCESS_KEY AWS_PROFILE AWS_REGION
    AWS_ROLE_ARN AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_WEB_IDENTITY_TOKEN_FILE
    AXIOM_DATASET AXIOM_EDGE AXIOM_EDGE_URL AXIOM_TOKEN AZURE_OPENAI_API_KEY BASETEN_API_KEY
    BOAT_API_KEY BOAT_API_URL BOT_MESSAGE_MAX_HOPS BOXD_API_KEY BOXD_ORG BROWSER_PROVIDER
    CEREBRAS_API_KEY CLOUDFLARE_API_KEY CLOUD_AGENT_SPACE_ID COMPOSIO_API_KEY
    COMPUTER_MAX_ACTIVE_MS COMPUTER_TAKEOVER_TTL_MS COPILOT_GITHUB_TOKEN
    CREATEOS_SANDBOX_API_KEY CREATEOS_SANDBOX_BASE_URL CREATEOS_SANDBOX_ROOTFS
    CREATEOS_SANDBOX_SHAPE CURSOR_API_KEY DAYTONA_API_KEY DAYTONA_API_URL DAYTONA_SNAPSHOT
    DAYTONA_TARGET DB_POOL_MAX DEEPSEEK_API_KEY E2B_API_KEY ENCRYPTION_KEY
    ENCRYPTION_MASTER_KEYS EXPO_ACCESS_TOKEN FIREWORKS_API_KEY FISH_ASR_MODEL FISH_TTS_MODEL
    GCLOUD_PROJECT GEMINI_API_KEY GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_API_KEY
    GOOGLE_CLOUD_LOCATION GOOGLE_CLOUD_PROJECT GROQ_API_KEY HF_TOKEN INFISICAL_CLIENT_ID
    INFISICAL_CLIENT_SECRET INFISICAL_ENVIRONMENT INFISICAL_FOLDER INFISICAL_PROJECT_ID
    INFISICAL_URL KEENABLE_API_KEY KIMI_API_KEY LARK_APP_ID LARK_APP_SECRET LARK_DOMAIN
    LARK_ENCRYPT_KEY LARK_VERIFICATION_TOKEN LOG_FORMAT LOG_LEVEL MASTER_KEY_PROVIDER
    MAX_ATTACHMENTS_PER_MESSAGE MAX_TOOL_CALLS_PER_TURN MAX_UPLOAD_SIZE_MB
    MCP_ALLOW_PRIVATE_ENDPOINT MCP_DISCOVERY_TIMEOUT_MS MCP_PACKAGES_DIR
    MCP_STDIO_ALLOWED_COMMANDS MCP_STDIO_ENABLED MCP_STDIO_IDLE_MS MCP_STDIO_INSTALL_TIMEOUT_MS
    MCP_STDIO_STARTUP_TIMEOUT_MS MEDIA_GENERATION_API_KEY MEDIA_GENERATION_BASE_URL
    MEDIA_GENERATION_IMAGE_MODEL MEDIA_GENERATION_PROVIDER MEDIA_GENERATION_VIDEO_MODEL
    MESSAGING_OPEN_SIGNUP META_API_KEY MINIMAX_API_KEY MINIMAX_CN_API_KEY MISTRAL_API_KEY
    MODEL_STREAM_MAX_RETRIES MOONSHOT_API_KEY NOVITA_API_KEY NVIDIA_API_KEY
    OBJECT_STORAGE_ACCESS_KEY_ID OBJECT_STORAGE_BUCKET OBJECT_STORAGE_ENDPOINT
    OBJECT_STORAGE_PATH_STYLE OBJECT_STORAGE_PREFIX OBJECT_STORAGE_REGION
    OBJECT_STORAGE_SECRET_ACCESS_KEY OPENAI_API_KEY OPENCODE_API_KEY OPENROUTER_API_KEY
    OTEL_CAPTURE_CONTENT OTEL_EXPORTER_OTLP_ENDPOINT OTEL_EXPORTER_OTLP_HEADERS
    OTEL_EXPORTER_OTLP_TRACES_ENDPOINT OTEL_EXPORTER_OTLP_TRACES_HEADERS OTEL_SERVICE_NAME
    PAYMENT_WALLET_CLIENT_ID PHONE_CALLS_ENABLED PHONE_CALL_COOLDOWN_MINUTES
    PHONE_CALL_RING_SECONDS PHOTON_PROJECT_ID PHOTON_PROJECT_SECRET PHOTON_WEBHOOK_SECRET
    PIPEDREAM_CLIENT_ID PIPEDREAM_CLIENT_SECRET PIPEDREAM_ENVIRONMENT PIPEDREAM_PROJECT_ID
    PI_DEFAULT_CREDENTIALS PI_DEFAULT_MODEL PI_DEFAULT_PROVIDER PI_SESSION_RECORDING
    QWEN_TOKEN_PLAN_API_KEY QWEN_TOKEN_PLAN_CN_API_KEY RADIUS_API_KEY RAILWAY_API_TOKEN
    RAILWAY_ENVIRONMENT_ID RAILWAY_MAX_WORKSPACE_FILE_BYTES RAILWAY_SANDBOX_REGION
    RAKAZO_AUTO_REVIEW_MIN_CONFIDENCE RAKAZO_AUTO_REVIEW_MODEL RAKAZO_AUTO_REVIEW_PROVIDER
    RAKAZO_AUTO_REVIEW_TIMEOUT_MS RAKAZO_LIVE_MODEL_CATALOG RAKAZO_LOCAL_CONTEXT_WINDOW
    RAKAZO_LOCAL_MAX_TOKENS RAKAZO_LOCAL_MODELS RAKAZO_LOCAL_MODELS_URL
    RAKAZO_LOCAL_VISION_MODELS RAKAZO_MESSAGE_USER_MAX_CHARS
    RAKAZO_OPENAI_COMPATIBLE_VISION_MODELS RAKAZO_OPENAI_COMPAT_ALLOW_PUBLIC
    RAKAZO_OPENAI_COMPAT_PRIVATE_HOSTS RAKAZO_SECRETS_ALLOW_PRIVATE_HTTP
    RAKAZO_UPDATE_RESTART_SUPERVISOR REALTIME_DATABASE_URL RELEASE_WATCH_EVAL_MODEL
    SANDBOX_COMMAND_TIMEOUT_MS SANDBOX_HOST_TOKEN SANDBOX_HOST_URL SANDBOX_IDLE_MS
    SANDBOX_MAX_COMPUTERS_PER_USER SANDBOX_TEMPLATE SECURITY_EVENT_RETENTION_DAYS
    SENDBLUE_API_KEY_ID SENDBLUE_API_SECRET SENDBLUE_PHONE_NUMBER SENDBLUE_SIGNING_SECRET
    SENTRY_DSN SENTRY_ENVIRONMENT SENTRY_RELEASE SLACK_BOT_TOKEN SLACK_CLIENT_ID
    SLACK_CLIENT_SECRET SLACK_SIGNING_SECRET TEACH_RECORDING_TTL_MS TELEGRAM_BOT_TOKEN
    TELEGRAM_WEBHOOK_SECRET_TOKEN TICKET_BOARD_ENABLED TOGETHER_API_KEY TYPESAFE_API_KEY
    USER_DEVICES_ENABLED WEB_PROVIDER WHATSAPP_ACCESS_TOKEN WHATSAPP_APP_SECRET
    WHATSAPP_PHONE_NUMBER_ID WHATSAPP_VERIFY_TOKEN WUYING_ACCESS_KEY_ID WUYING_ACCESS_KEY_SECRET
    WUYING_DESKTOP_ID WUYING_END_USER_ID WUYING_MCP_TOKEN WUYING_MCP_URL WUYING_REGION_ID
    XAI_API_KEY XIAOMI_API_KEY XIAOMI_TOKEN_PLAN_AMS_API_KEY XIAOMI_TOKEN_PLAN_CN_API_KEY
    XIAOMI_TOKEN_PLAN_SGP_API_KEY ZAI_API_KEY ZAI_CODING_CN_API_KEY
  '';

  # Node's own health probe, as upstream writes it for the supervisor and api.
  fetchHealth = port: "node -e \"fetch('http://127.0.0.1:${toString port}/health').then(r=>{if(!r.ok)process.exit(1)}).catch(()=>process.exit(1))\"";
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
    };
    passthrough = words ''
      SANDBOX_COMPUTER_DNS SANDBOX_COMPUTER_MOUNTS LOG_FORMAT AXIOM_TOKEN AXIOM_DATASET AXIOM_EDGE
      AXIOM_EDGE_URL SENTRY_DSN SENTRY_ENVIRONMENT SENTRY_RELEASE
    '';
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
    securityOptions = [ "no-new-privileges:true" ];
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
    };
    passthrough = words ''
      ${builtins.concatStringsSep " " appPassthrough}
      API_PORT BETTER_AUTH_SECRET CLIENT_IP_HEADER CRISP_WEBSITE_ID EMAIL_API_KEY EMAIL_FROM
      EMAIL_PROVIDER EMAIL_REPLY_TO INTEGRATIONS_CATALOG_URL OIDC_CLIENT_ID OIDC_CLIENT_SECRET
      OIDC_ISSUER PASSKEY_ANDROID_CERT_SHA256 PASSKEY_APPLE_APP_IDS PRIVACY_POLICY_URL
      RAKAZO_ADMIN_EMAILS RAKAZO_DESKTOP_STACK_TOKEN RAKAZO_GIT_SHA RAKAZO_MIN_CLIENT_BUILD
      RAKAZO_NAV_LINKS SENTRY_BROWSER_DSN SIGNUPS_ENABLED SIGNUP_ALLOWLIST SLACK_RAKAZO_BOT_ID
      SMTP_URL SPACE_TEARDOWN_TIMEOUT_MS STRIPE_PRICE_ID STRIPE_SECRET_KEY STRIPE_WEBHOOK_SECRET
      TEAM_CHAT_BOT_ID TEAM_CHAT_JUDGE_MODEL TEAM_CHAT_JUDGE_PROVIDER TRUSTED_PROXIES
      VOICE_SUMMARY_MIN_CHARS WELCOME_EMAIL_ENABLED
    '';
    volumes = [ "rakazo_appdata:/data" ];
    # Compose's order. Docker puts a container's service-name alias on the
    # first network listed, and web, worker and the supervisor reach api by
    # name over `app`.
    networks = [
      "app"
      "data"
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
      "dist/index.js"
    ];
    workdir = "/app/apps/worker";
    user = null;
    init = true;
    env_file = false;
    environment = appEnvironment;
    passthrough = words ''
      ${builtins.concatStringsSep " " appPassthrough}
      GRAPHILE_WORKER_CONCURRENCY
    '';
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
    passthrough = words ''
      RAKAZO_DESKTOP_STACK_TOKEN RAKAZO_CSP_SCRIPT_SRC RAKAZO_CSP_CONNECT_SRC CRISP_WEBSITE_ID
    '';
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
      "webassets"
    ];
    networks = {
      app.internal = false;
      data.internal = true;
    };
  };
}
