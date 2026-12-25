# Runs update-hooks/pnpm against a fake GitHub and npm: it writes the version upstream names
# with npm's hash for it, and writes nothing when either is missing.
{
  runCommand,
  writeShellScriptBin,
  jq,
}:
let
  fakeCurl = writeShellScriptBin "curl" ''
    for arg in "$@"; do
      case $arg in https://*) url=$arg ;; esac
    done
    case $url in
      */rakazo/plain/package.json) echo '{"packageManager":"pnpm@1.2.3"}' ;;
      */rakazo/corepack/package.json) echo '{"packageManager":"pnpm@1.2.3+sha512.abc"}' ;;
      */rakazo/yarn/package.json) echo '{"packageManager":"yarn@4.0.0"}' ;;
      */rakazo/unpublished/package.json) echo '{"packageManager":"pnpm@9.9.9"}' ;;
      */@pnpm/exe.linux-x64/1.2.3) echo '{"dist":{"integrity":"sha512-fake=="}}' ;;
      *) echo "fake curl: unexpected $url" >&2; exit 22 ;;
    esac
  '';
in
runCommand "rakazo-pnpm-pin-hook"
  {
    nativeBuildInputs = [
      fakeCurl
      jq
    ];
  }
  ''
    hook() { RAKAZO_REV=$1 RAKAZO_FLAKE_DIR=$PWD bash ${../update-hooks/pnpm}; }
    test -x ${../update-hooks/pnpm}

    for rev in plain corepack; do
      rm -rf pins
      hook "$rev"
      jq -e '. == {version: "1.2.3", hash: "sha512-fake=="}' pins/pnpm.json
    done
    cp pins/pnpm.json before.json
    for rev in yarn unpublished missing; do
      if hook "$rev"; then echo "$rev: must fail"; exit 1; fi
      cmp before.json pins/pnpm.json
    done
    touch $out
  ''
