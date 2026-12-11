# The carried patches: every patches/*.patch, applied to the upstream source in name order.
lib:
map (name: ../patches + "/${name}") (
  lib.sort lib.lessThan (
    lib.filter (lib.hasSuffix ".patch") (lib.attrNames (builtins.readDir ../patches))
  )
)
