{
  description = "Run Rakazo's published-images stack on NixOS";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Upstream source at one commit. The server is built from its pnpm lock, so the commit
    # pins both the code and the dependencies that run. The image lock must name the same
    # commit; the module refuses a mismatch.
    rakazo = {
      url = "github:elie222/rakazo/22aeb7fa8f57798ed4fd5fa953c0f62366b9da44";
      flake = false;
    };
    # The pnpm lock importer, and the flake-parts module it needs, as frappe-nix and
    # odoo-nix take them.
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    python-devops-nix = {
      url = "github:Avunu/python-devops-nix/release";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
    # pnpm2nix's lockfile.nix turns the lock into one fetch per package. A source tree, not
    # a flake, so its own inputs add nothing to this lock.
    pnpm2nix = {
      url = "github:FliegendeWurst/pnpm2nix-nzbr";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      rakazo,
      python-devops-nix,
      pnpm2nix,
      ...
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      lock = builtins.fromJSON (builtins.readFile ./image-lock.json);
      # The bot computer image, by the name the supervisor starts bots from.
      computerRef = "${lock.images.computer.name}:${lock.images.computer.tag}";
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
          services.rakazo.package = lib.mkDefault self.packages.${system}.rakazo-server;
        };
      nixosModules.default = self.nixosModules.rakazo;
      nixosModules.meetings = ./modules/meetings.nix;

      packages.${system} = {
        # The server (api, worker, web, supervisor) built from Rakazo's pnpm lock, to run
        # with no container. Built in place, so it runs from its own tree.
        rakazo-server = pkgs.callPackage ./pkgs/rakazo/default.nix {
          inherit pkgs pnpm2nix;
          nodeLib = python-devops-nix.lib.node;
          upstream = rakazo;
        };
        rakazo-secrets = pkgs.callPackage ./pkgs/rakazo-secrets.nix { };
        rakazo-check = pkgs.callPackage ./pkgs/rakazo-check.nix {
          inherit (self.packages.${system}) rakazo-secrets;
          inherit computerRef;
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
          inherit computerRef;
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
        native-stack = pkgs.callPackage ./tests/native-stack.nix {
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
