# A tiny Docker image that stands in for one of the multi-GB locked images,
# so VM tests can override `services.rakazo-nix.images.*` without pulling the
# real ones: `nix flake check` must never fetch the real images.
{
  dockerTools,
  busybox,
}:
dockerTools.buildImage {
  name = "rakazo-standin";
  tag = "latest";
  copyToRoot = busybox;
  config.Cmd = [ "sh" ];
}
