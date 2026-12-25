---
title: Flake outputs
description: The modules, library functions, packages, checks and commands that the rakazo-nix flake exports.
order: 2
tags: [reference, flake]
updated: 2026-12-25
---

Packages, checks and the dev shell are built for `x86_64-linux` only.

## Modules and functions

| Output | What it is |
| --- | --- |
| `nixosModules.server` (also `default`) | The server: `services.rakazo.server`. |
| `nixosModules.client` | Connectors and meeting transcripts on a user's machine. It does not need the server. |
| `flakeModules.default` | The development environment for an upstream checkout, a devenv module. See [Development](../development/README.md). |
| `lib.mkFlake` | flake-parts' `mkFlake` with rakazo-nix's inputs merged under yours, for a flake that uses `flakeModules.default`. |
| `templates` | `nix flake init -t github:Avunu/rakazo-nix#<name>`, one per directory in `templates/`. |

## Commands

| Run | What it does |
| --- | --- |
| `nix run .` (`rakazo-check`) | Checks a running install. See [Operations](operations.md#check-a-running-install). |
| `nix run .#rakazo-update` | Moves the upstream pin, in a checkout of rakazo-nix. |
| `nix run .#rakazo-secrets -- generate FILE` | Writes the missing secrets into an env file. `validate FILE` checks one. |
| `nix run .#options-doc` | Rewrites the [server options](options-server.md) and [client options](options-client.md) references, in a checkout. |
| `nix run .#rakazo-nix-tools -- policy ...` | The repository's commit and pull request rules. |

`nix build .#server` builds Rakazo's server alone. Every other file in `pkgs/` is a package of the same name. `committed` (the commit-message linter) and `compose-drift` (the drift check, run by its two checks) are packages too. The `overlays` output is empty.

`nix build .#computer` is the bot computer as an Incus image: `metadata.tar.xz` and `rootfs.squashfs`, for `incus image import`. `.#computer.toplevel` is its NixOS system, and `.#computer.withModules [ ... ]` the same with more configuration. See [Computers](../production/computers.md#the-computer).

## Checks

`nix flake check` runs every file in `tests/` as `checks.<name>`, builds every package in `pkgs/` as `checks.package-<name>`, and runs the repository checks of `parts/`:

| Check | What it holds |
| --- | --- |
| `eval` | NixOS systems with the module's options set several ways evaluate, assertions included. |
| `compose-drift`, `compose-drift-detects` | `lib/manifest.nix` still matches upstream's Compose file, and the check notices when it does not. |
| `native-stack` | A VM boots the whole stack and `rakazo-check` passes against its live units. |
| `oidc-sign-in` | Users of a stand-in OpenID Connect provider get accounts and sessions on the real server, and nobody signs up or in with a password. |
| `web-socket` | A VM serves the web UI on the unix socket systemd creates for it: its owner and mode, socket activation, the group that may dial it, restarts and stops, and the tunnel connector's unit settings (the connector itself is not run). |
| `rakazo-web-serve` | The wrapper that runs the web UI on its socket, run four ways against a stand-in bundle: socket activation, a `WEB_SOCKET` path, and refusing a live socket, a regular file, or no socket. |
| `computer-isolation` | In VMs, bot networks reach the internet and DNS, not the host or its LAN. |
| `rakazo-check`, `rakazo-secrets`, `rakazo-update`, `pnpm-pin-hook`, `upstream-update` | The tools, against fakes. |
| `nix-lint`, `shared-config`, `ci-pins`, `dependabot`, `check-names`, `workflows` | The repository's own files. |
| `desktop-app`, `desktop-eval`, `desktop-pins`, `desktop-pins-hook`, `desktop-tailscale` | The client module and apps: evaluation, the pinned binaries and their update hook, and the Tailscale exposure of connectors. |
| `devenv-root`, `devenv-shell`, `devenv-versions` | The development environment and the workspace template. |
| `meetings-eval`, `meetings-service`, `meeting-record`, `meeting-notify`, `meeting-transcribe`, `beeper-bridge-service` | The meeting tools and the Beeper bridge, against fakes and in a VM. |
| `patches-apply`, `patches-eval`, `patches-vitest`, `patches-mcp-vm` | The carried patch applies to the pinned source, and its behaviour. `patches-vitest` also runs the harness's tests. |
| `harness-incus-vm` | The harness's Incus provider mounts homes in a real Incus. |
| `computer-files` | Every file upstream's computer image adds is installed in the NixOS computer, or left out with a reason. |
| `computer-boot`, `incus-eval`, `incus-computers`, `incus-nspawn`, `incus-userns` | The Incus provider: evaluation, and computers in VMs. |
| `server-upgrade` | A VM migrates, rolls a failed migration back, and starts again. |
| `options-doc` | The options reference can be generated. |

The VM tests use a stand-in bot computer image and never download the real one. Building a host that enables the module does download it.

`nix develop` gives a shell with the formatter, linters and `rakazo-nix`; `nix fmt` formats the Nix files.
