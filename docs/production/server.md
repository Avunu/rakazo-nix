---
title: Running the server
description: "Run Rakazo as native systemd services on NixOS: units, users, secrets, migrations and upgrades."
nav_title: Server
order: 14
tags: [production, server]
updated: 2026-12-25
---

`nixosModules.server` runs Rakazo as native systemd services. This page covers what
is specific to a production host: how it is hardened, how upgrades and rollbacks work,
and how to make the first account.

The units run the Node the server was built with (`package.nodejs`), not the host's. Upstream raises its minimum for Node's security releases, so do not make rakazo-nix's `nixpkgs` follow an older one: the server then refuses to evaluate and names the version it needs.

## Users and database

| Unit | Runs as | Why |
| --- | --- | --- |
| `rakazo-api`, `rakazo-worker`, `rakazo-supervisor` | `rakazo` | Owns `DATA_DIR` (bot homes and files). |
| `rakazo-web` | `rakazo-web` | Serves the UI; sees no app data and no database. |
| `rakazo-migrate` | `rakazo-migrate` | The only user that may log in as the database owner. |

PostgreSQL is 18. NixOS keeps one data directory per major version, so a host that moves
from an older version starts with an empty cluster: dump and restore first ([steps](../reference/operations.md#from-postgresql-16-an-older-rakazo-nix-or-the-module-before-18)). Set
`services.postgresql.package` yourself to keep another version.

The owner role `rakazo` has no password. It logs in over the local socket, and only as the
OS user `rakazo-migrate` (`pg_ident` map `rakazo-owner`); `pg_hba.conf` rejects it from
everywhere else, including from the `rakazo` user the API runs as. The API and worker log in
as `rakazo_app`, which row-level security binds, with the password from the secrets file.
Only the rules for those two roles are added; the rest of `pg_hba.conf` stays NixOS's.

## Secrets and the public URL

`services.rakazo.server.secretsFile` is any root-owned file outside the store: agenix, sops-nix
or a file you manage. `rakazo-secrets generate <file>` fills in what is missing, and
`rakazo-secrets validate` runs before any unit reads it. It needs `POSTGRES_APP_PASSWORD`,
`BETTER_AUTH_SECRET`, `ENCRYPTION_KEY`, `SCREEN_PROXY_SECRET` and `SANDBOX_SUPERVISOR_TOKEN`.
`DATABASE_URL` is made on the host from the app password (a `units.*.credentials.DATABASE_URL`
overrides it); the owner has no URL secret.

`services.rakazo.server.publicUrl` (default `http://127.0.0.1:5173`) is the origin browsers use.
It sets `WEB_ORIGIN`, `BETTER_AUTH_URL` and `API_URL`, and the web server's accepted host.
The web server listens only on this host: a loopback port, or the socket of `webSocketPath`.

For a Cloudflare tunnel, `services.rakazo.server.cloudflare` runs NixOS's `services.cloudflared`
and sets `publicUrl`:

```nix
services.rakazo.server.cloudflare = {
  enable = true;
  tunnel = "00000000-0000-0000-0000-000000000000";
  credentialsFile = "/run/secrets/rakazo-tunnel.json";
  hostname = "rakazo.example.com";
};
```

To serve the web UI on a unix socket instead of a port, set `services.rakazo.server.webSocketPath`,
for example `/run/rakazo-web/web.sock`. systemd creates the socket as `rakazo-web.socket`, owned
by the `rakazo-web` user and group with mode 0660, and hands it to the web unit, which listens on
it through `rakazo-web-serve` (`pkgs/rakazo-web-serve.mjs`). Nothing binds the web port. With
`cloudflare` on, the tunnel connects to the socket and its connector joins the `rakazo-web` group.
The socket must be in its own directory, not directly in `/run` and not inside `stateDir`. Its
path must be under 108 bytes and use only letters, digits and `. _ / + -`. A missing directory is
created with the web user's ownership; an existing one keeps its own settings.

Without `cloudflare`, nothing reaches the socket except root and the `rakazo-web` group, so put a
reverse proxy in that group and set `publicUrl` yourself: its default still names the web port.

The socket keeps accepting while the web unit is down, so a request that arrives during a restart
waits for the new process instead of failing. A request already in progress when the unit stops is
cut. Stopping `rakazo-web` or `rakazo-api` alone does not keep the UI down: the next request starts
them again. To take the UI down, stop `rakazo-web.socket`, or `rakazo.target` for the whole stack.

## The first account

Signups are off (`signups.enable = false`). On a host with an https or loopback `publicUrl`,
the API also accepts a one-time first-account link:

```sh
sudo rakazo first-account-link        # prints a link valid for 15 minutes
echo 'a password of 16 or more characters' | sudo rakazo bootstrap-owner alice@example.com
sudo rakazo admin messaging status    # upstream's operator commands
```

The link closes for good once an account exists. These commands run upstream's CLIs in a
transient unit with the API's user, settings, secrets and sandbox, so they need `sudo`.
`bootstrap-owner` reads the password from stdin, so it is in no command line.

## Single sign-on

`services.rakazo.server.oidc` signs users in through an OpenID Connect provider, such as authentik,
Keycloak or Entra ID:

```nix
services.rakazo.server = {
  publicUrl = "https://rakazo.example.com";
  oidc = {
    issuer = "https://auth.example.com/application/o/rakazo/";
    clientId = "rakazo";
    clientSecretFile = "/run/secrets/rakazo-oidc";
    name = "Example"; # on the sign-in button
  };
};
```

- **At the provider,** register `https://rakazo.example.com/api/auth/callback/oidc` as the redirect
  URI. `issuer` must equal the one in the provider's discovery document, trailing slash included.
- **Who gets an account.** `oidc.only` is on by default: there are no passwords, `signups.enable`
  turns on, and whoever the provider admits gets an account at the first sign-in. So limit who may use
  the application at the provider. To stop new accounts, set `signups.enable = false`: accounts that
  exist keep signing in.
- **Unverified emails.** Some providers, authentik among them, send `email_verified: false` for
  everyone by default. Sign-in works, but upstream then refuses those users under a
  `signups.allowlist`, and does not count them as server admins (`RAKAZO_ADMIN_EMAILS`).
- **Existing password accounts.** Sign-in never joins an account by its email address. With
  `oidc.only = false`, a user signs in with the password and links the provider in the account
  settings, which needs a verified email. So choose single sign-on before the first account is made,
  or link the accounts before you turn passwords off.

## Upgrades

Each new build runs `rakazo-migrate` before the API and worker start. Both `Requires=` it,
so they are stopped first and stay down if it fails. The migration unit:

1. skips itself when this build has already migrated this database (a stamp kept inside the
   database), so a reboot takes no snapshot;
2. takes a `pg_dump` snapshot into `<stateDir>/premigrate` (0700, files 0600) and verifies it;
   without a verified snapshot it stops before changing anything;
3. runs upstream's migrations and creates or updates the `rakazo_app` login;
4. on failure, restores the snapshot into a new database, swaps it in for the failed one,
   and fails the unit. The API and worker do not start. Fix the cause or switch back to the
   previous generation, which migrates again;
5. on success, keeps the newest `migrate.snapshotRetention` snapshots (3).

`migrate.snapshot`, `migrate.rollbackOnFailure` and `migrate.enable` turn the steps off;
with `migrate.enable = false` the API and worker no longer wait for the migration (they still wait for the secrets check): run `systemctl start rakazo-migrate` yourself, which is the same flow.

The snapshot holds the database only. App data is append-mostly and is not rolled back.
Upstream's migrations are one-way, so an older build cannot run against a newer schema
without restoring a snapshot. The files are ordinary `pg_restore` archives.

## Stopping

The worker stops on `SIGTERM` and lets running jobs end, for up to 600 s
(`TimeoutStopSec`); upstream can drain for 45 minutes, so a longer job is handed back as if
the worker had crashed. The API stops on `SIGUSR2`, which lets running chat turns end.
`RUN_DRAIN_ENABLED` is on for the worker.

## Worker health

The package carries upstream's `health-check.js`. The worker's start waits for it, and a
timer runs it every minute beside the worker (it reads the heartbeat in the worker's private
`/tmp`). Three failures in a row restart the worker, as Compose's health check counts them.

## Hardening

Every unit the module defines uses nix-devops's `lib.nixos.hardening`: read-only
file system but for its own paths, no capabilities, a syscall filter, private `/tmp` and
devices, and the rest of its baseline. Node units use the `jit` profile and may open netlink
sockets (`os.networkInterfaces`). Each value is a `mkDefault`, so
`systemd.services.<unit>.serviceConfig.<key>` relaxes it for one unit. The unit
`cloudflared-tunnel-*` keeps NixOS's own settings.

## Backups

`backup.enable` turns on `services.postgresqlBackup` for the `rakazo` database (custom
format, uncompressed unless you set otherwise) and a daily `rakazo-backup`, which copies the
dump into `<backup.dir>/<timestamp>/` with an archive of the app data and `SHA256SUMS`.
Folders older than seven days are pruned. The secrets file is not in the backup.

## Bot computers

`computers.provider` is `docker` (default), `incus` or `none`. Only `docker` runs Docker, the
supervisor, the image loader and the bot firewall; the other two run with no Docker on the host.
