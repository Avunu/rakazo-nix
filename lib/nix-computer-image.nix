# The published bot computer image with Nix, by digest, from an image lock; or null while there
# is none on the computer image the lock pins. `computer-image-publish` writes the entry, whose
# `base` is the digest of the upstream image it was built on: image and server must come from
# one release, and `rakazo-update` alone moves the upstream image.
lock:
let
  image = lock.images.computer-nix or null;
in
if image != null && image.base == lock.images.computer.digest then
  "${image.name}@${image.digest}"
else
  null
