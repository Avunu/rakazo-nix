# Carried patches

Changes to upstream Rakazo that this flake needs and upstream does not have yet. Every
`*.patch` file here is applied to the pinned upstream source when the server is built, in
name order, so number them: `0001-short-name.patch`. A number is not used again.

- Make a patch against the pinned commit with `git format-patch`, so it applies with `-p1`.
  The commit message is the patch header: write it as the pull request description to
  upstream, and name any environment variable it adds.
- A patch must not change `pnpm-lock.yaml` or a `package.json`'s dependencies: the
  dependencies are fetched from upstream's own lock, before any patch.
- A patch may only touch what the server build keeps: the projects the api, worker, web
  and supervisor run (`pkgs/server/default.nix`).
- Patches change the server only. The bot computer takes its scripts from the unpatched source.
- Patches carry their tests, in upstream's style. `checks.x86_64-linux.patches-apply` says
  quickly whether they still apply after the pin moves, and `patches-vitest` runs upstream's
  tests for the projects they touch before and after. Offer each one upstream and delete it
  here once it is in a release.

| Patch | Variable | Set by |
| --- | --- | --- |
| `0001-mcp-private-hosts.patch` | `MCP_PRIVATE_HOSTS` (comma-separated hostnames) | `services.rakazo.server.connectors.privateHosts` (`modules/server/connectors.nix`) |
| `0002-incus-home-mount.patch` | `INCUS_SANDBOX_HOME_MOUNT` (`true`) | `modules/incus.nix`, in `settings` (API and worker) |
| `0004-incus-server-image.patch` | `INCUS_SANDBOX_COMPUTER_IMAGE` (`incus-image://<alias>`) | `modules/incus.nix`: the NixOS computer, imported from the store |
| `0005-migrate-read-only-install.patch` | none | Upgrades from the Nix store: without it, migrations that run in batches are applied and then rolled back with `EACCES` |

See `docs/production/connectors.md`.
