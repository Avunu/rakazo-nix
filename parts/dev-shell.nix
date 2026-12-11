# `nix develop` (and .envrc): the tools for working on rakazo-nix itself. The shell for
# working on upstream Rakazo is flakeModules.default, which is something else.
{ inputs, self, ... }:
{
  perSystem =
    { pkgs, system, ... }:
    let
      python = pkgs.python3.withPackages (
        ps:
        [
          ps.anyio
          ps.httpx
          ps.mcp
          ps.pytest
          ps.pyyaml
          ps.uvicorn
        ]
        ++ [
          (inputs.python-devops-nix.lib.standards.package {
            inherit pkgs;
            rev = inputs.python-devops-nix.rev or null;
          })
        ]
      );
    in
    {
      devShells.default = pkgs.mkShellNoCC {
        packages = [
          python
          pkgs.actionlint
          pkgs.deadnix
          pkgs.gh
          pkgs.jq
          pkgs.nixfmt-rs
          pkgs.prek
          pkgs.ruff
          pkgs.statix
          pkgs.ty
          pkgs.zizmor
          pkgs.committed
          self.packages.${system}.rakazo-nix-tools
        ];
      };
    };
}
