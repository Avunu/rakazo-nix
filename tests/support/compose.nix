# What both drift checks compare: upstream's Compose file at the pinned commit, and the
# service manifest as JSON.
{
  writeText,
  upstream,
  imageLock,
}:
{
  composeFile = "${upstream}/infra/compose/docker-compose.images.yml";
  # A plain build input: nothing at evaluation waits on it.
  manifestJson = writeText "rakazo-manifest.json" (
    builtins.toJSON (import ../../lib/manifest.nix { appTag = imageLock.images.app.tag; })
  );
  lockFile = ../../image-lock.json;
  inherit (upstream) rev;
}
