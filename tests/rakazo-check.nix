# Runs rakazo-check against a fake Docker daemon and asserts on its verdict.
{
  runCommand,
  python3,
  rakazo-check,
}:
runCommand "rakazo-check-test"
  {
    nativeBuildInputs = [
      python3
      rakazo-check
    ];
  }
  ''
    # expect <case> <version-json> <want-exit: 0|fail> <output-pattern>
    expect() {
      local name=$1 body=$2 want=$3 pattern=$4
      local sock=$PWD/$name.sock output code=0
      python3 ${./fake-docker.py} "$sock" "$body" &
      local server=$!
      for _ in $(seq 50); do [ -S "$sock" ] && break; sleep 0.1; done
      output=$(RAKAZO_DOCKER_SOCKET=$sock rakazo-check 2>&1) || code=$?
      kill "$server"
      echo "--- $name (exit $code)"; echo "$output"
      if [ "$want" = 0 ] && [ "$code" -ne 0 ]; then echo "FAILED: $name: expected success"; exit 1; fi
      if [ "$want" = fail ] && [ "$code" -eq 0 ]; then echo "FAILED: $name: expected failure"; exit 1; fi
      grep -Eq "$pattern" <<<"$output" || { echo "FAILED: $name: output lacks /$pattern/"; exit 1; }
    }

    expect docker-ok \
      '{"ApiVersion":"1.51","Components":[{"Name":"Engine","Version":"29.0.1"}]}' \
      0 '^ok +docker +Docker Engine 29\.0\.1 \(API 1\.51\)'

    # What this host's socket served before the switch: Podman's compat API.
    expect podman \
      '{"ApiVersion":"1.44","Components":[{"Name":"Podman Engine","Version":"5.8.7"}]}' \
      fail '^FAIL +docker +.*Podman'

    # Volume subpaths for bot homes need API 1.45 (Docker Engine 26).
    expect docker-too-old \
      '{"ApiVersion":"1.44","Components":[{"Name":"Engine","Version":"25.0.5"}]}' \
      fail '^FAIL +docker +.*API 1\.44.*1\.45'

    # A two-digit minor must compare numerically, not as text: 1.5 < 1.45.
    expect docker-api-1-5 \
      '{"ApiVersion":"1.5","Components":[{"Name":"Engine","Version":"1.0.0"}]}' \
      fail '^FAIL +docker +.*API 1\.5\b'

    # No daemon at all: nothing listening on the socket path.
    code=0
    output=$(RAKAZO_DOCKER_SOCKET=$PWD/missing.sock rakazo-check 2>&1) || code=$?
    echo "--- no-daemon (exit $code)"; echo "$output"
    [ "$code" -ne 0 ] || { echo "FAILED: no-daemon: expected failure"; exit 1; }
    grep -Eq '^FAIL +docker +.*missing\.sock' <<<"$output" || { echo "FAILED: no-daemon: no FAIL line"; exit 1; }
    grep -Eq 'next: .*systemctl' <<<"$output" || { echo "FAILED: no-daemon: no next step"; exit 1; }

    touch $out
  ''
