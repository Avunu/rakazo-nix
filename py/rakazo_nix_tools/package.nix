# `rakazo-nix`: the python package beside this file, on python-devops-nix's
# standards-core, with the programs it runs on its PATH. Its tests are the check phase.
{
  pkgs,
  base, # python-devops-nix's lib
  coreRev ? null,
}:
let
  inherit (pkgs) lib;
  python = pkgs.python3;
  standardsCore = base.standards.package {
    inherit pkgs python;
    rev = coreRev;
  };
  package = python.pkgs.buildPythonPackage {
    pname = "rakazo-nix-tools";
    inherit ((lib.importTOML ./pyproject.toml).project) version;
    pyproject = true;
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./pyproject.toml
        ./README.md
        (lib.fileset.fileFilter (f: f.hasExt "py") ./.)
      ];
    };
    build-system = [ python.pkgs.flit-core ];
    dependencies = [ standardsCore ];
    nativeCheckInputs = [
      python.pkgs.pytestCheckHook
      pkgs.committed
      pkgs.git
    ];
    # The tests judge messages by the repository's own committed.toml.
    preCheck = ''
      export RAKAZO_NIX_COMMITTED_TOML=${../../committed.toml}
      export HOME=$TMPDIR
      export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
    '';
    pythonImportsCheck = [ "rakazo_nix_tools.cli" ];
  };
  env = python.withPackages (_: [ package ]);
in
pkgs.writeShellApplication {
  name = "rakazo-nix";
  runtimeInputs = [
    pkgs.committed
    pkgs.gh
    pkgs.git
  ];
  text = ''
    exec ${env}/bin/python3 -I -m rakazo_nix_tools "$@"
  '';
  passthru = { inherit package; };
  meta = {
    description = "rakazo-nix's repository tools: the commit and pull request policy";
    license = lib.licenses.mit;
  };
}
