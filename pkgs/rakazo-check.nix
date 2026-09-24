{
  writeShellApplication,
  coreutils,
  curl,
  findutils,
  jq,
  rakazo-secrets,
  # What the module configured; each can be overridden with an environment
  # variable of the same meaning (see the top of the script).
  secretsFile ? "/var/lib/rakazo/secrets.env",
  webPort ? 5173,
  apiPort ? 3100,
  imageTag,
  computerImageTag ? imageTag,
  backupDir ? "/var/backups/rakazo",
}:
writeShellApplication {
  name = "rakazo-check";
  runtimeInputs = [
    coreutils
    curl
    findutils
    jq
    rakazo-secrets
  ];
  text = ''
    socket=''${RAKAZO_DOCKER_SOCKET:-/run/docker.sock}
    secrets=''${RAKAZO_CHECK_SECRETS_FILE:-${secretsFile}}
    web_url=''${RAKAZO_CHECK_WEB_URL:-http://127.0.0.1:${toString webPort}}
    api_url=''${RAKAZO_CHECK_API_URL:-http://127.0.0.1:${toString apiPort}}
    image_tag=''${RAKAZO_CHECK_IMAGE_TAG:-${imageTag}}
    computer_image_tag=''${RAKAZO_CHECK_COMPUTER_IMAGE_TAG:-${computerImageTag}}
    # Empty means backups are off and the check is skipped.
    backup_dir=''${RAKAZO_CHECK_BACKUP_DIR-${backupDir}}
    export RAKAZO_SECRETS_OWNER=''${RAKAZO_SECRETS_OWNER:-0}
    project=''${RAKAZO_CHECK_PROJECT:-rakazo}

    # The Compose services that stay up; computer and data-init run once and exit.
    services=(postgres supervisor api worker web)

    ok() { printf 'ok    %-8s %s\n' "$1" "$2"; }
    warn() {
      printf 'warn  %-8s %s\n' "$1" "$2"
      printf '      %-8s next: %s\n' "" "$3"
    }
    # fail <check> <what is wrong> <next step>; stops at the first failure.
    fail() {
      printf 'FAIL  %-8s %s\n' "$1" "$2"
      printf '      %-8s next: %s\n' "" "$3"
      exit 1
    }

    docker_get() {
      curl -fsS --unix-socket "$socket" "$@"
    }

    check_docker() {
      local version engine api
      if ! version=$(docker_get http://docker/version 2>/dev/null); then
        if [ -S "$socket" ] && ! [ -w "$socket" ]; then
          fail docker "no permission to use $socket" \
            "add yourself to services.rakazo.dockerUsers and log in again, or run with sudo"
        fi
        fail docker "no Docker daemon answering on $socket" \
          "check 'systemctl status docker.service' and that services.rakazo.enable is set"
      fi
      api=$(jq -r .ApiVersion <<<"$version")
      if jq -e '.Components[] | select(.Name == "Podman Engine")' <<<"$version" >/dev/null; then
        fail docker "$socket is Podman's Docker-compatible socket (API $api), not Docker" \
          "enable services.rakazo and rebuild; it switches the socket to real Docker"
      fi
      engine=$(jq -r '.Components[] | select(.Name == "Engine") | .Version' <<<"$version")
      # Bot homes mount volume subpaths, which arrived in API 1.45.
      if ! jq -e '.ApiVersion | split(".") | map(tonumber) | . >= [1, 45]' <<<"$version" >/dev/null; then
        fail docker "Docker Engine $engine speaks API $api; Rakazo needs API 1.45 (Engine 26) or newer" \
          "update nixpkgs so virtualisation.docker.package is Docker 26+"
      fi
      ok docker "Docker Engine $engine (API $api)"
    }

    check_secrets() {
      local problem uid perms
      if ! [ -e "$secrets" ]; then
        fail secrets "$secrets does not exist" \
          "start the service ('sudo systemctl start rakazo'); it creates the file on first start"
      fi
      if [ -r "$secrets" ]; then
        problem=$(rakazo-secrets validate "$secrets" 2>&1 >/dev/null) ||
          fail secrets "''${problem#rakazo-secrets: }" \
            "fix the file (it must be root-owned, mode 600, with every secret set), then 'sudo systemctl restart rakazo'"
        ok secrets "$secrets is root-only with every secret set"
        return
      fi
      # Without root the keys can't be read, but owner and mode still can.
      read -r uid perms < <(stat -c '%u %a' "$secrets")
      if [ "$uid" != "$RAKAZO_SECRETS_OWNER" ] || (( (8#$perms & 8#077) != 0 )); then
        fail secrets "$secrets is owned by uid $uid with mode $perms; it must be root's, mode 600" \
          "sudo chown root:root $secrets && sudo chmod 600 $secrets"
      fi
      ok secrets "$secrets is root-only (run with sudo to also check each secret is set)"
    }

    containers=""
    load_containers() {
      containers=$(docker_get --get http://docker/containers/json --data-urlencode all=1 \
        --data-urlencode "filters={\"label\":[\"com.docker.compose.project=$project\"]}") ||
        fail stack "could not list containers from Docker" "check 'systemctl status docker.service'"
    }

    # container <service>: the newest container of that Compose service, or nothing.
    container() {
      jq -c --arg s "$1" \
        '[.[] | select(.Labels["com.docker.compose.service"] == $s)] | sort_by(.Created) | last // empty' \
        <<<"$containers"
    }

    check_stack() {
      local service c state status exposed
      load_containers
      for service in "''${services[@]}"; do
        c=$(container "$service")
        if [ -z "$c" ]; then
          fail stack "the $service container does not exist" \
            "start the stack with 'sudo systemctl start rakazo', then read 'journalctl -u rakazo'"
        fi
        state=$(jq -r .State <<<"$c")
        status=$(jq -r .Status <<<"$c")
        if [ "$state" != running ]; then
          fail stack "$service is $state ($status)" \
            "read 'sudo rakazo logs $service', then 'sudo systemctl restart rakazo'"
        fi
        case $status in
          *"(unhealthy)"*)
            fail stack "$service is running but failing its health check ($status)" \
              "read 'sudo rakazo logs $service'"
            ;;
          *"(health: starting)"*)
            fail stack "$service is still starting ($status)" \
              "wait a minute and run rakazo-check again; if it stays, read 'sudo rakazo logs $service'"
            ;;
        esac
      done
      exposed=$(jq -r '[.[] | .Ports[]? | select(.PublicPort != null and .IP != "127.0.0.1" and .IP != "::1")
        | "\(.IP):\(.PublicPort)"] | unique | join(", ")' <<<"$containers")
      if [ -n "$exposed" ]; then
        fail stack "a container is published on a non-loopback address ($exposed)" \
          "check services.rakazo.composeFile; Rakazo must only listen on 127.0.0.1"
      fi
      ok stack "''${services[*]} running and healthy, loopback only"
    }

    check_health() {
      local health
      curl -fsS -o /dev/null --max-time 10 "$web_url/" 2>/dev/null ||
        fail health "the web UI at $web_url does not answer" "read 'sudo rakazo logs web'"
      if ! health=$(curl -fsS --max-time 10 "$api_url/health" 2>/dev/null) ||
        ! jq -e '.ok == true' <<<"$health" >/dev/null; then
        fail health "the API at $api_url/health does not report ok" "read 'sudo rakazo logs api'"
      fi
      ok health "web UI answers at $web_url and the API reports ok"
    }

    check_images() {
      local service c image want
      for service in api worker web supervisor computer; do
        want=$image_tag
        [ "$service" = computer ] && want=$computer_image_tag
        c=$(container "$service")
        # computer only pulls the image and exits, so a container prune may
        # have removed it; that isn't a fault.
        [ "$service" = computer ] && [ -z "$c" ] && continue
        image=$(jq -r '.Image // ""' <<<"$c")
        if [ "''${image##*:}" != "$want" ]; then
          fail images "$service runs '$image', not tag $want" \
            "rebuild so the service reloads ('sudo systemctl reload rakazo' pulls and recreates)"
        fi
      done
      if [ "$computer_image_tag" = "$image_tag" ]; then
        ok images "app and computer images run $image_tag"
      else
        ok images "app images run $image_tag, computer $computer_image_tag"
      fi
    }

    check_backups() {
      local newest age
      [ -n "$backup_dir" ] || return 0
      if ! [ -r "$backup_dir" ]; then
        warn backups "can't read $backup_dir" "run with sudo, or check that services.rakazo.backup.enable is set"
        return 0
      fi
      newest=$(find "$backup_dir" -mindepth 1 -maxdepth 1 -type d -name '2*' -printf '%T@\n' | sort -n | tail -n 1)
      if [ -z "$newest" ]; then
        warn backups "no backups in $backup_dir yet" "take one now with 'sudo systemctl start rakazo-backup'"
        return 0
      fi
      age=$(( $(date +%s) - ''${newest%.*} ))
      if (( age > 2 * 86400 )); then
        warn backups "the newest backup is $(( age / 86400 )) days old" \
          "read 'journalctl -u rakazo-backup' and check 'systemctl list-timers rakazo-backup'"
        return 0
      fi
      ok backups "newest backup is $(( age / 3600 )) hours old"
    }

    check_docker
    check_secrets
    check_stack
    check_health
    check_images
    check_backups
  '';
}
