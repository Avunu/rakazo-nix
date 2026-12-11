# Upstream's desktop app and command-line client, on a user's own machine.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib) mkEnableOption mkOption types;
  cfg = config.services.rakazo-nix;
in
{
  options.services.rakazo-nix = {
    desktop = {
      enable = mkEnableOption ''
        the Rakazo desktop app (`rakazo-desktop`), upstream's AppImage with auto-update off.
        Sign it in to your Rakazo server from its first window
      '';
      package = mkOption {
        type = types.package;
        default = pkgs.callPackage ../../pkgs/rakazo-desktop.nix { };
        defaultText = lib.literalMD "the release pinned in `pins/desktop.json`";
        description = "The desktop app to install.";
      };
    };

    cli = {
      enable = mkEnableOption ''
        the Rakazo command-line client, `@rakazo/cli`. It is installed as `rakazo`, or as
        `rakazo-cli` when the server module is enabled on this host too, whose account
        tools are `rakazo`
      '';
      package = mkOption {
        type = types.package;
        default = pkgs.callPackage ../../pkgs/rakazo-cli.nix {
          binName = if cfg.enable or false then "rakazo-cli" else "rakazo";
        };
        defaultText = lib.literalMD "the version pinned in `pins/desktop.json`";
        description = "The command-line client to install.";
      };
    };
  };

  config.environment.systemPackages =
    lib.optional cfg.desktop.enable cfg.desktop.package
    ++ lib.optional cfg.cli.enable cfg.cli.package;
}
