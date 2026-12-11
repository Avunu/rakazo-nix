# The carried patches apply to the pinned upstream source. Seconds, where the server build
# takes minutes.
{
  applyPatches,
  upstream,
  carriedPatches,
}:
applyPatches {
  name = "rakazo-patched-source";
  src = upstream;
  patches = carriedPatches;
}
