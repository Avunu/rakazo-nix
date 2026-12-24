# Bot computers on a real Incus, through Rakazo's own API: services.rakazo.server with
# computers.provider = "incus" (modules/incus.nix) boots in a VM, a person signs up and starts
# a bot's computer, and upstream's provider code (the server's own, with the carried home
# mount) runs commands in it over https with the restricted certificate. A venv, a symlink and
# a 100 MiB file survive sleep and wake, the screen port answers, and the computer cannot reach
# private, link-local or tailnet addresses.
#
# The computer image is a stand-in in `nix flake check`, so no multi-GB image is fetched. The
# same scenario with the published image, fetched by the digest the lock records:
#   nix build .#checks.<system>.incus-computers.real
#
# The stand-in carries Nix as computers.nix.enable's image does (pkgs/computer-image.nix), and a
# bot uses it (support/incus-nix.py). The same on the published image: `.realNix`.
{
  lib,
  pkgs,
  testers,
  nixosModules,
  imageLock,
  server,
  computer-image,
}:
let
  helpers = import ./support/incus-vm.nix {
    inherit
      lib
      pkgs
      server
      imageLock
      computer-image
      ;
  };

  mk =
    {
      name,
      image,
      note,
      memory,
      timeout,
      screen,
      nix ? false,
    }:
    testers.runNixOSTest {
      name = "rakazo-incus-computers-${name}";
      nodes.machine = {
        imports = [
          nixosModules.server
          ./support/test-secrets.nix
          helpers.node.registry
          helpers.node.world
        ];
        virtualisation = {
          memorySize = 12288;
          cores = 4;
          diskSize = 32768;
        };
        networking.hostId = "01234567";
        # The scenario runs a computer into its memory limit; test VMs panic at that.
        boot.kernel.sysctl."vm.panic_on_oom" = lib.mkForce 0;
        services.rakazo.server = {
          enable = true;
          computers = {
            provider = "incus";
            incus.image = helpers.ref;
          };
          computer.memory = memory;
          signups.enable = true; # the scenario signs up through the API
        };
      };
      globalTimeout = timeout;
      testScript = ''
        REF = "${helpers.ref}"
        IMAGE = "${image}"
        NODE = "${pkgs.nodejs_24}/bin/node"
        EXEC = "${helpers.exec}/apps/api/dist/incus-exec.js"
        WORLD = ${builtins.toJSON (lib.attrNames helpers.world)}
        IMAGE_NOTE = "${note}"
        SCREEN_API = ${if screen then "True" else "False"}
        stack = machine


        def sh(cmd, timeout=900):
            return machine.succeed(cmd, timeout=timeout)
        ${builtins.readFile ./support/incus-scenario.py}
        ${lib.optionalString nix ''
          NIX_CACHE = "${helpers.nixCache}"
          POSTGRES = "${pkgs.postgresql}"
          ${builtins.readFile ./support/incus-nix.py}
        ''}
      '';
    };
in
(mk {
  name = "standin";
  image = helpers.withNix helpers.standin;
  nix = true;
  note = "computer image: a stand-in (bash, python3, curl; answers on 6080 and 6100) with Nix";
  memory = "512m";
  timeout = 3600;
  screen = false;
})
// {
  real = mk {
    name = "real";
    image = helpers.real;
    note = "computer image: the published one, fetched by digest ${imageLock.images.computer.digest}";
    memory = "3g";
    timeout = 7200;
    screen = true;
  };
  # What computers.nix.enable runs: the published image with Nix, built here.
  realNix = mk {
    name = "real-nix";
    image = helpers.withNix helpers.real;
    nix = true;
    note = "computer image: the published one with Nix";
    memory = "3g";
    timeout = 7200;
    screen = true;
  };
}
