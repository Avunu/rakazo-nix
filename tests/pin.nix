# flake.nix, flake.lock and image-lock.json name one upstream pin. A flake.nix URL that
# disagrees with the lock would be re-locked, silently undoing an update.
{
  lib,
  writeText,
  upstream,
  imageLock,
}:
let
  url = builtins.match ''.*url = "github:elie222/rakazo/([^"]*)";.*'' (
    builtins.readFile ../flake.nix
  );
  original = (lib.importJSON ../flake.lock).nodes.rakazo.original;
in
assert url != null;
assert lib.head url == (original.ref or original.rev);
assert upstream.rev == imageLock.rev;
writeText "rakazo-pin" (lib.head url)
