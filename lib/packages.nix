# The packages in pkgs/, for one package set. Each is called with callPackage in a scope
# that also holds the other packages and the pinned inputs, so a package names what it
# needs as an argument.
inputs: pkgs:
let
  inherit (pkgs) lib;
  found = import ./entries.nix lib ../pkgs;
  imageLock = lib.importJSON ../image-lock.json;
  scope = lib.makeScope pkgs.newScope (
    self:
    {
      inherit (inputs) pnpm2nix;
      nodeLib = inputs.nix-devops.lib.node;
      upstream = inputs.rakazo;
      nixosCommon = inputs.nixos-common.nixosModules.default;
      carriedPatches = import ./patches.nix lib;
      inherit imageLock;
      # The bot computer image, by the name the supervisor starts bots from.
      computerRef = "${imageLock.images.computer.name}:${imageLock.images.computer.tag}";
    }
    // lib.mapAttrs (_: path: self.callPackage path { }) found
  );
in
{
  inherit scope;
  packages = lib.getAttrs (lib.attrNames found) scope;
}
