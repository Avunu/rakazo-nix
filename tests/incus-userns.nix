# Rakazo and its Incus in a systemd-nspawn container with a user namespace and a ZFS dataset of
# its own, and the attempts to get out of it (support/incus-nspawn.nix).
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
  userns = true;
}
