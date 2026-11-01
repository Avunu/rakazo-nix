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

    # A healthy stack, as Docker's /containers/json reports it. Containers are
    # named rakazo-<service> and carry no Compose labels.
    app=ghcr.io/elie222/rakazo/app:$tag
    computer=ghcr.io/elie222/rakazo/computer:$tag
    appid=sha256:$(printf 'a%.0s' $(seq 64))
    pgid=sha256:$(printf 'b%.0s' $(seq 64))
    oldid=sha256:$(printf 'd%.0s' $(seq 64))
    layer() { echo "sha256:$(printf "$1%.0s" $(seq 64))"; }
    cat >healthy.json <<EOF
    [
      {"Names":["/rakazo-postgres"],"State":"running","Status":"Up 3 minutes (healthy)","Image":"postgres:16","ImageID":"$pgid","Created":1,"Ports":[]},
      {"Names":["/rakazo-supervisor"],"State":"running","Status":"Up 3 minutes (healthy)","Image":"$app","ImageID":"$appid","Created":2,"Ports":[]},
      {"Names":["/rakazo-api"],"State":"running","Status":"Up 2 minutes (healthy)","Image":"$app","ImageID":"$appid","Created":3,
       "Ports":[{"IP":"127.0.0.1","PrivatePort":3100,"PublicPort":3100,"Type":"tcp"}]},
      {"Names":["/rakazo-worker"],"State":"running","Status":"Up 2 minutes","Image":"$app","ImageID":"$appid","Created":4,"Ports":[]},
      {"Names":["/rakazo-web"],"State":"running","Status":"Up 2 minutes (healthy)","Image":"$app","ImageID":"$appid","Created":4,
       "Ports":[{"IP":"127.0.0.1","PrivatePort":5173,"PublicPort":5173,"Type":"tcp"}]}
    ]
    EOF
    # What the lock says the running images are: the layers of each tarball.
    cat >expected.json <<EOF
    {"containers":{"postgres":"postgres","supervisor":"app","api":"app","worker":"app","web":"app"},
     "images":{
       "app":{"ref":"$app","digest":"sha256:lockedapp","layers":["$(layer 1)","$(layer 2)"]},
       "computer":{"ref":"$computer","digest":"sha256:lockedcomputer","layers":["$(layer 3)"]},
       "postgres":{"ref":"postgres:16","digest":"sha256:lockedpg","layers":["$(layer 4)"]}}}
    EOF
    # What Docker reports for the loaded images, by image ID or reference.
    healthy_images=$(jq -nc \
      --arg app "/images/$appid/json" --arg pg "/images/$pgid/json" \
      --arg old "/images/$oldid/json" --arg comp "/images/$computer/json" \
      --arg l1 "$(layer 1)" --arg l2 "$(layer 2)" --arg l3 "$(layer 3)" --arg l4 "$(layer 4)" --arg l9 "$(layer 9)" \
      '{($app): {RootFS: {Layers: [$l1, $l2]}}, ($pg): {RootFS: {Layers: [$l4]}},
        ($old): {RootFS: {Layers: [$l1, $l9]}}, ($comp): {RootFS: {Layers: [$l3]}}}')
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
    serve tcp:18080 '{"/": {}, "/api/auth/ok": {"ok": true}}'
    serve tcp:18081 '{"/health": {"ok": true, "sandbox": "docker"}}'

    install -m 600 /dev/null secrets.env
    for key in POSTGRES_PASSWORD BETTER_AUTH_SECRET SCREEN_PROXY_SECRET SANDBOX_SUPERVISOR_TOKEN; do
      echo "$key=0123456789abcdef0123456789abcdef" >>secrets.env
    done
    echo "ENCRYPTION_KEY=$(printf '%064d' 7)" >>secrets.env
    echo "POSTGRES_APP_PASSWORD=fedcba9876543210fedcba9876543210" >>secrets.env
    echo "DATABASE_URL=postgres://rakazo_app:fedcba9876543210fedcba9876543210@postgres:5432/rakazo" >>secrets.env
    echo "DATABASE_MIGRATION_URL=postgres://rakazo:0123456789abcdef0123456789abcdef@postgres:5432/rakazo" >>secrets.env
    mkdir -p backups/20260920T030000Z

    export RAKAZO_SECRETS_OWNER=$(id -u)
    export RAKAZO_CHECK_SECRETS_FILE=$PWD/secrets.env
    export RAKAZO_CHECK_WEB_URL=http://127.0.0.1:18080
    export RAKAZO_CHECK_API_URL=http://127.0.0.1:18081
    export RAKAZO_CHECK_EXPECTED_IMAGES=$PWD/expected.json
    export RAKAZO_CHECK_BACKUP_DIR=$PWD/backups

    # expect <case> <want-exit: 0|fail> <output-pattern> [<version-json> [<containers-json> [<images-json>]]]
    expect() {
      local name=$1 want=$2 pattern=$3 version=''${4:-$docker_version} containers=''${5:-$(cat healthy.json)}
      local images=''${6:-$healthy_images}
      local sock=$PWD/$name.sock code=0
      serve "unix:$sock" "$(jq -nc --argjson v "$version" --argjson c "$containers" --argjson i "$images" \
        '{"/version": $v, "/containers/json": $c} + $i')"
      output=$(RAKAZO_DOCKER_SOCKET=$sock rakazo-check 2>&1) || code=$?
      echo "--- $name (exit $code)"; echo "$output"
      if [ "$want" = 0 ] && [ "$code" -ne 0 ]; then failed "$name: expected success"; fi
      if [ "$want" = fail ] && [ "$code" -eq 0 ]; then failed "$name: expected failure"; fi
      grep -Eq "$pattern" <<<"$output" || failed "$name: output lacks /$pattern/"
    }
    # broken <jq filter>: the healthy stack with one thing changed.
    broken() { jq -c "$1" healthy.json; }
    service() { echo "(.[] | select(.Names[0] == \"/rakazo-$1\"))"; }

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

    # The web UI is up, but its proxy can't reach the API (the alias bug).
    serve tcp:18082 '{"/": {}}'
    RAKAZO_CHECK_WEB_URL=http://127.0.0.1:18082 \
      expect web-proxy-broken fail '^FAIL +health +the web UI is up but can.t reach the API'


    # Same tag, different bytes: the container runs an image whose layers
    # differ from the locked tarball's.
    expect wrong-bytes fail '^FAIL +images +web runs image sha256:d+, not the locked app image sha256:lockedapp' \
      "" "$(broken "$(service web).ImageID = \"$oldid\"")"
    expect wrong-postgres fail '^FAIL +images +postgres runs image .*locked postgres image sha256:lockedpg' \
      "" "$(broken "$(service postgres).ImageID = \"$appid\"")"
    expect image-gone fail '^FAIL +images +api runs image sha256:' \
      "" "$(broken "$(service api).ImageID = \"sha256:$(printf 'e%.0s' $(seq 64))\"")"
    expect restart-hint fail 'next: .*systemctl restart rakazo.target' \
      "" "$(broken "$(service web).ImageID = \"$oldid\"")"

    # The supervisor starts bot computers from this image, so it counts too.
    expect computer-missing fail '^FAIL +images +the computer image .* is not loaded' \
      "" "" "$(jq -c "del(.[\"/images/$computer/json\"])" <<<"$healthy_images")"
    expect computer-wrong fail '^FAIL +images +the computer image .* is not the locked one \(sha256:lockedcomputer\)' \
      "" "" "$(jq -c ".[\"/images/$computer/json\"].RootFS.Layers = [\"$(layer 9)\"]" <<<"$healthy_images")"

    # Backups only warn: rakazo-check still passes.
    touch -d '3 days ago' backups/20260920T030000Z
    expect backup-stale 0 '^warn +backups +the newest backup is 3 days old'
    rmdir backups/20260920T030000Z
    expect backup-none 0 '^warn +backups +no backups'
    RAKAZO_CHECK_BACKUP_DIR= expect backups-off 0 '^ok +images'
    grep -q backups <<<"$output" && failed "backups-off: still checked backups"

    # Beeper: with the bridge key, the bridge's /health speaks for the whole path.
    echo test-bridge-key >bridge.key
    export RAKAZO_CHECK_BRIDGE_KEY_FILE=$PWD/bridge.key
    export RAKAZO_CHECK_BEEPER_URL=http://127.0.0.1:18099
    serve tcp:18083 '{"/health": {"ok": true, "scope": "read"}}'
    RAKAZO_CHECK_BRIDGE_URL=http://127.0.0.1:18083 \
      expect beeper-ok 0 '^ok +beeper +the bridge reaches Beeper Desktop with a read-only token'
    serve tcp:18084 '{"/health": {"__status": 503, "body": {"ok": false, "error": "Beeper Desktop'"'"'s API did not answer; is Beeper running?"}}}'
    RAKAZO_CHECK_BRIDGE_URL=http://127.0.0.1:18084 \
      expect beeper-closed fail '^FAIL +beeper +the bridge is up but Beeper Desktop is not answering'
    grep -Eq 'next: .*Beeper Desktop' <<<"$output" || failed "beeper-closed: no next step"
    serve tcp:18085 '{"/health": {"__status": 503, "body": {"ok": false, "error": "Beeper says this token is not active (revoked or expired)."}}}'
    RAKAZO_CHECK_BRIDGE_URL=http://127.0.0.1:18085 \
      expect beeper-revoked fail '^FAIL +beeper +Beeper refused the bridge token: .*not active'
    grep -Eq 'next: .*beeper-bridge-login' <<<"$output" || failed "beeper-revoked: no login hint"
    RAKAZO_CHECK_BRIDGE_URL=http://127.0.0.1:18099 \
      expect bridge-down fail '^FAIL +beeper +the bridge at .* does not answer'

    # Without the key (not root): both ends must answer.
    export RAKAZO_CHECK_BRIDGE_KEY_FILE=$PWD/no-such.key
    serve tcp:18086 '{"/oauth/introspect": {"active": false}}'
    serve tcp:18087 '{"/health": {"__status": 401, "body": {"error": "missing or wrong bridge key"}}}'
    RAKAZO_CHECK_BRIDGE_URL=http://127.0.0.1:18087 RAKAZO_CHECK_BEEPER_URL=http://127.0.0.1:18086 \
      expect beeper-no-root 0 '^ok +beeper +Beeper Desktop and the bridge answer \(run with sudo'
    RAKAZO_CHECK_BRIDGE_URL=http://127.0.0.1:18087 \
      expect beeper-no-root-closed fail '^FAIL +beeper +Beeper Desktop is not answering at http://127.0.0.1:18099'
    RAKAZO_CHECK_BRIDGE_URL= expect beeper-off 0 '^ok +images'
    grep -q beeper <<<"$output" && failed "beeper-off: still checked Beeper"

    kill "''${servers[@]}"
    touch $out
  ''
