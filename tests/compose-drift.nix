# Upstream's Compose file at the pinned commit against the manifest; a failure prints the
# to-do list for an upgrade. rakazo-update builds this check by name.
{
  runCommand,
  callPackage,
  compose-drift,
}:
let
  inherit (callPackage ./support/compose.nix { })
    composeFile
    manifestJson
    lockFile
    rev
    ;
in
runCommand "compose-drift" { } ''
  ${compose-drift}/bin/compose-drift ${composeFile} ${manifestJson} ${lockFile} ${rev}
  touch $out
''
