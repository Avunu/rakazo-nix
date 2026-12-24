---
title: Releases
description: How rakazo-nix is versioned and released, how a host follows a release, and the repository settings the automation needs.
order: 7
tags: [reference, releases, ci]
updated: 2026-12-24
---

rakazo-nix is released with [release-please](https://github.com/googleapis/release-please). Its version is its own, not Rakazo's: `image-lock.json` records which Rakazo release a version packages.

Every push to `main` updates one release pull request. Merging it tags `vX.Y.Z`, writes `CHANGELOG.md` and `version.txt`, and fast-forwards the `release` branch to the tag. `fix:` is a patch, `feat:` a minor, and `!` or a `BREAKING CHANGE:` footer a major. All of them go out on the one rolling `release` channel, so a host's `nix flake update` takes a major directly and follows the notices and warnings to adapt. The first release is `1.0.0`, but the manifest starts at `0.0.0`, so release-please would propose `0.1.0`. Put a `Release-As: 1.0.0` footer in the merge commit message of the first pull request into `main` (the last paragraph of the message, after a blank line); do not set `release-as` in the config, which would stick after the release. That merge's title must be `feat:` or `fix:`: a `refactor:` title produces no release pull request.

A host follows `github:Avunu/rakazo-nix/release`, and its own `flake.lock` pins what it runs.

## The bot computer image with Nix

`computers.nix.enable` starts computers from `ghcr.io/avunu/rakazo-nix/computer`, which this repository builds on the upstream image that `image-lock.json` pins. The lock names it by digest (`images.computer-nix`), and a digest exists only once the image is pushed. So `computer-image-publish` pushes first, pulls the image back without credentials as a host will, and only then writes the lock. The changed lock goes through a pull request, and no host uses an image before that is merged and released.

| When | What happens |
| --- | --- |
| Rakazo releases | `upstream-update.yml` moves the pin, publishes the image on the new release, and puts both in one pull request. If the image cannot be published, the run fails and the next one tries again. |
| `pkgs/computer-image.nix` changes on `main` | `computer-image.yml` publishes the image and opens a pull request with its digest. |
| Nix in the image should be newer | Run `computer-image.yml` by hand, after `flake.lock` moved. |

The tag is the Rakazo version and a hash of everything the image is made of. If the lock already names that tag, nothing is built. The entry also records which upstream image it is built on (`base`); with another one pinned, the module ignores the entry and `computers.nix.enable` is refused.

**The first time:** GitHub creates the package private, so the first run of `computer-image.yml` pushes the image and then fails. Make the package public in its settings and run the workflow again. Until its pull request is merged, `upstream-update.yml` publishes no image.

## Repository settings

Set once, by an administrator:

- Settings, Actions, General: allow GitHub Actions to create pull requests.
- Settings, General: allow auto-merge.
- A ruleset on `main` requiring `lint`, `flake` and `pr-policy`.
- The package `rakazo-nix/computer`: public, with write access for this repository's Actions.
- Rulesets that let `release` only fast-forward and `v*` tags never move.
- The organisation's runners labelled `self-hosted` and `nixos`, with KVM.
- Optionally the variable `AVUNU_CI_APP_ID` and the secret `AVUNU_CI_PRIVATE_KEY`, so that auto-merged pull requests start the `main` workflows.
- The project in `Avunu/site-docs`' `projects.json`, or the `docs` check fails.
