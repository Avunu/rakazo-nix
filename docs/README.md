---
title: rakazo-nix documentation
description: Run Rakazo on NixOS, connect the apps on your own machine to it, and develop Rakazo itself, with one Nix flake.
nav_title: Overview
order: 0
tags: [rakazo, nix, nixos, overview]
updated: 2026-12-11
---

rakazo-nix packages [Rakazo](https://github.com/elie222/rakazo), an AI-agent app, as a Nix flake. It is an independent packaging project, not affiliated with or endorsed by the Rakazo project.

## Three jobs

| You want to | Use | Read |
| --- | --- | --- |
| run a Rakazo server | `nixosModules.server` | [Getting started](getting-started.md), [Server](production/server.md) |
| give bots access to things on your own machine | `nixosModules.client` | [Desktop](desktop/README.md), [Connectors](production/connectors.md) |
| work on Rakazo itself | `flakeModules.default` | [Development](development/README.md) |

## What the server is

An API, a background worker, a web UI and PostgreSQL run as native systemd units, grouped under `rakazo.target`. Each bot gets a Linux desktop of its own, a "computer", which Docker or Incus runs; see [Computers](production/computers.md). The server is built from Rakazo's pnpm lock at one pinned commit, and everything it needs lives in `/nix/store`, so a NixOS rollback brings back the previous build.

## Reference

- [Server options](reference/options-server.md) and [client options](reference/options-client.md): every option under `services.rakazo.server` and `services.rakazo.client`.
- [Flake outputs](reference/outputs.md): modules, packages, checks and commands.
- [Architecture](reference/architecture.md): the units, the secrets and the pin.
- [Operations](reference/operations.md): checks, backups, restore, upgrades and rollback.
- [Troubleshooting](reference/troubleshooting.md): errors and their fixes.
- [Repository layout](reference/layout.md) and [Releases](reference/releases.md): for work on rakazo-nix itself.
