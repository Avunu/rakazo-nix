{
  description = "Run Rakazo's published-images stack on NixOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      nixosModules.rakazo = import ./modules/rakazo.nix;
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
