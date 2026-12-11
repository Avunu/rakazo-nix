# nixosModules.desktop: apps and connectors on a user's own machine. Every other .nix file
# in this directory is a fragment of it.
{ lib, ... }:
{
  imports = lib.attrValues (import ../../lib/entries.nix lib ./.);
}
