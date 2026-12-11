# Every <dir>/<name>.nix and <dir>/<name>/default.nix, as { <name> = path; }. The flake's
# packages, checks, module fragments, flake parts and templates are each found in one
# directory this way, so a new piece is a new file and no shared file is edited.
lib: dir:
lib.optionalAttrs (builtins.pathExists dir) (
  lib.mapAttrs' (name: _: lib.nameValuePair (lib.removeSuffix ".nix" name) (dir + "/${name}")) (
    lib.filterAttrs (
      name: type:
      if type == "directory" then
        builtins.pathExists (dir + "/${name}/default.nix")
      else
        lib.hasSuffix ".nix" name && name != "default.nix"
    ) (builtins.readDir dir)
  )
)
