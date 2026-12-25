---
title: Developing Rakazo in a workspace
description: Keep an upstream checkout and its Nix files in one workspace.
nav_title: Workspace
order: 21
tags: [development, workspace]
updated: 2026-12-24
---

The workspace is a small git repository that holds the Nix files. The upstream checkout sits
inside it, ignored, so upstream's tree gets no files from us: no `.envrc`, no `.env`, no data
directory, no git hooks.

```sh
nix flake new --template github:Avunu/rakazo-nix#workspace rakazo-workspace
cd rakazo-workspace
git init && git add . && git commit -m "chore: start the workspace"
git clone https://github.com/elie222/rakazo rakazo
direnv allow          # or: nix develop . --impure
devenv up
```

`devenv up` starts PostgreSQL and the `dev` process, which runs `pnpm install --frozen-lockfile`
and then upstream's own `pnpm dev` in `rakazo/`. That script picks free ports, migrates the
database and starts the API, worker, web app and sandbox supervisor; it prints the web address.

## What the shell provides

| Piece | Detail |
| --- | --- |
| Node 24, pnpm | The pnpm is the version upstream's `packageManager` names (a check compares them). pnpm does not switch versions on its own |
| PostgreSQL 18 | `services.postgres`, on `127.0.0.1:5433`, data in `.devenv/state/postgres`. Change the port with `services.postgres.port` |
| Roles | `rakazo` owns the `rakazo` database (can create databases and roles, not a superuser). `pnpm db:migrate` creates the runtime login `rakazo_app` |
| `DATABASE_URL`, `DATABASE_MIGRATION_URL` | Runtime and owner URLs. Both are set in the environment, so upstream's `.env` is not needed; a value in the environment wins over `.env` |
| `DATA_DIR` | `.devenv/state/rakazo-data`, not `rakazo/data` |
| Prisma | The schema engine from nixpkgs (`PRISMA_SCHEMA_ENGINE_BINARY`) |
| Playwright | Browsers from nixpkgs. A check warns when upstream's lock names another Playwright version than nixpkgs carries, and upstream's browser tests then do not find their browsers |
| Electron | nixpkgs' `electron`, through `ELECTRON_OVERRIDE_DIST_PATH`. Its major version can trail upstream's |
| `rk-stop` | Stops everything `devenv up` started. The process-compose screen stays open; quit it with F10 |
| `rk-test-db [command]` | Creates a throwaway database, runs the command with `CI_POSTGRES_URL`, `DATABASE_URL`, `DATABASE_MIGRATION_URL` and `REALTIME_DATABASE_URL` pointing at it, then drops it and the per-file copies upstream's runner makes. Default command: `pnpm test:integration`. Needs `devenv up` running |

`pnpm dev` runs with `NODE_ENV=development` unless you set it, which is what lets upstream use
its development secrets without a `.env`.

## Another branch

```sh
git -C rakazo worktree add ../worktrees/my-branch my-branch
RAKAZO_CHECKOUT=worktrees/my-branch devenv up
```

`/worktrees/` is ignored like `/rakazo/`. Upstream's `pnpm dev` gives a branch that adds
migrations a database of its own, on the same server. Or set `rakazo.checkout` in your
flake.

## Notes

- **NixOS and prebuilt tools.** Upstream's npm packages carry prebuilt binaries. Most run as
  they are (`turbo`, `esbuild`, Rolldown, Playwright's browsers from the shell), but Biome and
  `tsrs` (`pnpm lint`, `pnpm check`) need a dynamic loader: set `programs.nix-ld.enable = true`.
- **Disk.** The integration suite copies the database once per test file. Allow some gigabytes
  of free space in `.devenv/state/postgres` while it runs.
- **Pure evaluation.** devenv needs the workspace path, hence `--impure`. The workspace is
  found from `$PWD` by walking up to the nearest `flake.nix`, so entering the shell from
  `rakazo/` (`nix develop ..`) still keeps `.devenv/` out of the upstream tree.
- **Authentication.** PostgreSQL accepts local connections without a password (devenv's
  default). It listens on loopback only.
