# Boots the module on a VM with real Docker next to a "LAN" VM, and checks
# from inside containers that bot networks (the pool) reach the internet and
# DNS but not the host or the LAN, while the stack's own subnet still can.
# The stack itself never starts: only the firewall and Docker are under test.
{
  testers,
  dockerTools,
  busybox,
  callPackage,
  rakazoModule,
  standin ? callPackage ./standin-image.nix { },
}:
let
  probe = dockerTools.buildImage {
    name = "probe";
    tag = "latest";
    copyToRoot = busybox;
    config.Cmd = [ "sh" ];
  };
  # An address outside every private range, standing in for the internet.
  public = "203.0.113.10";

  httpServer = port: {
    wantedBy = [ "multi-user.target" ];
    serviceConfig.ExecStart = "${busybox}/bin/httpd -f -p ${toString port} -h /etc";
  };
in
testers.runNixOSTest {
  name = "rakazo-computer-isolation";

  nodes.host =
    { lib, nodes, ... }:
    {
      imports = [
        rakazoModule
        ./test-secrets.nix
      ];
      services.rakazo = {
        enable = true;
        # The stack never starts here, so tiny stand-ins keep the image
        # options valid without pulling the real multi-GB images.
        images = {
          app = standin;
          computer = standin;
          postgres = standin;
          busybox = standin;
        };
      };
      systemd.targets.rakazo.wantedBy = lib.mkForce [ ];
      # The workstation runs without the NixOS firewall; don't let it mask
      # what the rakazo table does.
      networking.firewall.enable = false;
      networking.interfaces.eth1.ipv4.routes = [
        {
          address = public;
          prefixLength = 32;
          via = nodes.lan.networking.primaryIPAddress;
        }
      ];
      virtualisation.memorySize = 2048;
      systemd.services.probe-http = httpServer 8080;
      systemd.services.probe-dns = httpServer 53;
    };

  nodes.lan = {
    networking.firewall.enable = false;
    networking.interfaces.eth1.ipv4.addresses = [
      {
        address = public;
        prefixLength = 32;
      }
    ];
    systemd.services.probe-http = httpServer 8080;
  };

  testScript =
    { nodes, ... }:
    let
      hostIp = nodes.host.networking.primaryIPAddress;
      lanIp = nodes.lan.networking.primaryIPAddress;
    in
    ''
      start_all()
      lan.wait_for_unit("probe-http.service")
      host.wait_for_unit("rakazo-computer-firewall.service")
      host.wait_for_unit("docker.service")
      host.wait_for_unit("probe-http.service")
      host.wait_for_unit("probe-dns.service")

      host.succeed("docker load < ${probe}")
      # Like the supervisor: no subnet given, so Docker picks from the pool.
      host.succeed("docker network create bots")
      subnet = host.succeed("docker network inspect bots -f '{{range .IPAM.Config}}{{.Subnet}}{{end}}'").strip()
      assert subnet.startswith("172.30."), f"bot network got {subnet}, not the pool"
      gateway = host.succeed("docker network inspect bots -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}'").strip()
      # Like the pinned stack networks.
      host.succeed("docker network create --subnet 172.29.0.0/24 stack")

      def fetch(net, url):
          return f"docker run --rm --network {net} probe:latest wget -q -T 5 -O /dev/null {url}"

      def bots_confined():
          host.fail(fetch("bots", "http://${hostIp}:8080/hostname"))
          host.fail(fetch("bots", f"http://{gateway}:8080/hostname"))
          host.fail(fetch("bots", "http://${lanIp}:8080/hostname"))
          host.succeed(fetch("bots", "http://${public}:8080/hostname"))
          host.succeed(fetch("bots", "http://${hostIp}:53/hostname"))

      with subtest("bot networks reach the internet and DNS, not the host or LAN"):
          bots_confined()

      with subtest("the stack's own networks still reach the host and LAN"):
          host.succeed(fetch("stack", "http://${hostIp}:8080/hostname"))
          host.succeed(fetch("stack", "http://${lanIp}:8080/hostname"))

      with subtest("a reload keeps the rules"):
          host.succeed("systemctl reload rakazo-computer-firewall.service")
          bots_confined()

      with subtest("the table is what blocks: stopping it opens the LAN"):
          host.succeed("systemctl stop rakazo-computer-firewall.service")
          host.succeed(fetch("bots", "http://${lanIp}:8080/hostname"))
    '';
}
