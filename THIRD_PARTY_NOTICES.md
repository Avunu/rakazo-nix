# Third-party notices

`lib/manifest.nix` is derived from `infra/compose/docker-compose.images.yml` of
[Rakazo](https://github.com/elie222/rakazo), Copyright 2026 Rakazo contributors, licensed under
the Apache License 2.0 ([LICENSES/Apache-2.0.txt](./LICENSES/Apache-2.0.txt)). It was translated
to Nix and modified.

`patches/*.patch` are changes to [Rakazo](https://github.com/elie222/rakazo) source files, so they
carry the same licence (Apache License 2.0, [LICENSES/Apache-2.0.txt](./LICENSES/Apache-2.0.txt))
and Rakazo's copyright: Copyright 2026 Rakazo contributors. They are applied when the server is
built, and offered to the upstream project.

`harness/` started as two of those patches and follows Rakazo's own source closely, so it carries
the same licence and copyright.
