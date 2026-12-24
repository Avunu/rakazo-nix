# Bot computers on a real Incus, through Rakazo's own API: services.rakazo.server with
# computers.provider = "incus" (modules/incus.nix) boots in a VM, a person signs up and starts
# a bot's computer, and upstream's provider code (the server's own, with the carried patches)
# runs commands in it over https with the restricted certificate. A venv, a symlink and
# a 100 MiB file survive sleep and wake, the screen port answers, and the computer cannot reach
# private, link-local or tailnet addresses.
#
# The computer is the NixOS one the module imports (pkgs/computer), with its real desktop. What
# is in it is tests/computer-boot.nix's part. The same scenario with upstream's published image,
# fetched by the digest the lock records:
#   nix build .#checks.<system>.incus-computers.upstream
{
  lib,
  pkgs,
  testers,
  nixosModules,
  imageLock,
  server,
}:
let
  helpers = import ./support/incus-vm.nix {
    inherit
      lib
      pkgs
      server
      imageLock
      ;
  };

  mk =
    {
      name,
      # A docker archive to pull from a registry, or null for the module's own.
      image,
      note,
      timeout,
    }:
    testers.runNixOSTest {
      name = "rakazo-incus-computers-${name}";
      nodes.machine = {
        imports = [
          nixosModules.server
          ./support/test-secrets.nix
          helpers.node.world
        ]
        ++ lib.optional (image != null) helpers.node.registry;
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
            incus.image = lib.mkIf (image != null) helpers.ref;
          };
          computer.memory = "3g";
          signups.enable = true; # the scenario signs up through the API
        };
      };
      globalTimeout = timeout;
      testScript = ''
        REF = "${helpers.ref}"
        IMAGES = ${builtins.toJSON (lib.optional (image != null) "${image}")}
        NODE = "${pkgs.nodejs_24}/bin/node"
        EXEC = "${helpers.exec}/apps/api/dist/incus-exec.js"
        WORLD = ${builtins.toJSON (lib.attrNames helpers.world)}
        IMAGE_NOTE = "${note}"
        stack = machine


        def sh(cmd, timeout=900):
            return machine.succeed(cmd, timeout=timeout)
        ${builtins.readFile ./support/incus-scenario.py}
        ${lib.optionalString (image == null) ''
          with subtest("the setup keeps this computer's image, and drops only its own older ones"):
              def aliases():
                  listed = json.loads(sh(f"incus image list --project {PROJECT} --format json"))
                  return sorted(a["name"] for image in listed for a in image["aliases"])


              [current] = aliases()
              sh("mkdir -p /tmp/i/rootfs && cd /tmp/i && echo 'architecture: x86_64\ncreation_date: 1' >metadata.yaml && tar -cf old.tar metadata.yaml rootfs && echo >>metadata.yaml && tar -cf own.tar metadata.yaml rootfs")
              sh(f"incus image import /tmp/i/old.tar --project {PROJECT} --alias nixos-old user.rakazo-nix=1")
              sh(f"incus image import /tmp/i/own.tar --project {PROJECT} --alias operators-own")
              sh("systemctl restart rakazo-incus-setup")
              assert aliases() == [current, "operators-own"], aliases()
        ''}
      '';
    };
in
(mk {
  name = "nixos";
  image = null;
  note = "computer: this flake's NixOS system";
  timeout = 3600;
})
// {
  upstream = mk {
    name = "upstream";
    image = helpers.real;
    note = "computer image: the published one, fetched by digest ${imageLock.images.computer.digest}";
    timeout = 7200;
  };
}
