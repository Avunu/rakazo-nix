# rakazo-nix-tools

`rakazo-nix policy`: the commit and pull request rules of this repository, from
[python-devops-nix](https://github.com/Avunu/python-devops-nix)'s standards-core.

```sh
nix run .#rakazo-nix-tools -- policy --commit-msg-file .git/COMMIT_EDITMSG --major-free
```

The other commands of this flake (`rakazo-check`, `rakazo-update`, `rakazo-secrets`) are
shell programs in `pkgs/`.
