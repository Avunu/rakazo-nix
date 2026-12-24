# Status

Rakazo runs as native systemd services on the host. The server is built from the upstream commit
pinned in `flake.nix` (the release in `image-lock.json`). Docker runs only the bot
computers.

## Done

- Native module: PostgreSQL 18 with a passwordless owner, the secrets check, the migration unit (a
  verified snapshot first, rolled back on failure), the API, worker, web UI and supervisor, users
  `rakazo`, `rakazo-web` and `rakazo-migrate`, hardened units, a worker health timer, signups off with
  a first-account link, `publicUrl` and a Cloudflare tunnel, and `rakazo.target` (`modules/nixos.nix`,
  `modules/server/`). Tested by `native-stack` and `server-upgrade`.
- The server is built from the pinned pnpm lock (`pkgs/server/default.nix`).
- The bot computer image is pinned by digest in `image-lock.json` and loaded by `rakazo-computer-image`.
- `rakazo-check` checks Docker, the secrets file, the units (and the worker health timer and Incus
  setup), health, the computer image, backups and Beeper.
- `rakazo-secrets validate` runs before the units that read the secrets file. `generate` fills in
  missing secrets.
- Daily backup: a custom-format database dump and an app data archive, with checksums.
- Bot screens are published on loopback (`SANDBOX_SCREEN_NETWORK=published`), a deliberate change
  from upstream's isolated mode.
- Host TCP mitigation for CVE-2026-98432 (`hostTcpMitigation`).
- The server closure is 1.0 GiB, down from 2.7 GiB. The production install starts from an empty
  `node_modules`, the tarball store paths pnpm records are dropped, and declaration files,
  dependency source maps, the browser bundle's maps, `docs/` and `examples/` are removed. The
  server bundles keep their source maps for `--enable-source-maps`.
- Checks in `tests/`: `eval`, `rakazo-check`, `rakazo-secrets`, `rakazo-update`, `upstream-update`,
  `compose-drift` with `compose-drift-detects`, the bridge and meeting tests, and the VM tests
  `computer-isolation` and `native-stack`. `native-stack` boots the whole stack, runs
  `rakazo-check` against live systemd, and fails on any asset-archive write error.
- Repository tooling, as the sibling projects have it: checks `nix-lint`, `shared-config`,
  `ci-pins`, `dependabot`, `check-names`, `workflows` and `options-doc`; `nix fmt`, a dev shell and
  prek hooks; the `check`, `pr-policy`, `autofix`, `docs`, `dependabot-auto-merge`,
  `upstream-update` and `release` workflows; release-please from `1.0.0`; Dependabot without the
  upstream input; `rakazo-nix policy` on nix-devops's standards-core.
- Bot computers on Incus (`modules/incus.nix`: restricted project, ACL, home mount), tested through the
  API with `incus-computers` and `incus-nspawn`; the `.real` variants use the published image and are
  not checks. `incus-computers.real` passed on 2026-12-16 with the image `image-lock.json` pins: the
  computer got an address by DHCP, became ready, and its screen answered through the API.
- Bot computers with Nix (`computers.nix.enable`, `pkgs/computer-image.nix`), tested by
  `incus-computers` on the stand-in image, and on the published one by `incus-computers.realNix`.
- Carried backport of upstream #8725 (`patches/0003-incus-exec-end-frame.patch`): with Incus newer
  than 7.0.2, no Incus computer started without it.
- Carried patches: `MCP_PRIVATE_HOSTS` and the Incus home mount (`patches/`), each with unit, VM and
  upstream-suite tests (`patches-*`). `connectors.privateHosts` sets the first.
- Desktop: the desktop app and command-line client (`pins/desktop.json`), and the Beeper connector
  published on a tailnet by `connectors.beeper.tailscale`.
- A development workspace: `templates/workspace` and `flakeModules.default` (Node, pnpm, PostgreSQL 18).
- Documentation in `docs/`.

