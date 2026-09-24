{
  description = "Run Rakazo's published-images stack on NixOS";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Upstream source, locked to one commit on main. Main publishes images
    # tagged sha-<full commit>, so this lock pins the code that runs.
    # Update with `nix flake update rakazo`.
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
        rakazo-check = pkgs.callPackage ./pkgs/rakazo-check.nix { };
        default = self.packages.${system}.rakazo-check;
      };

      checks.${system} = {
        rakazo-check = pkgs.callPackage ./tests/rakazo-check.nix {
          inherit (self.packages.${system}) rakazo-check;
        };
        eval = pkgs.callPackage ./tests/eval.nix {
          inherit nixpkgs system;
          rakazoModule = self.nixosModules.rakazo;
        };
      };
    };
}
