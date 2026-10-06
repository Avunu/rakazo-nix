# What the running stack should look like, as JSON for rakazo-check: which
# image each container runs, and for every image its reference, the digest
# the lock pins and the layer fingerprints (the config's rootfs diff_ids) of
# the tarball that `docker load` gets. Docker reports the same layers for a
# loaded image whichever image store it uses, so they identify the bytes.
{
  runCommand,
  gnutar,
  jq,
}:
{
  # service -> image key, from the service manifest
  containers,
  # image key -> tarball
  images,
  # the image lock's `images`
  lock,
}:
runCommand "rakazo-expected-images.json"
  {
    nativeBuildInputs = [
      gnutar
      jq
    ];
    containers = builtins.toJSON containers;
    lockJson = builtins.toJSON lock;
    passAsFile = [
      "containers"
      "lockJson"
    ];
  }
  ''
    echo '{}' >images.json
    ${builtins.concatStringsSep "\n" (
      builtins.attrValues (
        builtins.mapAttrs (key: tarball: ''
          config=$(tar -xOf ${tarball} manifest.json | jq -r '.[0].Config')
          layers=$(tar -xOf ${tarball} "$config" | jq -c '.rootfs.diff_ids')
          jq --arg k ${key} --argjson layers "$layers" --slurpfile lock "$lockJsonPath" \
            '.[$k] = {ref: ($lock[0][$k].name + ":" + $lock[0][$k].tag), digest: $lock[0][$k].digest, layers: $layers}' \
            images.json >images.next
          mv images.next images.json
        '') images
      )
    )}
    jq -n --slurpfile c "$containersPath" --slurpfile i images.json \
      '{containers: $c[0], images: $i[0]}' >$out
  ''
