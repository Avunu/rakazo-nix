# rakazo-nix

Nix packaging for [Rakazo](https://github.com/elie222/rakazo), an AI-agent app whose bots each work on a Linux desktop of their own: a NixOS server module, a client module, and a development shell for Rakazo itself.

**Documentation:** [docs.avunu.net/rakazo-nix/](https://docs.avunu.net/rakazo-nix/). The same pages are in [`docs/`](docs/README.md), so they also read on GitHub.

## What it provides

-   **A server**, `nixosModules.server`: the API, worker, web UI and PostgreSQL as hardened native systemd units, with snapshots before each migration, daily backups, a `rakazo-check` command and an optional Cloudflare tunnel. Bot computers run on Docker or Incus.
-   **A client module**, `nixosModules.client`: gives bots read-only access to things on your own machine (a Beeper bridge, meeting transcription) and installs the desktop app and command-line client.
-   **A development environment**, `flakeModules.default`: a [devenv](https://devenv.sh/) shell for an upstream checkout, set up by the `workspace` template.

The server is built from Rakazo's pnpm lock at one pinned commit, and a check fails when upstream's Compose file and this packaging drift apart.

## Quick start

```nix
# flake inputs
rakazo-nix.url = "github:Avunu/rakazo-nix/release";

# a host's configuration
imports = [ inputs.rakazo-nix.nixosModules.server ];
services.rakazo.server = {
  enable = true;
  secretsFile = config.age.secrets.rakazo-env.path; # a root-only file outside the store
  publicUrl = "https://rakazo.example.com";
};
```

`rakazo-secrets generate` writes the secrets file. Rebuild, run `rakazo-check`, then create the owner with `sudo rakazo first-account-link`. See [Getting started](docs/getting-started.md).

## Where to read more

| I want to… | Read |
| --- | --- |
| try it | [Getting started](docs/getting-started.md) |
| run a production instance | [Server](docs/production/server.md), [Computers](docs/production/computers.md), [Connectors](docs/production/connectors.md) |
| use my own machine with it | [Desktop](docs/desktop/README.md), [Beeper](docs/desktop/beeper.md), [Meetings](docs/desktop/meetings.md), [Connectors](docs/desktop/connectors.md) |
| work on Rakazo | [Development](docs/development/README.md) |
| back up, upgrade or roll back | [Operations](docs/reference/operations.md) |
| look up an option or output | [Server options](docs/reference/options-server.md), [client options](docs/reference/options-client.md), [Flake outputs](docs/reference/outputs.md) |
| understand what runs | [Architecture](docs/reference/architecture.md) |
| fix an error | [Troubleshooting](docs/reference/troubleshooting.md) |

## Development

```sh
direnv allow              # or: nix develop
nix fmt                   # format the Nix files
nix flake check           # the flake checks CI runs
prek run --all-files      # the hooks CI's lint job runs
```

Commits follow [Conventional Commits](https://www.conventionalcommits.org/), as `committed.toml` defines them. See [Repository layout](docs/reference/layout.md) for where things live and what CI runs, and [STATUS.md](STATUS.md) for what is done and what is open.

## License

MIT, Copyright (c) 2026 Avunu LLC. See [LICENSE](LICENSE). The license covers this repository's packaging. `lib/manifest.nix` is derived from upstream Rakazo (see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)), and the software this repository builds or fetches keeps its own license. This project is not affiliated with or endorsed by the Rakazo project.
