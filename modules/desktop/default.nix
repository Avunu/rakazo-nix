# nixosModules.desktop: apps and connectors on a user's own machine. Every other .nix file
# in this directory is a fragment of it.
{ lib, ... }:
{
  imports = [ ../common.nix ] ++ lib.attrValues (import ../../lib/entries.nix lib ./.);
}
