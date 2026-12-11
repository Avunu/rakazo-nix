# services.rakazo-nix.connectors.privateHosts: what it sets, and what it refuses.
{
  lib,
  nixpkgs,
  nixosModules,
  runCommand,
  system,
}:
let
  eval =
    hosts:
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        nixosModules.server
        {
          boot.loader.grub.device = "nodev";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "26.11";
          services.rakazo-nix = {
            enable = true;
            secretsFile = "/run/agenix/rakazo.env";
            connectors.privateHosts = hosts;
          };
        }
      ];
    }).config;
  variable =
    unit: config: config.systemd.services."rakazo-${unit}".environment.MCP_PRIVATE_HOSTS or null;
  refused = config: lib.any (a: !a.assertion) config.assertions;

  listed = eval [
    "workstation.example.ts.net"
    "xn--bcher-kva.example.com"
  ];
  expected = "workstation.example.ts.net,xn--bcher-kva.example.com";
  bad = [
    "https://workstation.example.com"
    "workstation.example.com:443"
    "workstation.example.com/mcp"
    "*.example.com"
    "workstation.example.com."
    "alice@workstation.example.com"
    "a.example.com,b.example.com"
    "100.64.0.1"
    "fd00::1"
    "2130706433"
    "0x7f000001"
    ""
  ];
in
assert variable "api" (eval [ ]) == null && variable "worker" (eval [ ]) == null;
assert variable "api" listed == expected && variable "worker" listed == expected;
assert variable "web" listed == null && variable "supervisor" listed == null;
assert !(refused listed);
assert lib.all (name: refused (eval [ name ])) bad;
assert builtins.unsafeDiscardStringContext listed.system.build.toplevel.drvPath != "";
runCommand "rakazo-patches-eval" { } "touch $out"
