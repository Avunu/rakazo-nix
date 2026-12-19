# `nix fmt`: the given files, or every Nix file in the repository, with nixfmt-rs (what
# checks.nix-lint enforces). autofix.yml runs it on pull requests.
_: {
  perSystem =
    { pkgs, ... }:
    {
      formatter = pkgs.writeShellApplication {
        name = "rakazo-nix-fmt";
        runtimeInputs = [
          pkgs.git
          pkgs.nixfmt-rs
        ];
        text = ''
          if [ "$#" -gt 0 ]; then
            exec nixfmt "$@"
          fi
          cd "$(git rev-parse --show-toplevel)"
          git ls-files -z --cached --others --exclude-standard -- '*.nix' |
            xargs -0 --no-run-if-empty nixfmt
        '';
      };
    };
}
