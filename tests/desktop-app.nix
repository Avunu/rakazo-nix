# Starts the packaged desktop app and CLI as a user would: an X session on a machine with
# only the desktop module. The app must open its window, draw its first screen and stay up
# with auto-update off; the CLI must reach a server and authorize with its key.
{
  nixpkgs,
  testers,
  python3,
  writeText,
  nixosModules,
}:
let
  fakeServer = writeText "fake-rakazo.py" ''
    import json
    from http.server import BaseHTTPRequestHandler, HTTPServer

    class H(BaseHTTPRequestHandler):
        def do_GET(self):
            ok = self.path == "/api/v1/models" and self.headers["authorization"] == "Bearer test-key"
            body = {"data": [{"id": "bot-1", "name": "Research", "owned_by": "alice"}]} if ok else {"error": {"message": "bad key"}}
            data = json.dumps(body).encode()
            self.send_response(200 if ok else 401)
            self.send_header("content-type", "application/json")
            self.end_headers()
            self.wfile.write(data)

    HTTPServer(("127.0.0.1", 8080), H).serve_forever()
  '';
in
testers.runNixOSTest {
  name = "rakazo-desktop-app";
  enableOCR = true;

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [
        nixosModules.client
        "${nixpkgs}/nixos/tests/common/x11.nix"
        "${nixpkgs}/nixos/tests/common/user-account.nix"
      ];
      test-support.displayManager.auto.user = "alice";
      virtualisation.memorySize = 4096;
      virtualisation.cores = 4;
      environment.systemPackages = [ pkgs.xdotool ];

      services.rakazo.client = {
        desktop.enable = true;
        cli.enable = true;
      };

      systemd.services.fake-rakazo = {
        wantedBy = [ "multi-user.target" ];
        serviceConfig.ExecStart = "${python3.interpreter} ${fakeServer}";
      };
    };

  testScript = ''
    def as_alice(command):
        session = "DISPLAY=:0 XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus"
        return f"su - alice -c '{session} {command}'"

    machine.wait_for_x()

    with subtest("the CLI starts, authorizes and lists bots"):
        machine.wait_for_unit("fake-rakazo.service")
        machine.wait_for_open_port(8080)
        env = "RAKAZO_URL=http://127.0.0.1:8080 RAKAZO_API_KEY="
        out = machine.succeed(as_alice(f"{env}test-key rakazo bots"))
        assert "Research  (alice)  bot-1" in out, out
        out = machine.fail(as_alice(f"{env}wrong rakazo bots 2>&1"))
        assert "bad key" in out, out
        machine.succeed(as_alice("rakazo login --url http://127.0.0.1:8080 --key test-key"))
        machine.succeed("grep -q test-key /home/alice/.config/rakazo/config.json")

    with subtest("the desktop app opens its window and draws its first screen"):
        machine.succeed(as_alice("rakazo-desktop >/tmp/app.log 2>&1 &"))
        machine.wait_until_succeeds(as_alice("xdotool search --onlyvisible --class rakazo"), timeout=180)
        # A first launch opens Rakazo Cloud, which this machine cannot reach.
        machine.wait_for_text(r"(Switch server|reach Rakazo Cloud)", timeout=180)
        machine.sleep(20)
        machine.screenshot("rakazo-desktop")
        machine.succeed(as_alice("xdotool search --onlyvisible --class rakazo"))
        print(machine.succeed("cat /tmp/app.log"))

    with subtest("auto-update is off and a launcher would start the command by name"):
        pid = machine.succeed("pgrep -o -x -u alice rakazo").strip()
        # appimage-exec's own debug hook: run this in place of the app, with its
        # environment. Chromium overwrites /proc/<pid>/environ, so that can't be read.
        environ = machine.succeed(as_alice("APPIMAGE_DEBUG_EXEC=/usr/bin/env rakazo-desktop"))
        assert "RAKAZO_DISABLE_AUTO_UPDATE=1\n" in environ, environ
        assert "APPIMAGE=rakazo-desktop\n" in environ, environ
        # Chromium's own sandbox works inside the FHS environment: AppRun did not have to
        # turn it off.
        cmdline = machine.succeed(f"tr '\\0' ' ' </proc/{pid}/cmdline")
        assert "--no-sandbox" not in cmdline, cmdline
        machine.succeed("grep -x 'Exec=rakazo-desktop %U' /run/current-system/sw/share/applications/rakazo.desktop")
  '';
}
