{
  description = "Rakazo on Nix: the server, the apps and connectors for a user's machine, and a dev environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Upstream source at one commit. The server is built from its pnpm lock, so the commit
    # pins both the code and the dependencies that run. The image lock must name the same
    # commit; the module refuses a mismatch.
    rakazo = {
      url = "github:elie222/rakazo/22aeb7fa8f57798ed4fd5fa953c0f62366b9da44";
      flake = false;
    };
    flake-parts = {
      url = "github:hercules-ci/flake-parts";
      inputs.nixpkgs-lib.follows = "nixpkgs";
    };
    # The dev shell (modules/devenv.nix) is a devenv module, as in frappe-nix and odoo-nix.
    devenv.url = "github:cachix/devenv";
    # The pnpm lock importer, as frappe-nix and odoo-nix take it.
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

  # Outputs are in lib/flake.nix, which finds packages, checks and parts by directory.
  outputs =
    inputs: inputs.flake-parts.lib.mkFlake { inherit inputs; } { imports = [ ./lib/flake.nix ]; };
}
