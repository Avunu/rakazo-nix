# Rakazo and its Incus in a systemd-nspawn container without a user namespace
# (support/incus-nspawn.nix).
{
  lib,
  pkgs,
  testers,
  nixosModules,
  imageLock,
  server,
}:
import ./support/incus-nspawn.nix {
  inherit
    lib
    pkgs
    testers
    nixosModules
    imageLock
    server
    ;
}
