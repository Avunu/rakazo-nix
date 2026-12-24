# computers.nix: Nix in every bot's computer. It only chooses the image that Incus starts them
# from (modules/incus.nix); the image is pkgs/computer-image.nix.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (import ../../lib/server.nix { inherit config lib pkgs; })
    cfg
    computerImage
    nixComputerImage
    ;
in
{
  options.services.rakazo.server.computers.nix.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Nix, direnv and devenv in every bot's computer, with flakes on and Avunu's public binary
      caches trusted. Computers then start from the image rakazo-nix publishes, which is the
      pinned computer image with these added, unless `computers.incus.image` names another.
      Needs `computers.provider = "incus"`. Raise `computer.memory` too: a dev shell needs more
      than the default (docs/production/computers.md).
    '';
  };

  config = lib.mkIf (cfg.enable && cfg.computers.nix.enable) {
    assertions = [
      {
        assertion = cfg.computers.provider == "incus";
        message = ''services.rakazo.server.computers.nix.enable needs computers.provider = "incus".'';
      }
      {
        assertion = cfg.computers.incus.image != "${computerImage.name}@${computerImage.digest}";
        message = ''
          services.rakazo.server.computers.nix.enable: this rakazo-nix names no published image
          with Nix for its Rakazo release (images.computer-nix in image-lock.json). Take a
          release that does, or set computers.incus.image to your own build of it.
        '';
      }
    ];
    services.rakazo.server.computers.incus.image = lib.mkIf (nixComputerImage != null) (
      lib.mkDefault nixComputerImage
    );
  };
}
