---
title: Releases
description: How rakazo-nix is versioned and released, how a host follows a release, and the repository settings the automation needs.
order: 7
tags: [reference, releases, ci]
updated: 2026-12-25
---

rakazo-nix is released with [release-please](https://github.com/googleapis/release-please). Its version is its own, not Rakazo's: `image-lock.json` records which Rakazo release a version packages.

Every push to `main` updates one release pull request. Merging it tags `vX.Y.Z`, writes `CHANGELOG.md` and `version.txt`, and fast-forwards the `release` branch to the tag. `fix:` is a patch, `feat:` a minor, and `!` or a `BREAKING CHANGE:` footer a major. All of them go out on the one rolling `release` channel, so a host's `nix flake update` takes a major directly and follows the notices and warnings to adapt. The first release is `1.0.0`, but the manifest starts at `0.0.0`, so release-please would propose `0.1.0`. Put a `Release-As: 1.0.0` footer in the merge commit message of the first pull request into `main` (the last paragraph of the message, after a blank line); do not set `release-as` in the config, which would stick after the release. That merge's title must be `feat:` or `fix:`: a `refactor:` title produces no release pull request.

A host follows `github:Avunu/rakazo-nix/release`, and its own `flake.lock` pins what it runs.

## The upstream pin

`upstream-update.yml` runs [`rakazo-update`](operations.md#every-release) four times a day and keeps one pull request, from the branch `update/rakazo`, at the newest Rakazo release with published images. A newer release updates the same pull request. A person merges it, because upstream's database migrations are one-way.

| On the pull request | What to do |
| --- | --- |
| Ready, checks pass | Read the release notes, then merge. |
| Draft, with a "To do" list | Upstream's Compose file changed in a way `lib/manifest.nix` does not have. Push the change to `update/rakazo` and mark it ready. |
| `patches-apply` fails | Rebase the patch it names ([`patches/README.md`](https://github.com/Avunu/rakazo-nix/blob/main/patches/README.md)) and push it to `update/rakazo`. |
| `package-server` fails in `harness/` | Upstream changed something the harness uses ([the harness](architecture.md#the-harness)). Fix `harness/` and push it to `update/rakazo`. |
| `computer-files` fails | Upstream's computer image has a new file: install it in `pkgs/computer`, or say in the test why not. |

Until someone else commits to `update/rakazo`, each new release makes the branch again from `main`. After that it is only added to: your commits stay, and later releases go on top. Closing the pull request skips that release; the next one opens another.

The run itself fails only when the pin cannot be moved at all, for example because GitHub or the registry does not answer.

nixpkgs moves on its own, by Dependabot. When a Rakazo release needs a newer Node than `flake.lock` has, `devenv-versions` fails until nixpkgs is moved too. Its Playwright only gives a warning, since only upstream's browser tests use it.

## The bot computer

The NixOS computer (`pkgs/computer`) is built from the same pins as everything else: `flake.lock` for nixpkgs and nixos-common, and Rakazo's scripts from the upstream source. It is in the host's closure, from the binary cache, so it needs no registry and no digest.

## Repository settings

Set once, by an administrator:

- Settings, Actions, General: allow GitHub Actions to create pull requests.
- Settings, General: allow auto-merge.
- A ruleset on `main` requiring `lint`, `flake` and `pr-policy`.
- Rulesets that let `release` only fast-forward and `v*` tags never move.
- The organisation's runners labelled `self-hosted` and `nixos`, with KVM.
- Optionally the variable `AVUNU_CI_APP_ID` and the secret `AVUNU_CI_PRIVATE_KEY`, so that auto-merged pull requests start the `main` workflows.
- The project in `Avunu/site-docs`' `projects.json`, or the `docs` check fails.
