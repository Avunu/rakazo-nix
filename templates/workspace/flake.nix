{
  description = "A workspace for developing Rakazo, with the upstream checkout in rakazo/";

  inputs = {
    rakazo-nix.url = "github:Avunu/rakazo-nix/release";
    nixpkgs.follows = "rakazo-nix/nixpkgs";
  };

  # devenv's own tools are in its cache, and a bot's computer's Nix in Determinate's, not in
  # cache.nixos.org.
  nixConfig = {
    extra-substituters = [
      "https://cache.avunu.io/rakazo-nix"
      "https://cache.avunu.io/nix-devops"
      "https://devenv.cachix.org"
      "https://install.determinate.systems"
    ];
    extra-trusted-public-keys = [
      "rakazo-nix-1:h7jUJ9CKPLIIM2Nxu/1dWVzXRx7s9fahAbPB1OnJd6c="
      "nix-devops-1:yB/UIHsKLQXLTkDUo+pIbsDj1R9gpKsjqVpR7ZHu1gE="
      "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
      "cache.flakehub.com-3:hJuILl5sVK4iKm86JzgdXW12Y2Hwd5G07qKtHTOcDCM="
    ];
  };

  outputs =
    inputs@{ rakazo-nix, ... }:
    rakazo-nix.lib.mkFlake { inherit inputs; } {
      imports = [ rakazo-nix.flakeModules.default ];
      systems = [ "x86_64-linux" ];
    };
}
