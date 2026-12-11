# Runs update-hooks/desktop against a fake GitHub and npm: it writes the pins from the
# published digests, leaves them alone for a plain commit, and writes nothing when the
# release isn't complete.
{
  runCommand,
  writeShellScriptBin,
  jq,
}:
let
  fakeCurl = writeShellScriptBin "curl" ''
    url=""
    for arg in "$@"; do
      case $arg in https://*) url=$arg ;; esac
    done
    case $url in
      */releases/tags/v9.9.9)
        printf '{"assets":[{"name":"Rakazo-9.9.9.AppImage.sig","digest":"sha256:%064d"},{"name":"Rakazo-9.9.9.AppImage","digest":"sha256:%s"}]}\n' 0 \
          393954bba486a6ce90120d2af2e9192b96cb5b28abd052321c442d37570461f6
        ;;
      */releases/tags/v9.9.8) echo '{"assets":[]}' ;;
      */abc/apps/cli/package.json) echo '{"version":"1.2.3"}' ;;
      */@rakazo/cli/1.2.3) echo '{"dist":{"integrity":"sha512-fake=="}}' ;;
      *) echo "fake curl: unexpected $url" >&2; exit 22 ;;
    esac
  '';
in
runCommand "rakazo-desktop-pins-hook"
  {
    nativeBuildInputs = [
      fakeCurl
      jq
    ];
  }
  ''
    hook() { RAKAZO_REV=abc RAKAZO_VERSION=$1 RAKAZO_FLAKE_DIR=$PWD bash ${../update-hooks/desktop}; }
    test -x ${../update-hooks/desktop}

    hook 9.9.9
    jq -e '. == {
      version: "9.9.9",
      appimage: {hash: "sha256-OTlUu6SGps6QEg0q8ukZK5bLWyir0FIyHEQtN1cEYfY="},
      cli: {version: "1.2.3", hash: "sha512-fake=="}
    }' pins/desktop.json
    cp pins/desktop.json before.json

    hook ""
    cmp before.json pins/desktop.json

    # `!` alone would not stop the build if the hook succeeded.
    if hook 9.9.8 2>log; then exit 1; fi
    grep -F 'no Rakazo-9.9.8.AppImage' log
    if hook 9.9.7; then exit 1; fi
    cmp before.json pins/desktop.json
    touch $out
  ''
