# What this repository asserts about its own files, from python-devops-nix's lib.checks
# (its docs/conventions.md), and the workflows' own linters.
#
# Not here: `lib.checks.conventions`' env-vars and the option and flag checks. They hold a
# framework to its devguard and restore interface, which rakazo-nix does not have, so the
# conventions that do apply are registered one by one.
{ inputs, self, ... }:
{
  perSystem =
    { pkgs, system, ... }:
    let
      base = inputs.python-devops-nix.lib.checks;
      repository = {
        inherit pkgs;
        src = self;
        product = "rakazo-nix";
      };
      check = base.mk {
        inherit pkgs;
        inherit (repository) product;
      };
    in
    {
      checks = {
        # nixfmt-rs, statix and deadnix over every .nix file.
        nix-lint = base.nixLint (
          repository
          // {
            # statix.toml sets one thing more than the base's; it says why.
            compareStatix = false;
          }
        );

        # .editorconfig, the prek hooks, committed.toml and ruff.toml carry the base's settings.
        shared-config = base.sharedConfig repository;

        # Every action is pinned by commit, and Dependabot's entries have the shared shape.
        ci-pins = base.ciPins repository;
        dependabot = base.dependabot repository;

        check-names = base.checkNames {
          inherit pkgs;
          inherit (repository) product;
          checks = self.checks.${system};
        };

        workflows =
          check.script "workflows"
            {
              src = self;
              tools = [
                pkgs.actionlint
                pkgs.shellcheck
                pkgs.zizmor
              ];
            }
            ''
              actionlint -config-file .github/actionlint.yaml .github/workflows/*.yml
              zizmor --offline --no-progress --config .github/zizmor.yml .github
              shellcheck .github/scripts/*.sh
            '';
      };
    };
}
