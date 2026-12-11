# A user's machine publishes the Beeper connector on a real tailnet, with real tailscaled,
# the real CLI and headscale as the control server. Headscale hands out no certificates, so
# the HTTPS handshake itself is not tested; the policy below grants the node the `https`
# capability, which is what lets `serve --https` store its configuration.
{
  lib,
  testers,
  runCommand,
  openssl,
  nixosModules,
}:
let
  tls = runCommand "selfsigned" { nativeBuildInputs = [ openssl ]; } ''
    mkdir -p $out
    openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
      -keyout $out/key.pem -out $out/cert.pem \
      -subj /CN=headscale -addext subjectAltName=DNS:headscale
  '';
in
testers.runNixOSTest {
  name = "rakazo-desktop-tailscale";

  nodes.headscale = {
    services.headscale = {
      enable = true;
      settings = {
        server_url = "https://headscale";
        derp = {
          server = {
            enabled = true;
            region_id = 999;
            stun_listen_addr = "0.0.0.0:3478";
          };
          urls = [ ];
        };
        dns = {
          base_domain = "tailnet";
          override_local_dns = false;
        };
        policy.path = builtins.toFile "policy.json" (
          builtins.toJSON {
            acls = [
              {
                action = "accept";
                src = [ "*" ];
                dst = [ "*:*" ];
              }
            ];
            nodeAttrs = [
              {
                target = [ "*" ];
                attr = [ "https" ];
              }
            ];
          }
        );
      };
    };
    services.nginx = {
      enable = true;
      virtualHosts.headscale = {
        addSSL = true;
        sslCertificate = "${tls}/cert.pem";
        sslCertificateKey = "${tls}/key.pem";
        locations."/" = {
          proxyPass = "http://127.0.0.1:8080";
          proxyWebsockets = true;
        };
      };
    };
    networking.firewall.allowedTCPPorts = [ 443 ];
    networking.firewall.allowedUDPPorts = [ 3478 ];
  };

  nodes.workstation = {
    imports = [
      nixosModules.desktop
      ./support/test-connector-key.nix
    ];
    security.pki.certificateFiles = [ "${tls}/cert.pem" ];
    system.switch.enable = true;
    # A workstation already on a tailnet: Tailscale stays when exposure is turned off.
    services.tailscale.enable = true;
    services.rakazo-nix.connectors.beeper = {
      enable = true;
      tailscale.enable = true;
    };
    specialisation.moved.configuration.services.rakazo-nix.connectors.beeper.tailscale.port =
      lib.mkForce 9443;
    specialisation.unpublished.configuration.services.rakazo-nix.connectors.beeper.tailscale.enable =
      lib.mkForce false;
  };

  testScript = ''
    import json

    def served():
        config = json.loads(workstation.succeed("tailscale serve status --json"))
        return {
            host: [h.get("Proxy") for h in web["Handlers"].values()]
            for host, web in config.get("Web", {}).items()
        }

    def wait_served(expected):
        retry(lambda _: served() == expected, timeout_seconds=90)

    unit = "rakazo-tailscale-beeper.service"
    proxy = ["http://127.0.0.1:23380"]

    start_all()
    headscale.wait_for_unit("headscale")
    headscale.wait_for_open_port(443)

    with subtest("a machine that is not logged in boots, and the unit waits"):
        workstation.wait_for_unit("multi-user.target")
        workstation.wait_for_unit(unit)
        workstation.sleep(10)
        workstation.succeed(f"systemctl is-active {unit}")
        assert served() == {}, served()

    with subtest("after login the connector is served under the machine's tailnet name"):
        headscale.succeed("headscale users create test")
        key = headscale.succeed("headscale preauthkeys -u 1 create --reusable").strip()
        workstation.succeed(f"tailscale up --login-server https://headscale --auth-key {key}")
        wait_served({"workstation.tailnet:8443": proxy})
        base = workstation.succeed("readlink -f /run/current-system").strip()

    with subtest("it survives a restart of tailscaled"):
        workstation.succeed("systemctl restart tailscaled.service")
        wait_served({"workstation.tailnet:8443": proxy})

    with subtest("a new port takes the old one down"):
        workstation.succeed(f"{base}/specialisation/moved/bin/switch-to-configuration test")
        wait_served({"workstation.tailnet:9443": proxy})

    with subtest("turning exposure off takes it off the tailnet, the connector stays"):
        workstation.succeed(f"{base}/specialisation/unpublished/bin/switch-to-configuration test")
        wait_served({})
        workstation.fail(f"systemctl cat {unit}")
        workstation.succeed("systemctl cat beeper-bridge.service")
  '';
}
