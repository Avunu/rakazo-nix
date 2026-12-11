---
title: Troubleshooting
description: The failures you are most likely to meet with rakazo-nix, from rakazo-check, the build and sign-in, and how to fix each.
order: 5
tags: [reference, troubleshooting]
updated: 2026-12-11
---

Start with `rakazo-check`, with sudo for the secrets and Beeper checks. `rakazo status` lists each unit, and `sudo rakazo logs <service>` shows why one failed.

## The stack does not start

`systemctl status rakazo.target` does not wait for its services, so look at the units: `rakazo status`, then `sudo journalctl -u rakazo-<name>`.

## The secrets file is refused

`sudo journalctl -u rakazo-secrets-valid` names the secret. Fix the secrets file (for agenix, the encrypted one), rebuild, then `sudo systemctl restart rakazo.target`.

## `rakazo-check` says the socket is Podman's

The module is not enabled, or something turned Podman's Docker socket back on. The build normally refuses the latter and names the option.

## The bot computer image is not loaded

`sudo systemctl restart rakazo-computer-image`, then `sudo systemctl restart rakazo-supervisor`.

## The password is right but sign-in fails

If `publicUrl` is not the loopback address, you are probably on `http://127.0.0.1:5173`; `sudo rakazo logs api` shows `Invalid origin`. Sign in at the tailnet address.

## Nobody can register

Signups are closed by default (`signups.enable = false`). Make the owner with `sudo rakazo first-account-link` or `sudo rakazo bootstrap-owner <email>` ([Server](../production/server.md)). `signups.enable` and `signups.allowlist` are read only on the API's first start. Change signups afterwards in the admin settings of the UI. A non-empty allowlist also makes users verify their email, which needs SMTP.

## The build says the image lock and the upstream disagree

The server and the computer image must come from one commit. Remove any `rakazo` input or `follows` for it from your configuration, or run `rakazo-update` in your checkout of rakazo-nix.

## `rakazo-update` refuses because of drift

See [Upgrade](operations.md#upgrade).

## Prisma warns about libssl

Prisma may log that it failed to detect libssl and defaulted to openssl-1.1.x. Migrations and queries work.

## Automatic upgrades stopped updating

If your configuration takes this flake from a local checkout (`git+file:`), uncommitted changes there make `nix flake update` refuse to write the lock file, which skips every update. Commit or stash them.
