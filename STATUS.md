# Status

Rakazo runs as native systemd services on the host. The server is built from the upstream commit
pinned in `flake.nix` (the release in `image-lock.json`). Docker runs only the bot
computers.

## Done

- Native module: PostgreSQL 16, the secrets check, the owner password step, the migration unit, the
  API, worker, web UI and supervisor, and `rakazo.target` (`modules/nixos.nix`,
  `modules/server/docker.nix`).
- The server is built from the pinned pnpm lock (`pkgs/server/default.nix`).
- The bot computer image is pinned by digest in `image-lock.json` and loaded by `rakazo-computer-image`.
- `rakazo-check` checks Docker, the secrets file, the units, health, the computer image, backups and
  Beeper.
- `rakazo-secrets validate` runs before the units that read the secrets file. `generate` fills in
  missing secrets and writes the database URLs for `127.0.0.1:5432`.
- Daily backup: a custom-format database dump and an app data archive, with checksums.
- Bot screens are published on loopback (`SANDBOX_SCREEN_NETWORK=published`), a deliberate change
  from upstream's isolated mode.
- Host TCP mitigation for CVE-2026-98432 (`hostTcpMitigation`).
- The server closure is 1.0 GiB, down from 2.7 GiB. The production install starts from an empty
  `node_modules`, the tarball store paths pnpm records are dropped, and declaration files,
  dependency source maps, the browser bundle's maps, `docs/` and `examples/` are removed. The
  server bundles keep their source maps for `--enable-source-maps`.
- Checks in `tests/`: `eval`, `rakazo-check`, `rakazo-secrets`, `rakazo-update`, `compose-drift`
  with `compose-drift-detects`, the bridge and meeting tests, and the VM tests `computer-isolation`
  and `native-stack`. `native-stack` boots the whole stack, runs `rakazo-check` against live systemd,
  and fails on any asset-archive write error.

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

## Decisions for a person

- Screen mode: `published` (current, on loopback) or `isolated` (upstream's default, which needs
  the web server to join the bot networks).
- Whether personal CLI model providers should stay available on native installs (item 4).
- Whether to pin the Whisper model revision now.
- Ownership and hosting of the public repo. The publish location is not decided.
