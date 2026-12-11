# Evaluates, without building, a system shaped like a developer's workstation: Podman with
# the Docker CLI and socket, and everything the desktop module offers, a connector on the
# tailnet included, but no Rakazo server. The module must leave Podman alone and start no server.
{
  lib,
  nixpkgs,
  system,
  nixosModules,
  writeText,
}:
let
  evalHost =
    modules:
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        nixosModules.desktop
        {
          boot.loader.grub.device = "nodev";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "26.11";
          nixpkgs.config.allowUnfreePredicate = p: lib.getName p == "beeper";
          users.users.alice = {
            isNormalUser = true;
            extraGroups = [ "podman" ];
          };
          virtualisation.podman = {
            enable = true;
            dockerCompat = true;
            dockerSocket.enable = true;
          };
          programs.niri.enable = true;
          services.pipewire.enable = true;
        }
      ]
      ++ modules;
    }).config;

  everything.services.rakazo-nix = {
    desktop.enable = true;
    cli.enable = true;
    connectors.beeper = {
      enable = true;
      keyFile = "/run/agenix/beeper-bridge-key";
      desktop = {
        enable = true;
        user = "alice";
      };
      tailscale.enable = true;
    };
    meetings = {
      enable = true;
      user = "alice";
    };
  };

  workstation = evalHost [ everything ];
  nothing = evalHost [ ];
  # The server module imported by the same config, not enabled; and enabled.
  withServerModule = evalHost [
    nixosModules.server
    everything
  ];
  withServer = evalHost [
    nixosModules.server
    everything
    {
      services.rakazo-nix = {
        enable = true;
        secretsFile = "/run/agenix/rakazo.env";
        computers.provider = "none";
      };
    }
  ];
  tailscaleWithoutConnector = evalHost [
    { services.rakazo-nix.connectors.beeper.tailscale.enable = true; }
  ];
  tailscaleOff = evalHost [
    everything
    { services.tailscale.enable = lib.mkForce false; }
  ];

  evaluates = config: builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath;
  failed = config: map (a: a.message) (lib.filter (a: !a.assertion) config.assertions);
  expect = name: ok: if ok then name else throw "rakazo desktop eval check failed: ${name}";

  packageNames = config: map lib.getName config.environment.systemPackages;
  cliBinary = config: config.services.rakazo-nix.cli.package.meta.mainProgram;
  script = workstation.systemd.services.rakazo-tailscale-beeper.script;

  results = [
    (expect "the workstation evaluates" (evaluates workstation != ""))
    (expect "with the server module imported it evaluates" (
      evaluates withServerModule != "" && evaluates withServer != ""
    ))
    (expect "Podman keeps its Docker CLI and socket, and Docker is not turned on" (
      workstation.virtualisation.podman.dockerSocket.enable
      && workstation.virtualisation.podman.dockerCompat
      && !workstation.virtualisation.docker.enable
    ))
    (expect "no server units or server users" (
      lib.all (n: n != "rakazo" && !(lib.hasPrefix "rakazo-" n) || lib.hasPrefix "rakazo-tailscale-" n) (
        lib.attrNames workstation.systemd.services
      )
      && !(workstation.users.users ? rakazo)
    ))
    (expect "the app and the CLI are installed" (
      lib.elem "rakazo-desktop" (packageNames workstation)
      && lib.elem "rakazo-cli" (packageNames workstation)
    ))
    (expect "neither is installed unless asked for" (
      !(lib.elem "rakazo-desktop" (packageNames nothing))
      && !(lib.elem "rakazo-cli" (packageNames nothing))
      && !nothing.services.tailscale.enable
      && workstation.services.tailscale.enable
      && !(nothing.systemd.services ? rakazo-tailscale-beeper)
    ))
    (expect "the CLI is rakazo on a user's machine and rakazo-cli beside the server" (
      cliBinary workstation == "rakazo"
      && cliBinary withServerModule == "rakazo"
      && cliBinary withServer == "rakazo-cli"
    ))
    (expect "the connector is published on the tailnet, still listening on loopback" (
      lib.hasInfix "serve --bg --https=8443" script
      && lib.hasInfix "http://127.0.0.1:23380" script
      && workstation.systemd.services.beeper-bridge.environment.BRIDGE_HOST == "127.0.0.1"
      && !(lib.elem 8443 workstation.networking.firewall.allowedTCPPorts)
    ))
    (expect "exposing a connector needs it, and Tailscale, enabled" (
      lib.any (lib.hasInfix "connectors.beeper.enable") (failed tailscaleWithoutConnector)
      && lib.any (lib.hasInfix "services.tailscale.enable") (failed tailscaleOff)
    ))
  ];
in
writeText "rakazo-desktop-eval" (lib.concatLines results)
