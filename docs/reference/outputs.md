---
title: Flake outputs
description: The modules, library functions, packages, checks and commands that the rakazo-nix flake exports.
order: 2
tags: [reference, flake]
updated: 2026-12-11
---

Packages, checks and the dev shell are built for `x86_64-linux` only.

## Modules and functions

| Output | What it is |
| --- | --- |
| `nixosModules.server` (also `default`) | The server: `services.rakazo-nix`. |
| `nixosModules.desktop` | Connectors and meeting transcripts on a user's machine. It does not need the server. |
| `flakeModules.default` | The development environment for an upstream checkout, a devenv module. See [Development](../development/README.md). |
| `lib.mkFlake` | flake-parts' `mkFlake` with rakazo-nix's inputs merged under yours, for a flake that uses `flakeModules.default`. |
| `templates` | `nix flake init -t github:Avunu/rakazo-nix#<name>`, one per directory in `templates/`. |

## Commands

| Run | What it does |
| --- | --- |
| `nix run .` (`rakazo-check`) | Checks a running install. See [Operations](operations.md#check-a-running-install). |
| `nix run .#rakazo-update` | Moves the upstream pin, in a checkout of rakazo-nix. |
| `nix run .#rakazo-secrets -- generate FILE` | Writes the missing secrets into an env file. `validate FILE` checks one. |
| `nix run .#options-doc` | Rewrites the [options reference](options.md), in a checkout. |
| `nix run .#rakazo-nix-tools -- policy ...` | The repository's commit and pull request rules. |

`nix build .#server` builds Rakazo's server alone. Every other file in `pkgs/` is a package of the same name.

## Checks

`nix flake check` runs every file in `tests/` as `checks.<name>`, builds every package in `pkgs/` as `checks.package-<name>`, and runs the repository checks of `parts/`:

| Check | What it holds |
| --- | --- |
| `eval` | NixOS systems with the module's options set several ways evaluate, assertions included. |
| `compose-drift`, `compose-drift-detects` | `lib/manifest.nix` still matches upstream's Compose file, and the check notices when it does not. |
| `native-stack` | A VM boots the whole stack and `rakazo-check` passes against its live units. |
| `computer-isolation` | In VMs, bot networks reach the internet and DNS, not the host or its LAN. |
| `rakazo-check`, `rakazo-secrets`, `rakazo-update`, `upstream-update` | The tools, against fakes. |
| `nix-lint`, `shared-config`, `ci-pins`, `dependabot`, `check-names`, `workflows` | The repository's own files. |
| `options-doc` | The options reference can be generated. |

The VM tests use a stand-in bot computer image and never download the real one. Building a host that enables the module does download it.

`nix develop` gives a shell with the formatter, linters and `rakazo-nix`; `nix fmt` formats the Nix files.
