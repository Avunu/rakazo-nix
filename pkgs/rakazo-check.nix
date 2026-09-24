{
  writeShellApplication,
  curl,
  jq,
}:
writeShellApplication {
  name = "rakazo-check";
  runtimeInputs = [
    curl
    jq
  ];
  text = ''
    socket=''${RAKAZO_DOCKER_SOCKET:-/run/docker.sock}

    ok() { printf 'ok    %-8s %s\n' "$1" "$2"; }
    # fail <check> <what is wrong> <next step>; stops at the first failure.
    fail() {
      printf 'FAIL  %-8s %s\n' "$1" "$2"
      printf '      %-8s next: %s\n' "" "$3"
      exit 1
    }

    check_docker() {
      local version engine api
      if ! version=$(curl -fsS --unix-socket "$socket" http://docker/version 2>/dev/null); then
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

    check_docker
  '';
}
