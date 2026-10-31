{
  description = "Run Rakazo's published-images stack on NixOS";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Upstream source, locked to one commit on main. Main publishes images
    # tagged sha-<full commit>, so this lock pins the code that runs.
    # Consumers override it with their own commit-pinned input (see README).
    rakazo = {
      url = "github:elie222/rakazo";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      rakazo,
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      lock = builtins.fromJSON (builtins.readFile ./image-lock.json);
      # The service manifest as JSON, for the drift check. A plain build
      # input: nothing at evaluation waits on it.
      manifestJson = pkgs.writeText "rakazo-manifest.json" (
        builtins.toJSON (import ./modules/manifest.nix { appTag = lock.images.app.tag; })
      );
      composeFile = "${rakazo}/infra/compose/docker-compose.images.yml";
    in
    {
      nixosModules.rakazo =
        { lib, ... }:
        {
          imports = [ ./modules/rakazo.nix ];
          services.rakazo.upstream = lib.mkDefault rakazo;
        };
      nixosModules.default = self.nixosModules.rakazo;
      nixosModules.meetings = ./modules/meetings.nix;

      packages.${system} = {
        rakazo-secrets = pkgs.callPackage ./pkgs/rakazo-secrets.nix { };
        rakazo-check = pkgs.callPackage ./pkgs/rakazo-check.nix {
          inherit (self.packages.${system}) rakazo-secrets;
        };
        rakazo-update = pkgs.callPackage ./pkgs/rakazo-update.nix { };
        compose-drift = pkgs.callPackage ./pkgs/compose-drift.nix { };
        beeper-bridge = pkgs.callPackage ./pkgs/beeper-bridge { };
        lifeos-bridge = pkgs.callPackage ./pkgs/lifeos-bridge { };
        meeting-transcribe = pkgs.callPackage ./pkgs/meeting-transcribe.nix { };
        meeting-record = pkgs.callPackage ./pkgs/meeting-record.nix { };
        meeting-notify = pkgs.callPackage ./pkgs/meeting-notify.nix { };
        default = self.packages.${system}.rakazo-check;
      };

      checks.${system} = {
        rakazo-check = pkgs.callPackage ./tests/rakazo-check.nix {
          inherit (self.packages.${system}) rakazo-check;
        };
        rakazo-secrets = pkgs.callPackage ./tests/rakazo-secrets.nix {
          inherit (self.packages.${system}) rakazo-secrets;
        };
        rakazo-update = self.packages.${system}.rakazo-update;
        # Upstream's Compose file at the pinned commit against the manifest;
        # a failure prints the to-do list for an upgrade.
        compose-drift = pkgs.runCommand "compose-drift" { } ''
          ${self.packages.${system}.compose-drift}/bin/compose-drift \
            ${composeFile} ${manifestJson} ${./image-lock.json} ${rakazo.rev}
          touch $out
        '';
        compose-drift-detects = pkgs.callPackage ./tests/compose-drift.nix {
          inherit composeFile manifestJson;
          inherit (self.packages.${system}) compose-drift;
          lockFile = ./image-lock.json;
          rev = rakazo.rev;
        };
        beeper-bridge = self.packages.${system}.beeper-bridge;
        lifeos-bridge = self.packages.${system}.lifeos-bridge;
        meeting-transcribe = pkgs.callPackage ./tests/meeting-transcribe.nix {
          inherit (self.packages.${system}) meeting-transcribe;
        };
        meetings-service = pkgs.callPackage ./tests/meetings-service.nix {
          meetingsModule = self.nixosModules.meetings;
        };
        # Builds through shellcheck, then checks the status line the bar reads;
        # capture needs a live PipeWire session, so it's tested by hand.
        meeting-record = pkgs.callPackage ./tests/meeting-record.nix {
          inherit (self.packages.${system}) meeting-record;
        };
        meeting-notify = pkgs.callPackage ./tests/meeting-notify.nix {
          inherit (self.packages.${system}) meeting-notify;
        };
        meetings-eval = pkgs.callPackage ./tests/meetings-eval.nix {
          inherit nixpkgs system;
          meetingsModule = self.nixosModules.meetings;
        };
        beeper-bridge-service = pkgs.callPackage ./tests/beeper-bridge.nix {
          rakazoModule = self.nixosModules.rakazo;
        };
        lifeos-bridge-service = pkgs.callPackage ./tests/lifeos-bridge.nix {
          rakazoModule = self.nixosModules.rakazo;
        };
        computer-isolation = pkgs.callPackage ./tests/computer-isolation.nix {
          rakazoModule = self.nixosModules.rakazo;
        };
        stack = pkgs.callPackage ./tests/stack.nix {
          rakazoModule = self.nixosModules.rakazo;
        };
        eval = pkgs.callPackage ./tests/eval.nix {
          inherit nixpkgs system;
          upstreamRev = rakazo.rev;
          rakazoModule = self.nixosModules.rakazo;
        };
      };
    };
}
