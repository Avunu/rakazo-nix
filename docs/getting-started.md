---
title: Getting started
description: Add rakazo-nix to a NixOS host, write its secrets with agenix, start Rakazo and register the first account.
order: 2
tags: [quick-start, nixos, secrets, agenix]
updated: 2026-12-11
---

This page takes a NixOS host to a running Rakazo, reachable on that host only. It assumes an x86_64 machine, flakes enabled, and a system configuration in `/etc/nixos`.

## 1. Add the flake

**rakazo-nix owns the upstream pin** (its `rakazo` input and `image-lock.json`), so your configuration must not have a `rakazo` input or a `rakazo-nix.inputs.rakazo.follows` line. The `release` branch carries every release.

```nix
inputs = {
  rakazo-nix.url = "github:Avunu/rakazo-nix/release";
  rakazo-nix.inputs.nixpkgs.follows = "nixpkgs";
  agenix.url = "github:ryantm/agenix";
  agenix.inputs.nixpkgs.follows = "nixpkgs";
};
```

Skip the `agenix` lines, and its import below, if your configuration already imports agenix: a second copy fails with "`age.identityPaths` is already declared".

## 2. Write the secrets

Everything in a NixOS configuration ends up in `/nix/store`, which every user can read. So every secret comes from one env file that you commit encrypted with [agenix](https://github.com/ryantm/agenix), and that is decrypted at boot into a file only root can read. The module never generates a secret itself.

| Variable | What it is |
| --- | --- |
| `POSTGRES_PASSWORD` | The database owner's password (hex, so it fits in a URL). |
| `POSTGRES_APP_PASSWORD` | The password of `rakazo_app`, the app's own login. Row-level security applies to it. |
| `DATABASE_URL` | `postgres://rakazo_app:<POSTGRES_APP_PASSWORD>@127.0.0.1:5432/rakazo` |
| `DATABASE_MIGRATION_URL` | `postgres://rakazo:<POSTGRES_PASSWORD>@127.0.0.1:5432/rakazo`, which only the migration unit gets. |
| `BETTER_AUTH_SECRET`, `SCREEN_PROXY_SECRET`, `SANDBOX_SUPERVISOR_TOKEN` | Random keys for sign-in, the bot screen proxy and the supervisor. |
| `ENCRYPTION_KEY` | 64 hex characters. Encrypts the credentials Rakazo stores. |
| `OPENROUTER_API_KEY`, ... | Optional provider keys. |

> [!WARNING]
> Never lose `ENCRYPTION_KEY`. It encrypts the credentials Rakazo stores and, with content encryption on (upstream's default), chat messages, memory and uploaded files. A new key makes them unreadable. Keep a copy off this machine, such as in a password manager.

The decrypting key is the host's SSH key, `/etc/ssh/ssh_host_ed25519_key`. Add your own key as a second recipient, so you can edit the file and re-encrypt it after a reinstall. Create `/etc/nixos/secrets/secrets.nix`:

```nix
let
  host = "ssh-ed25519 AAAA..."; # cat /etc/ssh/ssh_host_ed25519_key.pub
  alice = "ssh-ed25519 AAAA..."; # cat ~/.ssh/id_ed25519.pub
in
{
  "rakazo.env.age".publicKeys = [ host alice ];
}
```

Then fill in the file and encrypt it. `rakazo-secrets generate` writes every missing secret and the database URLs, and never changes a value that is already there:

```sh
cd /etc/nixos/secrets
nix run github:Avunu/rakazo-nix/release#rakazo-secrets -- generate ~/rakazo.env
EDITOR="cp $HOME/rakazo.env" nix run github:ryantm/agenix -- -e rakazo.env.age
shred -u ~/rakazo.env
```

Later, `nix run github:ryantm/agenix -- -e rakazo.env.age` opens the decrypted file in your editor and re-encrypts it on save.

## 3. Turn it on

```nix
imports = [
  inputs.agenix.nixosModules.default
  inputs.rakazo-nix.nixosModules.server
];

age.secrets.rakazo-env.file = ./secrets/rakazo.env.age;

services.rakazo-nix = {
  enable = true;
  secretsFile = config.age.secrets.rakazo-env.path;
  signups.enable = true; # read only on the API's very first start
  dockerUsers = [ "alice" ]; # may run `docker` without sudo; the group is root-equivalent
};
```

Enabling the module with Docker computers (the default) replaces Podman's Docker stand-in with real Docker. Podman keeps working for distrobox.

Rebuild with `sudo nixos-rebuild switch`, then run:

```sh
rakazo-check
```

Open <http://127.0.0.1:5173> and register. **The first person to register becomes the owner of the whole install**, so do that yourself, right away.

The first build takes a while: it compiles the server and fetches the bot computer image.

## 4. Reach it from your tailnet

To use Rakazo from another device, give the web UI an HTTPS address with `sudo tailscale serve --bg 5173`, then tell Rakazo that the address is its own:

```nix
services.rakazo-nix.extraSettings = {
  BETTER_AUTH_URL = "https://<machine>.<tailnet>.ts.net";
  WEB_ORIGIN = "https://<machine>.<tailnet>.ts.net";
  API_URL = "https://<machine>.<tailnet>.ts.net";
  RAKAZO_HOST = "<machine>.<tailnet>.ts.net";
};
```

After that, **sign in only at the tailnet address**, on the host too. Sign-ins from `http://127.0.0.1:5173` are refused with a 403.

## Next

- [Options](reference/options.md), for ports, computer limits, backups and local model servers.
- [Operations](reference/operations.md), for backups, upgrades and rollback.
- [Server](production/server.md), for a production instance.
