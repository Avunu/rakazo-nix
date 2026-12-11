# Carried patches

Changes to upstream Rakazo that this flake needs and upstream does not have yet. Every
`*.patch` file here is applied to the pinned upstream source when the server is built, in
name order, so number them: `0001-short-name.patch`.

- Make a patch against the pinned commit with `git format-patch`, so it applies with `-p1`.
- A patch must not change `pnpm-lock.yaml` or a `package.json`'s dependencies: the
  dependencies are fetched from upstream's own lock, before any patch.
- A patch may only touch what the server build keeps: the projects the api, worker, web
  and supervisor run (`pkgs/server/default.nix`).
- Patches change the server only. The bot computer image is upstream's.
- `checks.x86_64-linux.patches-apply` says quickly whether they still apply after the pin
  moves. Offer each one upstream and delete it here once it is in a release.
