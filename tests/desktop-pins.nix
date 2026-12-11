# pins/desktop.json follows the upstream pin. The release it names is the image lock's (a
# plain commit has none, and keeps the last release's app), and the CLI's version is the
# one in the pinned source.
{
  lib,
  writeText,
  upstream,
  imageLock,
}:
let
  pins = lib.importJSON ../pins/desktop.json;
  cli = lib.importJSON "${upstream}/apps/cli/package.json";
in
assert lib.assertMsg (!(imageLock ? version) || pins.version == imageLock.version) ''
  pins/desktop.json is at ${pins.version}, image-lock.json at ${imageLock.version or "?"}.
  Run update-hooks/desktop (rakazo-update does).
'';
assert lib.assertMsg (!(imageLock ? version) || pins.cli.version == cli.version) ''
  pins/desktop.json has CLI ${pins.cli.version}, the pinned source ${cli.version}.
  Run update-hooks/desktop (rakazo-update does).
'';
writeText "rakazo-desktop-pins" "${pins.version} ${pins.cli.version}"
