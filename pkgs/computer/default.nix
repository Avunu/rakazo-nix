# The bot computer: a NixOS system (module.nix) as an Incus image, split as Incus imports it.
#
#   metadata.tar.xz   what Incus needs to know of it
#   rootfs.squashfs   the system
#
# The module (modules/incus.nix) imports it into Incus under `alias`, which names its content.
# `.withModules [ ... ]` is the same computer with more NixOS configuration.
{
  lib,
  pkgs,
  linkFarm,
  callPackage,
  nixosCommon,
  extraModules ? [ ],
}:
let
  files = callPackage ./files.nix { };
  system = pkgs.nixos {
    imports = [ (import ./module.nix { inherit files nixosCommon; }) ] ++ extraModules;
  };
  inherit (system) config;
  image = linkFarm "rakazo-computer" {
    "metadata.tar.xz" = config.system.build.metadata + "/tarball/${config.image.baseName}.tar.xz";
    "rootfs.squashfs" =
      config.system.build.squashfs + "/nixos-lxc-image-${pkgs.stdenv.hostPlatform.system}.squashfs";
  };
in
image.overrideAttrs (old: {
  passthru = old.passthru or { } // {
    inherit files config;
    inherit (config.system.build) toplevel;
    inherit (config.rakazo.computer) environment;
    alias = "nixos-${
      lib.substring 0 12 (baseNameOf (builtins.unsafeDiscardStringContext image.outPath))
    }";
    withModules =
      modules:
      callPackage ./. {
        inherit nixosCommon;
        extraModules = extraModules ++ modules;
      };
  };
  meta = {
    description = "Rakazo's bot computer as a NixOS image for Incus";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
  };
})
