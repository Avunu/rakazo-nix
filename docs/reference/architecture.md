---
title: Architecture
description: The systemd units rakazo-nix runs, how secrets reach them, how bot computers are kept off the host's network, and what pins the upstream source.
order: 3
tags: [reference, architecture, security]
updated: 2026-12-25
---

## The units

`rakazo.target` starts and stops the stack. Everything listens on loopback only.

| Unit | When | What it does |
| --- | --- | --- |
| `postgresql.service` | boot | PostgreSQL 18 on 127.0.0.1 and ::1, with database `rakazo` and owner role `rakazo`, which has no password. |
| `rakazo-secrets-valid` | each stack start | Runs `rakazo-secrets validate` on the secrets file. Changes nothing. |
| `rakazo-migrate` | each stack start | Takes a verified snapshot, applies migrations as the owner (user `rakazo-migrate`, over the socket) and creates or updates the `rakazo_app` login. The API and worker require it. |
| `rakazo-api` | after the migration | The API, on `API_PORT` (3100, in `settings`). |
| `rakazo-worker` | after the migration | The background worker. |
| `rakazo-web` | after the API | The web UI, on `webPort` (5173), as user `rakazo-web`. It proxies to the API. |
| `rakazo-worker-health`, `rakazo-worker-restart` | timer, every minute | Run upstream's worker health check; three failures in a row restart the worker. |
| `rakazo-incus-setup` | Incus computers | Makes the restricted project, the network ACL and the client certificate before the API and worker start. |
| `rakazo-supervisor` | Docker computers | Starts bot computers as Docker containers, on 127.0.0.1:7091. |
| `rakazo-computer-image` | Docker computers | Loads the pinned bot computer image from the store into Docker, also after a prune. |
| `rakazo-computer-firewall` | with `computer.network.isolate` | Loads the nftables table that keeps bot computers off this host and private networks. |
| `rakazo-tcp-mitigation` | with `hostTcpMitigation` | Drops inbound IPv4 TCP packets that carry IP options (CVE-2026-98432). |
| `rakazo-backup` | daily timer | Backs up the database and app data. |

Two helpers run inside units: `rakazo-env` passes each service only the secrets it reads, and `rakazo-wait-http` waits for a service's health URL.

## Secrets

`lib/manifest.nix` lists the variables each service reads. `rakazo-env` passes a unit only those names from the secrets file, and a name that no service lists reaches no unit. So the worker never sees `BETTER_AUTH_SECRET`, and no unit holds an owner password: the owner role logs in only over the socket, as `rakazo-migrate`. The database URL is built on the host from `POSTGRES_APP_PASSWORD`. The file itself must be root-owned and unreadable to others; if it is not, or a secret is missing or inconsistent, the units that need it do not start.

## App data

Bot homes, uploaded files and sessions live in `<stateDir>/appdata`, owned by the `rakazo` user with mode 0700. Each Docker bot computer sees only its own `homes/<bot>`. Recent builds' hashed web assets are kept in `<stateDir>/webassets`, so open tabs keep working after a deploy.

## Bot network isolation

Bots run a real browser and decide what to open, so a page or message could talk one into reaching for other things on your network. With `computer.network.isolate`, Docker gives every bot network a range from `computer.network.pool`, and `rakazo-computer-firewall` drops new connections from that range to the host and to every private range, tailnets and link-local included. DNS on port 53 stays allowed.

Bot screens are the exception: the supervisor publishes them on 127.0.0.1, because the web server is a host process and cannot join the Docker networks. Any process on the host can reach those ports.

For Incus computers, see [Computers](../production/computers.md).

## The pin

`flake.nix`, `flake.lock` and `image-lock.json` name one upstream commit; the module refuses to build if they disagree. The server is built from that commit's pnpm lock, with the patches in `patches/` applied and [the harness](#the-harness) around it, and PostgreSQL comes from nixpkgs. The bot computer image is the only image fetched, by digest, when the system is built, so a failed download never touches the running stack. Only [`rakazo-update`](operations.md#upgrade) moves the pin.

`lib/manifest.nix` also records the environment each upstream service reads, taken from upstream's Compose file. Variables that are only passed through when set are listed in `pins/compose-passthrough.json`, which `rakazo-update` writes. A check fails when upstream's file says something else, so a changed variable or service is noticed before it ships.

The Compose-only settings `EMAIL_COPY_DIR`, `INGRESS_UPSTREAM_URL`, `RAKAZO_LOOPBACK_HOST` and `RAKAZO_UPDATER_URL` are not set. Upstream blocks its personal local CLI model providers only inside containers, so they are not blocked on a native install.

## The harness

Where upstream has a seam, this repository uses its own code around Rakazo instead of a patch on it. `harness/` holds the entry points of the API and worker: each imports upstream's own, after putting a provider of ours in upstream's table of computer providers. They are bundled with upstream's build script, in place of upstream's bundles, so the units run them by the same names.

| Need | How |
| --- | --- |
| `INCUS_SANDBOX_HOME_MOUNT` (`true`): mount the server's copy of a bot's home | `NixIncusSandbox` (`harness/incus.ts`), a subclass of upstream's Incus provider that changes the one request creating an instance |
| `INCUS_SANDBOX_COMPUTER_IMAGE` (`incus-image://<alias>`): start from an image on the Incus server | the same |
| Migrate from the read-only Nix store | `rakazo-migrate.service` runs upstream's own command with `RAKAZO_DB_PACKAGE_DIR` naming a temporary copy with writable migrations |

The harness still uses upstream's modules by path and two private members of its provider. A change there does not conflict, as a patch would, so three things look for it:

- The server build type-checks the harness against upstream's source, and fails.
- `patches-vitest` runs the harness's tests, and upstream's own Incus tests with our provider in place of upstream's. One fails when upstream's provider reads a setting the harness does not pass on.
- At run time, a computer made by a request the harness did not see is deleted and its start fails, so no bot works in a home that is not mounted.

`harness-incus-vm` and the `incus-*` checks run it against a real Incus, and `server-upgrade` migrates a real database.
