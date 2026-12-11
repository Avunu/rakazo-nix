# The drift check's engine: diffs upstream's Compose file against the service
# manifest. A build step only; evaluating the module never needs it.
{
  lib,
  writers,
  python3Packages,
}:
(writers.writePython3Bin "compose-drift" {
  libraries = [ python3Packages.pyyaml ];
  doCheck = false;
} (builtins.readFile ./compose-drift.py)).overrideAttrs
  (old: {
    meta = (old.meta or { }) // {
      license = lib.licenses.mit;
    };
  })
