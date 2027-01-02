# Changelog

## [3.0.2](https://github.com/Avunu/rakazo-nix/compare/v3.0.1...v3.0.2) (2027-01-02)


### Bug Fixes

* **flake:** name devenv's binary cache ([#60](https://github.com/Avunu/rakazo-nix/issues/60)) ([2a58a4a](https://github.com/Avunu/rakazo-nix/commit/2a58a4ab3f896373e241d23936e71456a3760c0f))

## [3.0.1](https://github.com/Avunu/rakazo-nix/compare/v3.0.0...v3.0.1) (2026-12-30)


### Bug Fixes

* **deps:** bump the github-actions group with 5 updates ([#56](https://github.com/Avunu/rakazo-nix/issues/56)) ([e008fd8](https://github.com/Avunu/rakazo-nix/commit/e008fd8f4d99f8b41471dd4e8198d4f9b5008788))
* **deps:** bump the github-actions group with 6 updates ([#49](https://github.com/Avunu/rakazo-nix/issues/49)) ([15b1bb7](https://github.com/Avunu/rakazo-nix/commit/15b1bb76b2d986e6695339023fb21bcf23efd1be))
* **deps:** bump the github-actions group with 6 updates ([#52](https://github.com/Avunu/rakazo-nix/issues/52)) ([60b30f6](https://github.com/Avunu/rakazo-nix/commit/60b30f61c1ce982e571624dbed71111ee5b4f8bf))
* **deps:** move the upstream pin to Rakazo v0.47.0 ([#48](https://github.com/Avunu/rakazo-nix/issues/48)) ([a785fd1](https://github.com/Avunu/rakazo-nix/commit/a785fd11f2987d999b3e9ace921765dafb21ec18))
* **deps:** move the upstream pin to Rakazo v0.48.0 ([#53](https://github.com/Avunu/rakazo-nix/issues/53)) ([8bbe878](https://github.com/Avunu/rakazo-nix/commit/8bbe87847e8ef23f276cca334058be353f03960d))


### Performance Improvements

* **tests:** do not fsync the disks of VM tests ([#51](https://github.com/Avunu/rakazo-nix/issues/51)) ([6b7dd70](https://github.com/Avunu/rakazo-nix/commit/6b7dd70a197e1dce7d4eb808573afc647f03e419))

## [3.0.0](https://github.com/Avunu/rakazo-nix/compare/v2.0.0...v3.0.0) (2026-12-25)


### ⚠ BREAKING CHANGES

* **meetings:** the meetings module no longer installs the rakazo/meeting-recorder Noctalia plugin or links /share/noctalia-plugins.

### Features

* **meetings:** drop the Noctalia bar plugin ([#41](https://github.com/Avunu/rakazo-nix/issues/41)) ([2b6eb0b](https://github.com/Avunu/rakazo-nix/commit/2b6eb0b1e72756f843e8214dc0b0a3b12fcc0759))
* move to Rakazo v0.42.0 and keep one update pull request ([#43](https://github.com/Avunu/rakazo-nix/issues/43)) ([1c5ae1a](https://github.com/Avunu/rakazo-nix/commit/1c5ae1a3d31fdd4388e5a03e3a822cb7c50934d2))
* replace three carried patches with a harness ([#46](https://github.com/Avunu/rakazo-nix/issues/46)) ([2eecb89](https://github.com/Avunu/rakazo-nix/commit/2eecb890f38248e18b01de847b6333ad361d53e5))


### Bug Fixes

* **deps:** bump https://github.com/astral-sh/ruff-pre-commit ([#37](https://github.com/Avunu/rakazo-nix/issues/37)) ([a0f86c2](https://github.com/Avunu/rakazo-nix/commit/a0f86c26604b14344b45b13de6505b07bb289013))
* **deps:** bump the github-actions group with 5 updates ([#39](https://github.com/Avunu/rakazo-nix/issues/39)) ([48a9574](https://github.com/Avunu/rakazo-nix/commit/48a957479e4398819c9e4b59290163502eb73737))
* **deps:** bump the nix group with 2 updates ([#38](https://github.com/Avunu/rakazo-nix/issues/38)) ([c84f0fc](https://github.com/Avunu/rakazo-nix/commit/c84f0fc38b109108d48dbac067086dc96aff67e1))
* **deps:** move the upstream pin to Rakazo v0.43.0 ([#44](https://github.com/Avunu/rakazo-nix/issues/44)) ([1368d98](https://github.com/Avunu/rakazo-nix/commit/1368d9852805f77ec3ac3b440217e9fffb64936b))
* **server:** run the server on the Node it was built with ([#47](https://github.com/Avunu/rakazo-nix/issues/47)) ([d000299](https://github.com/Avunu/rakazo-nix/commit/d0002993180f7a626f04848589fca98fa3db9894))

## [2.0.0](https://github.com/Avunu/rakazo-nix/compare/v1.3.0...v2.0.0) (2026-12-24)


### ⚠ BREAKING CHANGES

* Computers on Incus are NixOS instead of Debian; homes are kept. computers.incus.image is null by default, and still takes an image from a registry. computers.nix.enable does nothing and warns: every computer has Nix. The package computer-image and the command computer-image-publish are gone.

### Features

* NixOS bot computers on Incus ([#35](https://github.com/Avunu/rakazo-nix/issues/35)) ([0ec5824](https://github.com/Avunu/rakazo-nix/commit/0ec58247c784d90af130c245f2040d5a3a712de2))

## [1.3.0](https://github.com/Avunu/rakazo-nix/compare/v1.2.0...v1.3.0) (2026-12-24)


### Features

* **incus:** computers on ZFS, in a container with a user namespace ([#30](https://github.com/Avunu/rakazo-nix/issues/30)) ([f69f186](https://github.com/Avunu/rakazo-nix/commit/f69f1863975c64f849e58dbaaba8e81f78b92576))

## [1.2.0](https://github.com/Avunu/rakazo-nix/compare/v1.1.0...v1.2.0) (2026-12-24)


### Features

* **incus:** bot computers with Nix ([#31](https://github.com/Avunu/rakazo-nix/issues/31)) ([25fdcc5](https://github.com/Avunu/rakazo-nix/commit/25fdcc5e34f819662526ac28ef996da3e1542da6))


### Bug Fixes

* **incus:** use the bot computer image 0.26.0-665vp7in597i ([#33](https://github.com/Avunu/rakazo-nix/issues/33)) ([366507a](https://github.com/Avunu/rakazo-nix/commit/366507ae5ac0053b5060697e45fad969266fa6bb))

## [1.1.0](https://github.com/Avunu/rakazo-nix/compare/v1.0.1...v1.1.0) (2026-12-24)


### Features

* a public binary cache at cache.avunu.io/rakazo-nix ([#26](https://github.com/Avunu/rakazo-nix/issues/26)) ([9975446](https://github.com/Avunu/rakazo-nix/commit/997544603451d52b3b2c176f2000c5176b551263))
* **server:** sign-in through an OpenID Connect provider ([#27](https://github.com/Avunu/rakazo-nix/issues/27)) ([3c54090](https://github.com/Avunu/rakazo-nix/commit/3c5409041564852a8b396067a17df5ced44ff4e1))


### Bug Fixes

* **deps:** bump the github-actions group with 5 updates ([#25](https://github.com/Avunu/rakazo-nix/issues/25)) ([499f01f](https://github.com/Avunu/rakazo-nix/commit/499f01f1feb01658a9f7c7e6e9bef068e1d233ed))

## [1.0.1](https://github.com/Avunu/rakazo-nix/compare/v1.0.0...v1.0.1) (2026-12-22)


### Bug Fixes

* **deps:** bump googleapis/release-please-action ([#24](https://github.com/Avunu/rakazo-nix/issues/24)) ([5ecf472](https://github.com/Avunu/rakazo-nix/commit/5ecf4726f472f3594c3b1fd78169f4fa5c5c75c6))
* **deps:** bump https://github.com/astral-sh/ruff-pre-commit ([#17](https://github.com/Avunu/rakazo-nix/issues/17)) ([daf17f0](https://github.com/Avunu/rakazo-nix/commit/daf17f09e868e8c57cba4803b68ed21f1661ecd2))
* **deps:** bump nixpkgs from `c555305` to `f13cc22` in the nix group ([#18](https://github.com/Avunu/rakazo-nix/issues/18)) ([2a33c93](https://github.com/Avunu/rakazo-nix/commit/2a33c93c4301061f6d722a72abfe08e54e712cfa))
* **deps:** bump the github-actions group with 5 updates ([#22](https://github.com/Avunu/rakazo-nix/issues/22)) ([c45e66c](https://github.com/Avunu/rakazo-nix/commit/c45e66c4c442e036f04787a788fd855e75f33aa8))
* **deps:** bump the nix group with 2 updates ([#21](https://github.com/Avunu/rakazo-nix/issues/21)) ([9b75eec](https://github.com/Avunu/rakazo-nix/commit/9b75eecc0ad04332ec81a40d8b0d7a2daa87617b))

## 1.0.0 (2026-12-17)


### Features

* restructure into development, desktop and server modules ([#1](https://github.com/Avunu/nixos-rakazo/issues/1)) ([c09432c](https://github.com/Avunu/nixos-rakazo/commit/c09432c25f95f03ce1a0ef21c221238fcea75642))
* **web:** serve the web UI on a unix socket systemd creates ([#6](https://github.com/Avunu/nixos-rakazo/issues/6)) ([084ad29](https://github.com/Avunu/nixos-rakazo/commit/084ad29cdb5cc89d533399d33b07a7abdc53d263))


### Bug Fixes

* **deps:** bump googleapis/release-please-action ([#9](https://github.com/Avunu/nixos-rakazo/issues/9)) ([7b17973](https://github.com/Avunu/nixos-rakazo/commit/7b17973d6b03ef22f73876e1dbb110223180a946))
* **deps:** bump nixpkgs from `31ecbac` to `c555305` in the nix group ([#2](https://github.com/Avunu/nixos-rakazo/issues/2)) ([4c07330](https://github.com/Avunu/nixos-rakazo/commit/4c073306a9da94748051f4c472b1d259edd8617d))
* **docs:** quote a front matter description that was not valid YAML ([#3](https://github.com/Avunu/nixos-rakazo/issues/3)) ([618c76c](https://github.com/Avunu/nixos-rakazo/commit/618c76c1709cbb9d4a8337fb1310fa48ba41ba41))
* **incus:** backport upstream's exec end-frame fix; clearer Incus test failures ([#16](https://github.com/Avunu/nixos-rakazo/issues/16)) ([01b13e7](https://github.com/Avunu/nixos-rakazo/commit/01b13e7e61e99226e1b757104194eed9d0454aa6))
