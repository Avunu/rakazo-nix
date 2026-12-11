{
  lib,
  writeShellApplication,
  coreutils,
  curl,
  findutils,
  gawk,
  gnugrep,
  iproute2,
  jq,
  rakazo-secrets,
  systemd,
  # What the module configured; each can be overridden with an environment
  # variable of the same meaning (see the top of the script).
  secretsFile ? "/run/agenix/rakazo.env",
  webPort ? 5173,
  apiPort ? 3100,
  # The bot computer image the module loads into Docker, by the name the supervisor
  # starts bots from.
  computerRef,
  backupDir ? "/var/backups/rakazo",
  # services.rakazo-nix.computers.provider. Docker, its image and the supervisor are only
  # checked for "docker".
  computerProvider ? "docker",
  # The Beeper bridge on loopback; empty means it's off and the check is skipped.
  beeperBridgeUrl ? "",
  beeperBridgeKeyFile ? "",
  beeperTokenFile ? "/var/lib/rakazo/beeper-token",
  beeperUrl ? "http://127.0.0.1:23373",
  # Whether the module runs Beeper Desktop as a user service, which changes
  # the advice for starting it.
  beeperDesktopService ? false,
  # The user whose session runs that service.
  beeperDesktopUser ? null,
}:
writeShellApplication {
  name = "rakazo-check";
  runtimeInputs = [
    coreutils
    curl
    findutils
    gawk
    gnugrep
    iproute2
    jq
    rakazo-secrets
    systemd
  ];
  text = ''
    socket=''${RAKAZO_DOCKER_SOCKET:-/run/docker.sock}
    secrets=''${RAKAZO_CHECK_SECRETS_FILE:-${secretsFile}}
    web_url=''${RAKAZO_CHECK_WEB_URL:-http://127.0.0.1:${toString webPort}}
    api_url=''${RAKAZO_CHECK_API_URL:-http://127.0.0.1:${toString apiPort}}
    # Empty means backups are off and the check is skipped.
    backup_dir=''${RAKAZO_CHECK_BACKUP_DIR-${backupDir}}
    bridge_url=''${RAKAZO_CHECK_BRIDGE_URL-${beeperBridgeUrl}}
    bridge_key=''${RAKAZO_CHECK_BRIDGE_KEY_FILE:-${beeperBridgeKeyFile}}
    computers=''${RAKAZO_CHECK_COMPUTERS:-${computerProvider}}
    beeper_token=${beeperTokenFile}
    beeper_url=''${RAKAZO_CHECK_BEEPER_URL:-${beeperUrl}}
    start_beeper=${
      if beeperDesktopService then
        "'run \"systemctl --user restart beeper-desktop\" as yourself, and read \"journalctl --user -u beeper-desktop\" if it keeps stopping'"
      else
        "'open Beeper Desktop, and set services.rakazo-nix.connectors.beeper.desktop.enable so a rebuild cannot leave it closed'"
    }
    desktop_user=${if beeperDesktopService && beeperDesktopUser != null then beeperDesktopUser else ""}
    export RAKAZO_SECRETS_OWNER=''${RAKAZO_SECRETS_OWNER:-0}

    # The services the module runs, as systemd units. The one-shot migration is
    # active once it has exited 0, and the others must be running.
    units=(postgresql.service rakazo-migrate.service rakazo-api.service rakazo-worker.service rakazo-web.service)
    if [ "$computers" = docker ]; then units+=(rakazo-supervisor.service); fi
    # The health timer keeps a stuck worker from going unnoticed; the Incus setup unit
    # makes the project, ACL and certificate the API and worker need.
    units+=(rakazo-worker-health.timer)
    if [ "$computers" = incus ]; then units+=(rakazo-incus-setup.service); fi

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
            "add yourself to services.rakazo-nix.dockerUsers and log in again, or run with sudo"
        fi
        fail docker "no Docker daemon answering on $socket" \
          "check 'systemctl status docker.service' and that services.rakazo-nix.enable is set"
      fi
      api=$(jq -r .ApiVersion <<<"$version")
      if jq -e '.Components[] | select(.Name == "Podman Engine")' <<<"$version" >/dev/null; then
        fail docker "$socket is Podman's Docker-compatible socket (API $api), not Docker" \
          "enable services.rakazo-nix and rebuild; it switches the socket to real Docker"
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
          "check that your secrets manager wrote it (for agenix, 'systemctl status agenix' or the activation log) and that services.rakazo-nix.secretsFile points at it"
      fi
      if [ -r "$secrets" ]; then
        problem=$(rakazo-secrets validate "$secrets" 2>&1 >/dev/null) ||
          fail secrets "''${problem#rakazo-secrets: }" \
            "fix the secrets file ('rakazo-secrets generate' fills the missing secrets of a copy), rebuild, then 'sudo systemctl restart rakazo.target'"
        ok secrets "$secrets is root-only with every secret set"
        return
      fi
      # Without root the keys can't be read, but owner and mode still can.
      read -r uid perms < <(stat -L -c '%u %a' "$secrets")
      if [ "$uid" != "$RAKAZO_SECRETS_OWNER" ] || (( (8#$perms & 8#077) != 0 )); then
        fail secrets "$secrets is owned by uid $uid with mode $perms; it must be root's, mode 600" \
          "sudo chown root:root $secrets && sudo chmod 600 $secrets"
      fi
      ok secrets "$secrets is root-only (run with sudo to also check each secret is set)"
    }

    check_stack() {
      local unit state exposed what="loopback only"
      # Without systemd running (a container, the Nix build), the units are not checked.
      if [ -d /run/systemd/system ]; then
        systemctl is-active --quiet rakazo.target ||
          fail stack "rakazo.target is not active" \
            "check 'systemctl status rakazo.target', then 'sudo rakazo logs rakazo-api'"
        for unit in "''${units[@]}"; do
          state=$(systemctl is-active "$unit" 2>/dev/null) || true
          if [ "$state" != active ]; then
            fail stack "$unit is ''${state:-unknown}" \
              "read 'sudo journalctl -u $unit', then 'sudo systemctl restart rakazo.target'"
          fi
        done
        what="''${units[*]} running, rakazo.target active, $what"
      fi
      # Only loopback may listen: the database and the services' own ports.
      exposed=$(ss -Htln 2>/dev/null | awk '{print $4}' |
        grep -E '^(0\.0\.0\.0|\*|\[::\]):(5432|3100|5173|7091)$' || true)
      if [ -n "$exposed" ]; then
        fail stack "a Rakazo port listens on a non-loopback address ($(echo "$exposed" | paste -sd, -))" \
          "check services.rakazo-nix's ports and the database's listen_addresses; Rakazo must only listen on 127.0.0.1"
      fi
      ok stack "$what"
    }

    check_health() {
      local health
      curl -fsS -o /dev/null --max-time 10 "$web_url/" 2>/dev/null ||
        fail health "the web UI at $web_url does not answer" "read 'sudo rakazo logs web'"
      if ! health=$(curl -fsS --max-time 10 "$api_url/health" 2>/dev/null) ||
        ! jq -e '.ok == true' <<<"$health" >/dev/null; then
        fail health "the API at $api_url/health does not report ok" "read 'sudo rakazo logs api'"
      fi
      # The UI reaches the API through its own proxy by service name. The
      # API answering on its own port doesn't prove that path works.
      if ! health=$(curl -fsS --max-time 10 "$web_url/api/auth/ok" 2>/dev/null) ||
        ! jq -e '.ok == true' <<<"$health" >/dev/null; then
        fail health "the web UI is up but can't reach the API through its proxy ($web_url/api/auth/ok)" \
          "check that web reaches the API: 'sudo rakazo logs rakazo-web', and that API_PROXY_TARGET points at $api_url"
      fi
      ok health "web UI answers at $web_url, reaches the API, and the API reports ok"
    }

    # The bot computer image is loaded from the Nix store under the name the
    # supervisor starts bots from. Its digest is what the image lock pins.
    check_computer_image() {
      if ! docker_get "http://docker/images/${computerRef}/json" >/dev/null 2>&1; then
        fail images "the bot computer image ${computerRef} is not loaded in Docker" \
          "sudo systemctl restart rakazo-computer-image, then 'sudo systemctl restart rakazo-supervisor'"
      fi
      ok images "the bot computer image is loaded (${computerRef})"
    }

    check_backups() {
      local newest age
      [ -n "$backup_dir" ] || return 0
      if ! [ -r "$backup_dir" ]; then
        warn backups "can't read $backup_dir" "run with sudo, or check that services.rakazo-nix.backup.enable is set"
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

    # Bots read Beeper through bridge -> Beeper Desktop. With the bridge key
    # (root), the bridge's /health proves that whole path and that the token is
    # still active and read-only, without reading any chats. Without it, check
    # that both ends answer.
    check_beeper() {
      local code body
      [ -n "$bridge_url" ] || return 0
      if [ -d /run/systemd/system ] && ! systemctl is-active --quiet beeper-bridge.service; then
        fail beeper "the beeper-bridge service is not running" \
          "if you never logged in, 'sudo beeper-bridge-login $beeper_token', then 'sudo systemctl start beeper-bridge'; otherwise read 'journalctl -u beeper-bridge'"
      fi
      if [ -r "$bridge_key" ]; then
        # The key goes in on stdin: in the arguments, every local user could read it.
        body=$(printf 'authorization: Bearer %s\n' "$(cat "$bridge_key")" |
          curl -sS --max-time 15 -w '\n%{http_code}' -H @- "$bridge_url/health" 2>/dev/null) ||
          fail beeper "the bridge at $bridge_url does not answer" "read 'journalctl -u beeper-bridge'"
        code=''${body##*$'\n'}
        body=''${body%$'\n'*}
        case $code in
          200) ok beeper "the bridge reaches Beeper Desktop with a read-only token" ;;
          503)
            if jq -e '.error | test("did not answer")' <<<"$body" >/dev/null 2>&1; then
              fail beeper "the bridge is up but Beeper Desktop is not answering at $beeper_url" "$start_beeper"
            fi
            fail beeper "Beeper refused the bridge token: $(jq -r .error <<<"$body" 2>/dev/null)" \
              "get a new read-only token with 'sudo beeper-bridge-login $beeper_token', then 'sudo systemctl restart beeper-bridge'"
            ;;
          *)
            fail beeper "the bridge answered /health with HTTP $code" \
              "check $bridge_key is the key the bridge loaded: 'sudo systemctl restart beeper-bridge'"
            ;;
        esac
        return
      fi
      # Beeper answers its token-introspection endpoint without a token.
      curl -fsS -o /dev/null --max-time 10 -X POST -d token=x "$beeper_url/oauth/introspect" 2>/dev/null ||
        fail beeper "Beeper Desktop is not answering at $beeper_url" "$start_beeper"
      code=$(curl -sS -o /dev/null -w '%{http_code}' --max-time 10 "$bridge_url/health" 2>/dev/null) || code=000
      if [ "$code" != 401 ]; then
        fail beeper "the bridge at $bridge_url does not answer as expected (HTTP $code)" "read 'journalctl -u beeper-bridge'"
      fi
      ok beeper "Beeper Desktop and the bridge answer (run with sudo to also check the token)"
    }

    # A launcher that also starts Beeper at login (a window manager's
    # spawn-at-startup, an autostart entry) wins the race for Beeper's
    # single-instance lock; the service then gives up after its restart limit
    # and nothing restarts Beeper when it next closes. The losing copy also
    # holds 23373 for a moment, so the winner's API lands on 23374 and the
    # bridge can't reach it.
    check_beeper_desktop() {
      local state
      [ -n "$bridge_url" ] && [ -n "$desktop_user" ] && [ -d /run/systemd/system ] || return 0
      if [ "$(id -un)" = "$desktop_user" ]; then
        state=$(systemctl --user is-active beeper-desktop 2>/dev/null) || true
      else
        state=$(systemctl --user --machine="$desktop_user@" is-active beeper-desktop 2>/dev/null) || true
      fi
      [ "$state" = active ] && return 0
      warn desktop "beeper-desktop is ''${state:-unknown} for $desktop_user, so nothing restarts Beeper if it closes" \
        "remove any other autostart for Beeper (e.g. spawn-at-startup \"beeper\" in niri), quit Beeper, then as $desktop_user: 'systemctl --user reset-failed beeper-desktop && systemctl --user start beeper-desktop'"
    }

    if [ "$computers" = docker ]; then check_docker; fi
    check_secrets
    check_stack
    check_health
    if [ "$computers" = docker ]; then check_computer_image; fi
    check_backups
    check_beeper_desktop
    check_beeper
  '';
  meta.license = lib.licenses.mit;
}
