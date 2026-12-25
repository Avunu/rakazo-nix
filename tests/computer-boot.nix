# The bot computer's image in Incus, with the settings Rakazo gives an instance and without
# Rakazo: it boots, its desktop answers, and the bot can develop in it with Nix.
{
  lib,
  pkgs,
  testers,
  computer,
}:
let
  # What Rakazo's provider sets on an instance (incus-sandbox.ts), as `incus launch -c`.
  config = {
    "limits.cpu" = "2";
    "limits.memory" = "3GiB";
    "limits.processes" = "2048";
    "security.privileged" = "false";
    "security.nesting" = "false";
    "security.idmap.isolated" = "true";
    "security.guestapi" = "false";
    "raw.idmap" = "both 1000 1000";
  }
  // lib.mapAttrs' (name: lib.nameValuePair "environment.${name}") computer.environment;
  # A binary cache in the bot's home: the test has no internet.
  cache = pkgs.mkBinaryCache { rootPaths = [ pkgs.postgresql ]; };
  # A program that is not built for NixOS: its loader is the usual one, and it needs zlib.
  foreign =
    pkgs.runCommandCC "foreign"
      {
        nativeBuildInputs = [ pkgs.patchelf ];
        buildInputs = [ pkgs.zlib ];
      }
      ''
        mkdir -p $out
        echo '#include <stdio.h>
        #include <zlib.h>
        int main(void) { printf("zlib %s\n", zlibVersion()); return 0; }' >t.c
        $CC t.c -lz -o $out/foreign
        patchelf --set-interpreter /lib64/ld-linux-x86-64.so.2 --remove-rpath $out/foreign
      '';