## Not done or not verified

1. **Restore on the native module.** Not rehearsed. Table owners after `pg_restore --no-owner` are
   not checked.
2. **Bot computers on a real Docker host.** The VM tests use a stand-in image.
3. **Published screens.** Any process on the host can reach a bot screen port. Upstream's isolated
   mode is the default, and it needs a web server that can join the bot networks.
4. **Personal CLI model providers.** Upstream blocks them only inside containers, so they are not
   blocked on this native install.
5. **Upstream drift.** The manifest matches the pinned release. A pin move that needs manifest
   changes is refused, and the drift check lists them.
6. **Known code problems, not fixed here:**
   - `rakazo.target` has no `After=` on its services, so it can report active before they are healthy.
   - The `rakazo-check` image check looks the image up by name only. It does not compare digests.
7. **Upstream runtime dependencies that the server does not load.** `vite` and `rolldown` (45 MiB,
   declared by `apps/web`) and `typescript` (25 MiB, a peer of `viem`) stay installed because upstream
   declares them as dependencies. Moving `vite` to devDependencies upstream would drop them here too.
   `@prisma/studio-core` (43 MiB) comes with the `prisma` CLI that migrations use.
8. **Meeting transcription.** The Whisper model is not pinned to a revision (`pkgs/meeting-transcribe.*`).
9. **Kernel fix.** Once the host runs a kernel with the CVE fix, the TCP mitigation can go. That
   depends on nixpkgs.
10. **CI has not run on GitHub.** The workflows pass actionlint and zizmor, and the upstream update
    script is tested with a fake `gh`. Runners, the App secrets, rulesets and the entry in the
    documentation site's registry are not set up (docs/reference/releases.md).
11. **Upgrading PostgreSQL 16.** PostgreSQL 18 uses a new data directory, so a host that moves from 16
    needs a dump and restore (docs/production/server.md).
12. **Not run for real.** A Cloudflare tunnel, a real tailnet, Wayland and deep links in the desktop
    app, the worker's idle-sleep job on Incus, and a node reboot or ZFS quota under the Incus home
    mount. `ty` still reports findings in the Beeper bridge.

## Decisions for a person

- Screen mode: `published` (current, on loopback) or `isolated` (upstream's default, which needs
  the web server to join the bot networks).
- Whether personal CLI model providers should stay available on native installs (item 4).
- Whether to pin the Whisper model revision now.
- When to make the repository public.
- Incus home mounts map every computer's uid 1000 onto the host's `rakazo` user, which runs the
  API, so `security.idmap.isolated` does not cover the bot's main uid. A dedicated uid for the
  homes (group or ACL access for the API), or idmapped mounts, would change that design.
- With `computers.incus.storage.driver = "zfs"` in a user namespace (`incus-userns`), each computer
  has a disk limit. It has not run on a real host, nor with the published image.
- No disk quota on the homes directory or the `dir` pool: a bot can fill the filesystem that holds
  PostgreSQL. Options: an assertion, a size-limited mount, or XFS project quotas.
- A network-level ACL on the bridge would keep a client holding the provider certificate from
  creating an instance with its own NIC and no ACL. It contradicts the incus-computers scenario,
  which unsets the ACL on the profile to prove the ACL is what blocks traffic.
- Dependabot can move `nix-devops` in `flake.lock` and in the pinned action SHAs separately.
  The siblings ignore both and move them together with a `bump-base` tool and a pins check.
- Whether pull requests from forks run the VM checks on a hosted runner (no KVM, 14 GB), and a
  `timeout-minutes` for the `flake` and `lint` jobs.
- The `CVE-2026-98432` identifier comes from the earlier module; confirm it before publishing.
- The history carries `Claude-Session` trailers and one commit that names the old workspace
  directory; squash the branch when merging if either should not be public.
- Register the project in site-docs `projects.json` (sorted by `path`) before the first
  pull request that touches `docs/`.
