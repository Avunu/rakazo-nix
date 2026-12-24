---
title: Repository layout
description: Where each part of rakazo-nix lives, how the flake discovers it, and what CI runs.
order: 6
tags: [reference, contributing]
updated: 2026-12-24
---

`flake.nix` names only the inputs. The outputs are in `lib/flake.nix`, which finds things by directory, so adding one means adding a file.

| Directory | Each entry becomes, or holds |
| --- | --- |
| `pkgs/` | `packages.<name>`, also built as `checks.package-<name>` |
| `tests/` | `checks.<name>`; helpers live in `tests/support/` |
| `modules/server/` | a part of `nixosModules.server`, beside `modules/nixos.nix` and `modules/incus.nix` |
| `modules/desktop/` | a part of `nixosModules.client` |
| `parts/` | a flake-parts module: formatter, dev shell, repository checks, the options reference, the tools |
| `templates/` | `templates.<name>` |
| `patches/` | a patch on the upstream source the server is built from |
| `py/rakazo_nix_tools/` | the `rakazo-nix` command |
| `lib/` | the outputs, the service manifest and shared Nix |
| `docs/` | these pages, built into the documentation site |

New files must be `git add`ed, or Nix does not see them.

## Working on it

```sh
nix develop        # or direnv allow
nix fmt            # format the Nix files
prek run --all-files
nix flake check -L # everything CI's `flake` job runs, VM tests included
```

Commits are [conventional commits](https://www.conventionalcommits.org/) as `committed.toml` has them, without `!`.

## What CI runs

| Workflow | What it does |
| --- | --- |
| `check.yml` | `lint` (every prek hook) and `flake` (`nix flake check`) |
| `pr-policy.yml` | the title, base and every commit of a pull request |
| `autofix.yml` | pushes what the formatters would change |
| `docs.yml` | builds these pages as the documentation site will |
| `dependabot-auto-merge.yml` | merges Dependabot's nix and hook bumps once the checks pass |
| `upstream-update.yml` | opens a pull request when upstream Rakazo releases |
| `computer-image.yml` | publishes the [bot computer image with Nix](releases.md#the-bot-computer-image-with-nix) when its definition changes |
| `release.yml` | see [Releases](releases.md) |
