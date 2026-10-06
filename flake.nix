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
    in
    {
      nixosModules.rakazo =
        { lib, ... }:
        {
          imports = [ ./modules/rakazo.nix ];
          services.rakazo.upstream = lib.mkDefault rakazo;
        };
      nixosModules.default = self.nixosModules.rakazo;

      packages.${system} = {
        rakazo-secrets = pkgs.callPackage ./pkgs/rakazo-secrets.nix { };
        rakazo-check = pkgs.callPackage ./pkgs/rakazo-check.nix {
          inherit (self.packages.${system}) rakazo-secrets;
          imageTag = "sha-${rakazo.rev}";
        };
        rakazo-update = pkgs.callPackage ./pkgs/rakazo-update.nix { };
        beeper-bridge = pkgs.callPackage ./pkgs/beeper-bridge { };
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
        beeper-bridge = self.packages.${system}.beeper-bridge;
        beeper-bridge-service = pkgs.callPackage ./tests/beeper-bridge.nix {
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
