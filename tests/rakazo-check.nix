# Runs rakazo-check against fake Docker, web and API servers and asserts on
# its verdict for a healthy install and for each kind of breakage.
{
  runCommand,
  jq,
  python3,
  rakazo-check,
}:
runCommand "rakazo-check-test"
  {
    nativeBuildInputs = [
      jq
      python3
      rakazo-check
    ];
  }
  ''
    tag=sha-0123456789abcdef0123456789abcdef01234567
    failed() { echo "FAILED: $*"; exit 1; }

    # A healthy stack, as Docker's /containers/json reports it.
    app=ghcr.io/elie222/rakazo/app:$tag
    cat >healthy.json <<EOF
    [
      {"Labels":{"com.docker.compose.service":"postgres"},"State":"running","Status":"Up 3 minutes (healthy)","Image":"postgres:16@sha256:e17e","Created":1,"Ports":[]},
      {"Labels":{"com.docker.compose.service":"computer"},"State":"exited","Status":"Exited (0) 3 minutes ago","Image":"ghcr.io/elie222/rakazo/computer:$tag","Created":1,"Ports":[]},
      {"Labels":{"com.docker.compose.service":"data-init"},"State":"exited","Status":"Exited (0) 3 minutes ago","Image":"busybox:1","Created":1,"Ports":[]},
      {"Labels":{"com.docker.compose.service":"supervisor"},"State":"running","Status":"Up 3 minutes (healthy)","Image":"$app","Created":2,"Ports":[]},
      {"Labels":{"com.docker.compose.service":"api"},"State":"running","Status":"Up 2 minutes (healthy)","Image":"$app","Created":3,
       "Ports":[{"IP":"127.0.0.1","PrivatePort":3100,"PublicPort":3100,"Type":"tcp"}]},
      {"Labels":{"com.docker.compose.service":"worker"},"State":"running","Status":"Up 2 minutes","Image":"$app","Created":4,"Ports":[]},
      {"Labels":{"com.docker.compose.service":"web"},"State":"running","Status":"Up 2 minutes (healthy)","Image":"$app","Created":4,
       "Ports":[{"IP":"127.0.0.1","PrivatePort":5173,"PublicPort":5173,"Type":"tcp"}]}
    ]
    EOF
    docker_version='{"ApiVersion":"1.51","Components":[{"Name":"Engine","Version":"29.0.1"}]}'

    # serve <listen> <routes-json>: starts a fake server and waits for it.
    serve() {
      local routes; routes=$(mktemp)
      echo "$2" >"$routes"
      python3 ${./fake-server.py} "$1" "$routes" &
      servers+=($!)
      for _ in $(seq 50); do
        case $1 in
          unix:*) [ -S "''${1#unix:}" ] && return ;;
          tcp:*) (exec 3<>"/dev/tcp/127.0.0.1/''${1#tcp:}") 2>/dev/null && return ;;
        esac
        sleep 0.1
      done
      failed "fake server on $1 did not start"
    }
    servers=()
    serve tcp:18080 '{"/": {}}'
    serve tcp:18081 '{"/health": {"ok": true, "sandbox": "docker"}}'

    install -m 600 /dev/null secrets.env
    for key in POSTGRES_PASSWORD BETTER_AUTH_SECRET SCREEN_PROXY_SECRET SANDBOX_SUPERVISOR_TOKEN; do
      echo "$key=0123456789abcdef0123456789abcdef" >>secrets.env
    done
    echo "ENCRYPTION_KEY=$(printf '%064d' 7)" >>secrets.env
    mkdir -p backups/20260920T030000Z

    export RAKAZO_SECRETS_OWNER=$(id -u)
    export RAKAZO_CHECK_SECRETS_FILE=$PWD/secrets.env
    export RAKAZO_CHECK_WEB_URL=http://127.0.0.1:18080
    export RAKAZO_CHECK_API_URL=http://127.0.0.1:18081
    export RAKAZO_CHECK_IMAGE_TAG=$tag
    export RAKAZO_CHECK_COMPUTER_IMAGE_TAG=$tag
    export RAKAZO_CHECK_BACKUP_DIR=$PWD/backups

    # expect <case> <want-exit: 0|fail> <output-pattern> [<version-json> [<containers-json>]]
    expect() {
      local name=$1 want=$2 pattern=$3 version=''${4:-$docker_version} containers=''${5:-$(cat healthy.json)}
      local sock=$PWD/$name.sock code=0
      serve "unix:$sock" "{\"/version\": $version, \"/containers/json\": $containers}"
      output=$(RAKAZO_DOCKER_SOCKET=$sock rakazo-check 2>&1) || code=$?
      echo "--- $name (exit $code)"; echo "$output"
      if [ "$want" = 0 ] && [ "$code" -ne 0 ]; then failed "$name: expected success"; fi
      if [ "$want" = fail ] && [ "$code" -eq 0 ]; then failed "$name: expected failure"; fi
      grep -Eq "$pattern" <<<"$output" || failed "$name: output lacks /$pattern/"
    }
    # broken <jq filter>: the healthy stack with one thing changed.
    broken() { jq -c "$1" healthy.json; }
    service() { echo "(.[] | select(.Labels[\"com.docker.compose.service\"] == \"$1\"))"; }

    expect all-ok 0 '^ok +docker +Docker Engine 29\.0\.1 \(API 1\.51\)'
    for check in secrets stack health images backups; do
      grep -Eq "^ok +$check " <<<"$output" || failed "all-ok: no ok line for $check"
    done
    [ "$(grep -c '^ok ' <<<"$output")" = 6 ] || failed "all-ok: expected six ok lines"

    # What this host's socket served before the switch: Podman's compat API.
    expect podman fail '^FAIL +docker +.*Podman' \
      '{"ApiVersion":"1.44","Components":[{"Name":"Podman Engine","Version":"5.8.7"}]}'
    # Volume subpaths for bot homes need API 1.45 (Docker Engine 26).
    expect docker-too-old fail '^FAIL +docker +.*API 1\.44.*1\.45' \
      '{"ApiVersion":"1.44","Components":[{"Name":"Engine","Version":"25.0.5"}]}'
    # A two-digit minor must compare numerically, not as text: 1.5 < 1.45.
    expect docker-api-1-5 fail '^FAIL +docker +.*API 1\.5\b' \
      '{"ApiVersion":"1.5","Components":[{"Name":"Engine","Version":"1.0.0"}]}'

    # No daemon at all: nothing listening on the socket path.
    code=0
    output=$(RAKAZO_DOCKER_SOCKET=$PWD/missing.sock rakazo-check 2>&1) || code=$?
    echo "--- no-daemon (exit $code)"; echo "$output"
    [ "$code" -ne 0 ] || failed "no-daemon: expected failure"
    grep -Eq '^FAIL +docker +.*missing\.sock' <<<"$output" || failed "no-daemon: no FAIL line"
    grep -Eq 'next: .*systemctl' <<<"$output" || failed "no-daemon: no next step"

    chmod 640 secrets.env
    expect secrets-loose fail '^FAIL +secrets +.*mode 640'
    chmod 600 secrets.env
    sed -i '/^ENCRYPTION_KEY=/d' secrets.env
    expect secrets-missing-key fail '^FAIL +secrets +ENCRYPTION_KEY is missing'
    echo "ENCRYPTION_KEY=$(printf '%064d' 7)" >>secrets.env

    expect worker-stopped fail '^FAIL +stack +worker is exited' \
      "" "$(broken "$(service worker) |= (.State = \"exited\" | .Status = \"Exited (1) 5 seconds ago\")")"
    expect api-unhealthy fail '^FAIL +stack +api .*health check' \
      "" "$(broken "$(service api).Status = \"Up 2 minutes (unhealthy)\"")"
    expect web-missing fail '^FAIL +stack +the web container does not exist' \
      "" "$(broken "del($(service web))")"
    expect exposed fail '^FAIL +stack +.*non-loopback.*0\.0\.0\.0:5173' \
      "" "$(broken "$(service web).Ports[0].IP = \"0.0.0.0\"")"

    RAKAZO_CHECK_API_URL=http://127.0.0.1:18099 \
      expect api-down fail '^FAIL +health +the API'
    RAKAZO_CHECK_WEB_URL=http://127.0.0.1:18099 \
      expect web-down fail '^FAIL +health +the web UI'

    expect wrong-tag fail '^FAIL +images +web runs .*:edge' \
      "" "$(broken "$(service web).Image = \"ghcr.io/elie222/rakazo/app:edge\"")"
    expect wrong-computer-tag fail '^FAIL +images +computer runs' \
      "" "$(broken "$(service computer).Image = \"ghcr.io/elie222/rakazo/computer:sha-old\"")"
    # The exited computer stub may be pruned; the install is still fine.
    expect computer-pruned 0 '^ok +images' "" "$(broken "del($(service computer))")"

    # Backups only warn: rakazo-check still passes.
    touch -d '3 days ago' backups/20260920T030000Z
    expect backup-stale 0 '^warn +backups +the newest backup is 3 days old'
    rmdir backups/20260920T030000Z
    expect backup-none 0 '^warn +backups +no backups'
    RAKAZO_CHECK_BACKUP_DIR= expect backups-off 0 '^ok +images'
    grep -q backups <<<"$output" && failed "backups-off: still checked backups"

    kill "''${servers[@]}"
    touch $out
  ''
