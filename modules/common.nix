# Options the server and the client module share. Either one imports this, so a host may
# take one or both.
{ lib, ... }:
{
  key = "rakazo-nix#common";

  options.services.rakazo.internal.hostCheck.args = lib.mkOption {
    type = lib.types.submodule {
      options = {
        beeperBridgeUrl = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "The Beeper bridge on loopback. Empty when the bridge is off, and the check is skipped.";
        };
        beeperBridgeKeyFile = lib.mkOption {
          type = lib.types.str;
          default = "";
          description = "The bridge's key file. Empty when the bridge has no key.";
        };
        beeperTokenFile = lib.mkOption {
          type = lib.types.str;
          default = "/var/lib/rakazo/beeper-token";
          description = "The Beeper token file the check reads.";
        };
        beeperUrl = lib.mkOption {
          type = lib.types.str;
          default = "http://127.0.0.1:23373";
          description = "The Beeper Desktop API on this machine.";
        };
        beeperDesktopService = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Whether the client module runs Beeper Desktop as a user service, which changes the advice for starting it.";
        };
        beeperDesktopUser = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
          description = "The user whose session runs that service.";
        };
      };
    };
    default = { };
    internal = true;
    description = ''
      Extra arguments for the server module's `rakazo-check` (pkgs/rakazo-check.nix), so a
      module on the same host can have its parts checked too.
    '';
  };
}
