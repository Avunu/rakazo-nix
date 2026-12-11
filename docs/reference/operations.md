---
title: Operations
description: Check a running Rakazo, read its logs, back it up and restore it, upgrade the upstream pin and roll back.
order: 4
tags: [reference, operations, backups, upgrades]
updated: 2026-12-11
---

## Everyday commands

| Command | What it does |
| --- | --- |
| `rakazo-check` | Checks the whole install and names the first thing that is wrong. |
| `rakazo status` | The state of `rakazo.target` and every `rakazo-*` unit. |
| `sudo rakazo logs [-f] <service>` | A service's log: `migrate`, `api`, `worker`, `web` or `supervisor`. For PostgreSQL, `journalctl -u postgresql`. |
| `sudo rakazo first-account-link`, `sudo rakazo bootstrap-owner <email>`, `sudo rakazo admin ...` | The account tools: [Server](../production/server.md). |
| `sudo systemctl restart rakazo.target` | Restart the stack. Stopping never deletes data. |

`rakazo.target` does not wait for its services, so it can report active while one is still starting. `rakazo-check` is the real test.

## Check a running install

`rakazo-check` runs these in order, stops at the first failure and prints a `next:` line saying what to try:

1. **docker** (Docker computers): Docker answers, speaks API 1.45 (Engine 26) or newer, and the socket is not Podman's.
2. **secrets**: the file exists and is root-only. With sudo it is also validated.
3. **stack**: `rakazo.target`, every unit, the `rakazo-worker-health` timer and, for Incus computers, `rakazo-incus-setup` are active, and no Rakazo port listens beyond loopback.
4. **health**: the web UI answers, the API reports ok, and the web UI reaches the API through its proxy.
5. **images** (Docker computers): the bot computer image is loaded under the name the supervisor uses. The name is checked, not the digest.
6. **backups**: the newest is less than two days old. This one only warns.
7. **beeper** (with the Beeper connector on the same host): the bridge and Beeper Desktop answer. With sudo it also proves the token is active and read-only.

## Back up

A timer runs `rakazo-backup` once a day. Each run writes a root-only folder such as `/var/backups/rakazo/<timestamp>/`:

- `rakazo.dump`: the database, `pg_dump --format=custom --no-owner --no-privileges`.
- `appdata.tgz`: the app data folder. Bots may write while it is archived, so "file changed as we read it" warnings are expected.
- `SHA256SUMS`.

A backup is renamed into place only once it is complete. Folders older than `backup.keepDays` are deleted. Take one now with `sudo systemctl start rakazo-backup`. The secrets file is not included: keep `ENCRYPTION_KEY` safe separately.

## Restore

> [!WARNING]
> This replaces the current database and app data. It has **not been rehearsed on the native module**: read each step's output before you go on.

```sh
sudo -i
b=/var/backups/rakazo/<timestamp>
(cd "$b" && sha256sum -c SHA256SUMS)

systemctl stop rakazo.target
systemctl start postgresql.service
runuser -u postgres -- dropdb --force rakazo
runuser -u postgres -- createdb -O rakazo rakazo
runuser -u postgres -- pg_restore --no-owner --no-privileges -d rakazo <"$b/rakazo.dump"

v=/var/lib/rakazo/appdata
find "$v" -mindepth 1 -delete
tar -xzf "$b/appdata.tgz" --numeric-owner -C "$v"

systemctl start rakazo.target
rakazo-check
```

`--no-owner` makes the restored tables belong to `postgres`, while the migration runs as `rakazo`: check who owns the tables before you start the stack.

On a new machine, make the same secrets file available before the first start; with agenix, re-encrypt it to the new host key (`nix run github:ryantm/agenix -- -r`). Without the old `ENCRYPTION_KEY`, restored credentials cannot be decrypted.

## Upgrade

A host takes a new rakazo-nix release by updating its flake input (`nix flake update rakazo-nix`) and rebuilding.

> [!IMPORTANT]
> Back up first. Migrations run before the API starts and only go forward: going back a generation restores the old server, not the old database schema.

Moving the upstream pin happens in a checkout of rakazo-nix. The `upstream-update` workflow does it daily and opens a pull request. By hand:

```sh
rakazo-update              # the newest release with published images
rakazo-update vX.Y.Z       # a release, or a commit
rakazo-update --dry-run    # show what it would pick
```

It rewrites `flake.nix`, `flake.lock` and `image-lock.json`, runs the drift check and then every executable in `update-hooks/`. It never commits, pushes or rebuilds, needs no root, and never moves back unless you name an older tag or commit. If anything fails, every file is put back as it was.

If upstream's Compose file changed, the update is refused with the differences by service and field. Change `lib/manifest.nix` to match (and the module, if a new field needs wiring), run `nix flake check` until `compose-drift` passes, and update again.

## Roll back

`sudo nixos-rebuild switch --rollback`, or the previous generation at boot, brings back the previous server and bot computer image from the store, with no registry access. The database stays as migrated; if an upgrade went badly, restoring the backup taken before it is the safer route.

## Disk use

The module prunes Docker weekly (`--all`, never volumes); rollback does not depend on Docker's cache. Old generations keep their store paths alive, and rakazo-nix does not decide how your machine collects garbage:

```nix
nix.gc = {
  automatic = true;
  dates = "weekly";
  options = "--delete-older-than 30d";
};
boot.loader.systemd-boot.configurationLimit = 10;
```
