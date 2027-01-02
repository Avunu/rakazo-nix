{
  description = "Rakazo on Nix: the server, the apps and connectors for a user's machine, and a dev environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Upstream source at one commit. The server is built from its pnpm lock, so the commit
    # pins both the code and the dependencies that run. The image lock must name the same
    # commit; the module refuses a mismatch.
    rakazo = {
      url = "github:elie222/rakazo/v0.48.0";
      flake = false;
    };
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    # The dev shell (modules/devenv.nix) is a devenv module, as in frappe-nix and odoo-nix.
    devenv.url = "github:cachix/devenv";
    # The pnpm lock importer, as frappe-nix and odoo-nix take it.
    nix-devops = {
      url = "github:Avunu/nix-devops/release";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
    };
    # The NixOS modules Avunu's machines share: a bot's computer is one of them.
    nixos-common = {
      url = "github:Avunu/nixos-common/release";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-parts.follows = "flake-parts";
      inputs.nix-devops.follows = "nix-devops";
    };
    # pnpm2nix's lockfile.nix turns the lock into one fetch per package. A source tree, not
    # a flake, so its own inputs add nothing to this lock.
    pnpm2nix = {
      url = "github:FliegendeWurst/pnpm2nix-nzbr";
      flake = false;
    };
  };

  # Nix takes a nixConfig only from the flake it is run on, never from an input's, so this names
  # nix-devops's cache too, which this repository builds on, and devenv's, which has the tools
  # its shells are made with, and Determinate's, for the Nix in a bot's computer. All are public.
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

  # Outputs are in lib/flake.nix, which finds packages, checks and parts by directory.
  outputs =
    inputs: inputs.flake-parts.lib.mkFlake { inherit inputs; } { imports = [ ./lib/flake.nix ]; };
}
