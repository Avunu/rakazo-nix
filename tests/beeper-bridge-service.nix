# Runs the Beeper bridge unit, with all its sandboxing, against a fake Beeper
# Desktop on the same VM: it waits for a token, serves only with the key
# from its keyFile, and stops for good on a token with more than `read`.
{
  testers,
  python3,
  writeText,
  callPackage,
  nixosModules,
  standin ? callPackage ./support/standin-image.nix { },
}:
let
  # Answers introspection with the scope in /run/fake-scope, and one route.
  fakeBeeper = writeText "fake-beeper.py" ''
    import json
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class H(BaseHTTPRequestHandler):
        def reply(self, body):
            data = json.dumps(body).encode()
            self.send_response(200)
            self.send_header("content-type", "application/json")
            self.end_headers()
            self.wfile.write(data)

        def do_POST(self):
            self.rfile.read(int(self.headers.get("content-length", 0)))
            if self.path == "/oauth/introspect":
                self.reply({"active": True, "scope": open("/run/fake-scope").read().strip()})
            else:
                self.send_error(404)

        def do_GET(self):
            if self.path == "/v1/accounts":
                self.reply([{"accountID": "signal", "network": "Signal", "bridge": {}, "status": "ok",
                             "user": {"id": "me", "fullName": "Alex"}}])
            else:
                self.send_error(404)

    HTTPServer(("127.0.0.1", 23373), H).serve_forever()
  '';
in
testers.runNixOSTest {
  name = "rakazo-beeper-bridge";

  nodes.machine =
    { lib, ... }:
    {
      imports = [
        nixosModules.server
        nixosModules.desktop
        ./support/test-secrets.nix
        ./support/test-connector-key.nix
      ];
      services.rakazo-nix = {
        enable = true;
        connectors.beeper.enable = true;
        # The stack never starts here, so a tiny stand-in keeps the image
        # option valid without pulling the real multi-GB image.
        images.computer = standin;
      };
      systemd.targets.rakazo.wantedBy = lib.mkForce [ ];
      systemd.services.fake-beeper = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${python3.interpreter} ${fakeBeeper}";
      };
    };

  testScript = ''
    import json

    rpc = (
        "curl -s -o /tmp/out -w '%{{http_code}}' -X POST http://127.0.0.1:23380/mcp "
        "-H 'accept: application/json, text/event-stream' -H 'content-type: application/json' "
        "{auth} -d '{body}'"
    )

    def call(body, key=None):
        auth = f"-H 'authorization: Bearer {key}'" if key else ""
        status = machine.succeed(rpc.format(auth=auth, body=json.dumps(body))).strip()
        return status, machine.succeed("cat /tmp/out")

    machine.wait_for_unit("fake-beeper.service")
    machine.wait_for_open_port(23373)

    with subtest("without a token the bridge waits instead of failing"):
        machine.wait_for_unit("multi-user.target")
        machine.fail("systemctl is-active beeper-bridge.service")
        machine.fail("systemctl is-failed beeper-bridge.service")

    with subtest("with a read token it starts with the key from its keyFile"):
        machine.succeed("echo read >/run/fake-scope")
        machine.succeed("install -m 600 /dev/null /var/lib/rakazo/beeper-token && echo tok >/var/lib/rakazo/beeper-token")
        machine.succeed("systemctl start beeper-bridge.service")
        machine.wait_for_open_port(23380)
        key = machine.succeed("cat /var/lib/rakazo-test-secrets/beeper-bridge.key").strip()
        # The module makes no key of its own any more.
        machine.fail("test -e /var/lib/rakazo/beeper-bridge.key")

    with subtest("it only answers with the key"):
        status, _ = call({"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
        assert status == "401", status
        status, out = call({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}, key)
        assert status == "200", (status, out)
        names = {t["name"] for t in json.loads(out)["result"]["tools"]}
        assert "list_accounts" in names and not any("send" in n for n in names), names

    with subtest("it answers under the tailnet name `tailscale serve` passes on as Host"):
        status = machine.succeed(
            rpc.format(
                auth=f"-H 'authorization: Bearer {key}' -H 'host: workstation.example.ts.net:8443'",
                body=json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}),
            )
        ).strip()
        assert status == "200", status

    with subtest("tools reach Beeper through the sandbox"):
        status, out = call(
            {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "list_accounts", "arguments": {}}},
            key,
        )
        assert status == "200", (status, out)
        assert "Alex" in out, out

    with subtest("a token that can write stops it for good"):
        machine.succeed("echo 'read write' >/run/fake-scope")
        machine.succeed("systemctl restart beeper-bridge.service || true")
        machine.wait_until_succeeds("systemctl show -p ExecMainStatus --value beeper-bridge.service | grep -x 3")
        machine.sleep(35)
        machine.succeed("systemctl is-failed beeper-bridge.service")
        machine.fail("curl -s http://127.0.0.1:23380/mcp")
  '';
}
