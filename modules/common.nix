# Options the server and the desktop module share. Either one imports this, so a host may
# take one or both.
{ lib, ... }:
{
  key = "rakazo-nix#common";

  options.services.rakazo-nix.hostCheck.args = lib.mkOption {
    type = lib.types.attrsOf lib.types.anything;
    default = { };
    internal = true;
    description = ''
      Extra arguments for the server module's `rakazo-check` (pkgs/rakazo-check.nix), so a
      module on the same host can have its parts checked too.
    '';
  };
}
