# rakazo-nix-tools (py/rakazo_nix_tools), the repository's own command. It is built here
# rather than in pkgs/ because it stands on python-devops-nix's standards-core, and
# packages in pkgs/ get no flake inputs.
{ inputs, ... }:
{
  perSystem =
    {
      config,
      pkgs,
      ...
    }:
    {
      packages = {
        rakazo-nix-tools = import ../py/rakazo_nix_tools/package.nix {
          inherit pkgs;
          base = inputs.python-devops-nix.lib;
          coreRev = inputs.python-devops-nix.rev or null;
        };
        # For pr-policy.yml, from this flake's nixpkgs.
        inherit (pkgs) committed;
      };
      checks.package-rakazo-nix-tools = config.packages.rakazo-nix-tools;
    };
}
