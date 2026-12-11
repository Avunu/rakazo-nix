# MCP_PRIVATE_HOSTS in the running server: an HTTPS MCP server on a tailnet-range address is
# reached through the API by a listed name, and by nothing else. The checks that need no VM
# (parsing, answer classes, rebinding in the connect lookup) are in patches-vitest.
{
  testers,
  runCommand,
  openssl,
  python3,
  curl,
  jq,
  nixosModules,
}:
let
  names = [
    "tools.example.test"
    "other.example.test"
    "mixed.example.test"
    "loopback.example.test"
    "linklocal.example.test"
  ];
  tls = runCommand "rakazo-test-tls" { nativeBuildInputs = [ openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=test-ca \
      -keyout ca.key -out $out/ca.pem
    openssl req -newkey rsa:2048 -nodes -subj /CN=tools -keyout $out/key.pem -out csr.pem
    printf 'subjectAltName=${builtins.concatStringsSep "," (map (name: "DNS:${name}") names)}' > san.ext
    openssl x509 -req -in csr.pem -CA $out/ca.pem -CAkey ca.key -CAcreateserial -days 3650 \
      -extfile san.ext -out $out/cert.pem
  '';

  # A minimal MCP server (streamable HTTP, JSON answers) that logs every request it gets.
  server = ./support/patches-mcp-server.py;
in
testers.runNixOSTest {
  name = "rakazo-patches-mcp-private-hosts";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [
        nixosModules.server
        ./support/test-secrets.nix
      ];
      virtualisation = {
        memorySize = 6144;
        cores = 4;
        diskSize = 8192;
      };

      services.rakazo-nix = {
        enable = true;
        computers.provider = "none";
        signups.enable = true;
        connectors.privateHosts = [
          "tools.example.test"
          "mixed.example.test"
          "loopback.example.test"
          "linklocal.example.test"
        ];
        units = {
          api.environment.NODE_EXTRA_CA_CERTS = "${tls}/ca.pem";
          worker.environment.NODE_EXTRA_CA_CERTS = "${tls}/ca.pem";
        };
      };

      # A tailnet-range and a link-local address on this machine, and a resolver whose answers
      # the test changes.
      boot.kernelModules = [ "dummy" ];
      systemd.services.test-addresses = {
        wantedBy = [ "multi-user.target" ];
        before = [
          "test-mcp.service"
          "rakazo.target"
        ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
        };
        path = [ pkgs.iproute2 ];
        script = ''
          ip link add dummy0 type dummy
          ip addr add 100.64.0.5/32 dev dummy0
          ip addr add 169.254.7.7/32 dev dummy0
          ip link set dummy0 up
        '';
      };
      networking = {
        nameservers = [ "127.0.0.1" ];
        resolvconf.useLocalResolver = false;
      };
      services.resolved.enable = false;
      services.dnsmasq = {
        enable = true;
        resolveLocalQueries = false;
        settings = {
          no-resolv = true;
          no-hosts = true;
          listen-address = "127.0.0.1";
          bind-interfaces = true;
          addn-hosts = "/var/lib/test-dns/hosts";
        };
      };
      systemd.tmpfiles.rules = [ "d /var/lib/test-dns 0755 root root -" ];
      systemd.services.dnsmasq.preStart = ''
        cat > /var/lib/test-dns/hosts <<'HOSTS'
        100.64.0.5 tools.example.test other.example.test mixed.example.test
        192.0.2.7 mixed.example.test
        127.0.0.1 loopback.example.test
        169.254.7.7 linklocal.example.test
        HOSTS
      '';

      systemd.services.test-mcp = {
        wantedBy = [ "multi-user.target" ];
        before = [ "rakazo.target" ];
        serviceConfig = {
          ExecStart = "${python3}/bin/python3 ${server} ${tls}/cert.pem ${tls}/key.pem";
          StandardError = "journal";
        };
      };
      environment.systemPackages = [
        curl
        jq
      ];
    };

  testScript = ''
    import json

    machine.wait_for_unit("dnsmasq.service")
    machine.wait_for_unit("test-mcp.service")
    machine.wait_for_unit("postgresql.service", timeout=300)
    machine.wait_for_unit("rakazo-migrate.service", timeout=900)
    for unit in ["rakazo-api", "rakazo-worker", "rakazo-web"]:
        machine.wait_for_unit(f"{unit}.service", timeout=900)
    machine.succeed("curl -fsS http://127.0.0.1:3100/health | grep -q '\"ok\":true'")

    # The module hands the list to the two services that read it, and to no other.
    for unit in ["api", "worker"]:
        machine.succeed(f"systemctl show rakazo-{unit} -p Environment | grep -q 'MCP_PRIVATE_HOSTS=tools.example.test,mixed.example.test,loopback.example.test,linklocal.example.test'")
    for unit in ["web", "migrate"]:
        machine.fail(f"systemctl show rakazo-{unit} -p Environment | grep -q MCP_PRIVATE_HOSTS")
    machine.fail("systemctl show rakazo-api -p Environment | grep -q MCP_ALLOW_PRIVATE_ENDPOINT")

    # The names resolve as the test intends.
    machine.succeed("getent ahostsv4 tools.example.test | grep -q 100.64.0.5")
    machine.succeed("getent ahostsv4 mixed.example.test | grep -q 192.0.2.7")

    origin = "http://127.0.0.1:5173"
    machine.succeed(
        "curl -fsS -c /tmp/jar -H 'content-type: application/json' -H 'origin: %s' "
        "-d '{\"name\":\"Alice\",\"email\":\"alice@example.com\",\"password\":\"correct horse battery staple 42\"}' "
        "http://127.0.0.1:3100/api/auth/sign-up/email" % origin
    )

    def rpc(path, payload):
        status, out = machine.execute(
            "curl -sS -b /tmp/jar -o /tmp/rpc.out -w '%%{http_code}' -H 'content-type: application/json' "
            "-H 'origin: %s' -d '%s' http://127.0.0.1:3100/rpc/%s" % (origin, json.dumps({"json": payload}), path)
        )
        body = machine.succeed("cat /tmp/rpc.out")
        return int(out.strip()), body

    def server(slug, endpoint):
        return {"slug": slug, "name": slug, "transport": "streamable_http", "endpoint": endpoint}

    def requests_seen(what="request "):
        return int(machine.execute("journalctl -u test-mcp --no-pager -o cat | grep -c '^%s'" % what)[1].strip() or 0)

    def create(slug, endpoint):
        status, body = rpc("mcp/servers/create", server(slug, endpoint))
        return status, body

    # A listed name on a tailnet-range address: saved, and its tools are listed through the API.
    status, body = create("listed", "https://tools.example.test:8443/mcp")
    assert status == 200, (status, body)
    listed_id = json.loads(body)["json"]["id"]
    status, body = rpc("mcp/servers/tools", {"id": listed_id})
    assert status == 200 and "ping" in body, (status, body)
    assert requests_seen() > 0
    # OAuth discovery, which probes the server first, went through the same policy.
    assert requests_seen("request GET /.well-known/oauth-protected-resource") > 0

    # The same address under a name that is not listed, a mixed answer, loopback and link-local
    # answers, and plain HTTP all stay refused. None reaches the server.
    before = requests_seen()
    for slug, endpoint, message in [
        ("unlisted", "https://other.example.test:8443/mcp", "private address"),
        ("mixed", "https://mixed.example.test:8443/mcp", "private address"),
        ("loop", "https://loopback.example.test:8443/mcp", "private address"),
        ("linklocal", "https://linklocal.example.test:8443/mcp", "private address"),
        ("literal", "https://100.64.0.5:8443/mcp", "private host"),
        ("plain", "http://tools.example.test:8080/mcp", "HTTPS"),
        ("metadata", "https://169.254.169.254/mcp", "private"),
    ]:
        status, body = create(slug, endpoint)
        assert status != 200 and message in body, (slug, status, body)
    assert requests_seen() == before

    # A redirect from a listed host is not followed.
    status, body = create("redirect", "https://tools.example.test:8443/redirect")
    assert status == 200, (status, body)
    redirect_id = json.loads(body)["json"]["id"]
    before = requests_seen("request POST /mcp")
    status, body = rpc("mcp/servers/tools", {"id": redirect_id})
    assert status != 200, (status, body)
    assert requests_seen("request POST /redirect") > 0
    assert requests_seen("request POST /mcp") == before

    # The answer is checked on every connection: the listed name now points at loopback, where
    # the same server also listens, and nothing connects.
    machine.succeed("sed -i 's/^100.64.0.5 tools.example.test/127.0.0.1 tools.example.test/' /var/lib/test-dns/hosts && systemctl kill -s HUP dnsmasq.service")
    machine.wait_until_succeeds("getent ahostsv4 tools.example.test | grep -q 127.0.0.1")
    before = requests_seen()
    status, body = rpc("mcp/servers/tools", {"id": listed_id})
    assert status != 200, (status, body)
    assert requests_seen() == before
  '';
}
