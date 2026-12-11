# Helpers for the dev shell (modules/devenv.nix).
{
  # The workspace holding `pwd`: the nearest directory with a flake.nix that is not itself an
  # upstream checkout. devenv's own default is $PWD, so entering the shell from rakazo/
  # (`nix develop ..`) would put .devenv/ and the database inside the upstream tree.
  findRoot =
    pwd:
    let
      isWorkspace =
        dir: builtins.pathExists "${dir}/flake.nix" && !(builtins.pathExists "${dir}/pnpm-workspace.yaml");
      go =
        dir:
        if isWorkspace dir then
          dir
        else if dir == "/" then
          pwd
        else
          go (builtins.dirOf dir);
    in
    if pwd == "" then "" else go pwd;
}
