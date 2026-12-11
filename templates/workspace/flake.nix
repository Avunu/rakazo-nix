{
  description = "A workspace for developing Rakazo, with the upstream checkout in rakazo/";

  inputs = {
    rakazo-nix.url = "github:Avunu/rakazo-nix/release";
    nixpkgs.follows = "rakazo-nix/nixpkgs";
  };

  # devenv's own tools are in its cache, not in cache.nixos.org.
  nixConfig = {
    extra-substituters = [ "https://devenv.cachix.org" ];
    extra-trusted-public-keys = [
      "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
    ];
  };

  outputs =
    inputs@{ rakazo-nix, ... }:
    rakazo-nix.lib.mkFlake { inherit inputs; } {
      imports = [ rakazo-nix.flakeModules.default ];
      systems = [ "x86_64-linux" ];
    };
}