in
testers.runNixOSTest {
  name = "rakazo-computer-boot";
  nodes.machine = {
    virtualisation = {
      memorySize = 6144;
      cores = 4;
      diskSize = 24576;
      incus = {
        enable = true;
        preseed = {
          storage_pools = [
            {
              name = "default";
              driver = "dir";
            }
          ];
          networks = [
            {
              name = "br0";
              type = "bridge";
              config = {
                "ipv4.address" = "10.77.0.1/24";
                "ipv4.nat" = "true";
                "ipv6.address" = "none";
              };
            }
          ];
          profiles = [
            {
              name = "default";
              devices = {
                root = {
                  type = "disk";
                  path = "/";
                  pool = "default";
                };
                eth0 = {
                  type = "nic";
                  name = "eth0";
                  network = "br0";
                };
              };
            }
          ];
        };
      };
    };
    networking = {
      nftables.enable = true;
      firewall.trustedInterfaces = [ "br0" ];
    };
    boot.kernel.sysctl."net.bridge.bridge-nf-call-iptables" = 0;
    users.users.root = {
      subUidRanges = [
        {
          startUid = 1000;
          count = 1;
        }
      ];
      subGidRanges = [
        {
          startGid = 1000;
          count = 1;
        }
      ];
    };
  };

  testScript = ''
    import shlex


    def bot(script, timeout=300):
        """As Rakazo runs a command: uid 1000, outside any login."""
        code, out = machine.execute(
            "incus exec c1 --user 1000 --group 1000 --cwd /home/rakazo -- setpriv --no-new-privs --"
            f" bash -c {shlex.quote(script)} 2>&1 </dev/null",
            timeout=timeout,
        )
        print(f"==> {script}\n{out}")
        assert code == 0, (script, code, out)
        return out


    machine.wait_for_unit("incus-preseed.service")
    with subtest("the image is imported"):
        machine.succeed("incus image import ${computer}/metadata.tar.xz ${computer}/rootfs.squashfs --alias c")
        print(machine.succeed("incus image list; du -Lh ${computer}/*"))
    machine.succeed("install -d -o 1000 -g 1000 -m 700 /srv/home")
    machine.succeed("incus init c c1 --ephemeral ${
      lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "-c ${lib.escapeShellArg "${k}=${v}"}") config)
    }")
    machine.succeed("incus config device add c1 home disk source=/srv/home path=/home/rakazo")

    with subtest("it boots, and the desktop answers"):
        machine.succeed("incus start c1")
        try:
            machine.wait_until_succeeds(
                "ip=$(incus list c1 --format json | ${lib.getExe pkgs.jq} -r"
                " '.[0].state.network.eth0.addresses[]|select(.family==\"inet\").address')"
                " && curl -fsS -m 5 -o /dev/null http://$ip:6080/embed.html",
                timeout=180,
            )
        finally:
            print(machine.execute("incus exec c1 -- systemd-analyze; incus exec c1 -- systemctl --failed --no-pager; incus exec c1 -- journalctl -b -p warning --no-pager | tail -60; incus exec c1 -- sh -c 'cat /tmp/rakazo/*.log' | tail -40")[1])
    with subtest("nothing failed to start"):
        machine.wait_until_succeeds("incus exec c1 -- systemctl is-system-running --wait", timeout=60)

    with subtest("the bot is an ordinary user"):
        assert bot("id -u; id -g").split() == ["1000", "1000"]
        bot("! sudo -n true; ! su -c true; test ! -w /nix/store; touch ~/mine")
        assert machine.succeed("stat -c %u /srv/home/mine").strip() == "1000"

    with subtest("what Rakazo runs by path is there"):
        bot("for p in /bin/sh /bin/bash /usr/bin/env /usr/bin/python3 /usr/bin/setpriv /usr/bin/websockify"
            " /usr/libexec/xdg-desktop-portal /usr/libexec/xdg-desktop-portal-gtk /usr/local/bin/rakazo-browser"
            " /usr/local/bin/agent-browser /usr/local/lib/librakazo-xcapture.so /usr/share/novnc/embed.html; do"
            " test -e $p || { echo missing $p; exit 1; }; done")
        bot("for c in python3 python flock Xvfb xdpyinfo x11vnc fluxbox xdotool wmctrl xterm websockify import"
            " pgrep pkill dbus-launch curl git gh jq rg fd file sqlite3 unzip ssh uv node nix direnv ip ping; do"
            " command -v $c >/dev/null || { echo missing $c; exit 1; }; done")
        bot("test -e /etc/chromium/policies/managed/rakazo-chromium.json")
        bot("agent-browser --version; python3 -c 'import websockets'")
        bot("python3 -c 'import ctypes; ctypes.CDLL(\"/usr/local/lib/librakazo-xcapture.so\")'")

    with subtest("Chromium opens on the screen, under the name Rakazo looks for"):
        bot("nohup rakazo-browser about:blank >/tmp/browser.log 2>&1 &")
        try:
            machine.wait_until_succeeds("incus exec c1 --user 1000 -- wmctrl -lx | grep 'chromium  '", timeout=90)
        finally:
            print(machine.execute("incus exec c1 --user 1000 -- wmctrl -lx; incus exec c1 -- tail -20 /tmp/browser.log")[1])
        bot("curl -fsS http://127.0.0.1:9222/json/version")

    with subtest("the page browser drives it, and pages have WebGL"):
        page = (
            "<title>loading</title><script>document.title ="
            " document.createElement('canvas').getContext('webgl') ? 'webgl works' : 'no webgl'</script>"
        )
        bot(f"mkdir -p ~/site && echo {shlex.quote(page)} >~/site/index.html")
        bot("cd ~/site && nohup python3 -m http.server 8123 >/tmp/site.log 2>&1 &")
        shown = bot("sleep 1; rakazo-page-browser navigate '{\"url\": \"http://127.0.0.1:8123/\"}'")
        assert "webgl works" in shown, shown

    with subtest("the bot uses Nix: its settings, a binary cache, a build, PostgreSQL"):
        shown = bot("nix config show")
        assert "cache.avunu.io/odoo-nix" in shown and "odoo-nix-1:" in shown
        # No internet here, so the daemon gets a cache in the home, which is not signed.
        machine.succeed("cp -r --no-preserve=mode ${cache} /srv/home/cache && chown -R 1000:1000 /srv/home/cache")
        machine.succeed(
            "incus exec c1 -- systemctl set-environment"
            " NIX_CONFIG=$'substituters = file:///home/rakazo/cache\nrequire-sigs = false'",
            "incus exec c1 -- systemctl restart nix-daemon.service",
        )
        bot("nix path-info -r /run/current-system >/dev/null; nix flake --help >/dev/null")
        bot("test ! -e ${pkgs.postgresql} && nix build --no-link ${pkgs.postgresql}")
        bot("""nix build --impure --no-link --print-out-paths --expr 'derivation {
          name = "built-here"; system = "x86_64-linux"; builder = "/bin/sh";
          args = [ "-c" "echo built > $out" ]; }' | xargs cat | grep -x built""")
        assert "42" in bot("""set -e
          d=$(mktemp -d); PATH=${pkgs.postgresql}/bin:$PATH
          initdb -D $d/db -U postgres --auth=trust >/dev/null
          pg_ctl -w -D $d/db -l $d/log -o "-k $d -c listen_addresses=" start >/dev/null
          psql -h $d -U postgres -Atc 'select 40 + 2'
          pg_ctl -w -D $d/db stop >/dev/null""")

    with subtest("a program not built for NixOS runs"):
        machine.succeed("cp ${foreign}/foreign /srv/home/foreign && chown 1000:1000 /srv/home/foreign")
        bot("~/foreign | grep zlib")

    with subtest("a login shell has the same tools, and the bot's own"):
        bot("mkdir -p ~/.local/bin && printf '#!/bin/sh\\necho own\\n' >~/.local/bin/own && chmod +x ~/.local/bin/own"
            " && bash -lc 'own && command -v rakazo-browser nix git'")
  '';
}
