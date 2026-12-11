---
title: Development
description: Work on Rakazo itself in a Nix workspace, and work on the rakazo-nix repository.
nav_title: Development
order: 20
tags: [development, devenv, contributing]
updated: 2026-12-11
---

Two kinds of development meet here.

| You want to | Read |
| --- | --- |
| change Rakazo (the upstream app) with Node, pnpm, PostgreSQL and a dev server ready | [Workspace](workspace.md) |
| change this repository: modules, packages, tests, CI | [Repository layout](../reference/layout.md) and [Releases](../reference/releases.md) |

The workspace comes from `nix flake new --template github:Avunu/rakazo-nix#workspace`.
Its shell is the `flakeModules.default` devenv environment, and it keeps the upstream
checkout outside the template's own git history.
