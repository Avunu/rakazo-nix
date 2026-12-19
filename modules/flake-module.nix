# flakeModules.default: the development environment for working on upstream Rakazo.
# A consumer builds its flake with rakazo-nix.lib.mkFlake, which supplies `inputs.devenv`.
{ inputs, ... }:
{
  imports = [ inputs.devenv.flakeModule ];

  perSystem = _: {
    devenv.shells.default.imports = [ ./devenv.nix ];
  };
}
