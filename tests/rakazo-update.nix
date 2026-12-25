# Runs rakazo-update against a fake GitHub, registry and nix, on copies of this repo's
# own flake.nix, flake.lock and image-lock.json: the three must move together, and a
# refusal must leave every file as it was.
{
  runCommand,
  writeShellScriptBin,
  rakazo-update,
  jq,
}:
let
  # Releases, newest first: v9.9.9 is commit "9...9", v9.9.8 is "8...8". With
  # FAKE_UNPUBLISHED the named commit has no images.
  fakeCurl = writeShellScriptBin "curl" ''
    url=""
    for arg in "$@"; do
      case $arg in https://*) url=$arg ;; esac
    done
    nines=9999999999999999999999999999999999999999
    eights=8888888888888888888888888888888888888888
    case $url in
      */token*) echo '{"token":"t"}' ;;
      */manifests/sha-*)
        if [ "''${url##*/sha-}" = "''${FAKE_UNPUBLISHED:-}" ]; then
          echo 'status: 404'
        else
          printf 'docker-content-digest: sha256:%064d\nstatus: 200\n' 1
        fi
        ;;
      # The first tag is hostile: valid as a git ref, and it would end the URL in flake.nix.
      */releases*) echo '[{"tag_name":"v9.9.10\";inputs.x.url=\"github:evil/x"},{"tag_name":"v10.0.0-rc1","prerelease":true},{"tag_name":"v9.9.9"},{"tag_name":"v9.9.8"}]' ;;
      */commits/v9.9.10*) echo "{\"sha\":\"$nines\"}" ;;
      */commits/v9.9.9 | */commits/999*) echo "{\"sha\":\"$nines\"}" ;;
      */commits/v9.9.8 | */commits/888*) echo "{\"sha\":\"$eights\"}" ;;
      */compare/*) echo "{\"status\":\"''${FAKE_COMPARE:-ahead}\"}" ;;
      *) echo "fake curl: unexpected $url" >&2; exit 1 ;;
    esac
  '';

  fakeNix = writeShellScriptBin "nix" ''
    shift 2 # --extra-experimental-features ...
    case "$1 $2" in
      "flake prefetch")
        rev=''${3##*/}
        echo "{\"hash\":\"sha256-new\",\"storePath\":\"$PWD/upstream\",\"locked\":{\"lastModified\":1,\"owner\":\"elie222\",\"repo\":\"rakazo\",\"rev\":\"$rev\",\"type\":\"github\"}}"
        ;;
      "build -L")
        [ -z "''${FAKE_BROKEN:-}" ] || { echo 'error: no space left' >&2; exit 1; }
        if [ -n "''${FAKE_DRIFT:-}" ]; then
          echo 'compose-drift> api: environment.NEW is new upstream' >&2
          echo '       > api: environment.NEW is new upstream' >&2
          exit 1
        fi
        ;;
      "build --impure") echo 'got: sha256-fakeimagehash=' >&2; exit 1 ;;
      *) echo "fake nix: unexpected $*" >&2; exit 1 ;;
    esac
  '';

  update = rakazo-update.override {
    curl = fakeCurl;
    nix = fakeNix;
  };
in
runCommand "rakazo-update-test"
  {
    nativeBuildInputs = [
      update
      jq
    ];
  }
  ''
    failed() { echo "FAILED: $*"; exit 1; }
    nines=9999999999999999999999999999999999999999
    eights=8888888888888888888888888888888888888888

    mkdir upstream
    mkdir -p upstream/infra/compose
    cat >upstream/infra/compose/docker-compose.images.yml <<YML
    x-app: &app
      SHARED:
    services:
      postgres:
        image: postgres:16@sha256:$(printf '%064d' 2)
      api:
        image: app
        environment:
          <<: *app
          LITERAL: "1"
          DEFAULTED: \''${DEFAULTED:-on}
          EMPTY: \''${EMPTY:-}
          SECRET: \''${SECRET:?}
          API_ONLY:
      brand-new:
        image: app
        environment:
          NEW:
    YML

    fresh() {
      rm -rf repo
      mkdir -p repo/pins
      cp ${../flake.nix} repo/flake.nix
      cp ${../flake.lock} repo/flake.lock
      cp ${../image-lock.json} repo/image-lock.json
      echo old >repo/pins/example
      echo '{"api":["GONE","SHARED"],"dropped":["KEPT"]}' >repo/pins/compose-passthrough.json
      chmod -R u+w repo
      keep
    }
    keep() {
      rm -rf before
      cp -a repo before
    }
    unchanged() { diff -r before repo || failed "$1: files changed"; }
    # agree <flake.nix ref> <lock kind: ref|rev> <commit>: the three files name one pin.
    agree() {
      grep -qF "url = \"github:elie222/rakazo/$1\";" repo/flake.nix || failed "flake.nix does not name $1"
      node=$(jq -c '.nodes[.nodes.root.inputs.rakazo]' repo/flake.lock)
      [ "$(jq -r ".original.$2" <<<"$node")" = "$1" ] || failed "flake.lock original is not $2 $1"
      [ "$(jq '.original | has("ref") and has("rev")' <<<"$node")" = false ] || failed "flake.lock original has both"
      [ "$(jq -r .locked.rev <<<"$node")" = "$3" ] || failed "flake.lock is not locked at $3"
      [ "$(jq -r .rev repo/image-lock.json)" = "$3" ] || failed "image-lock.json rev is not $3"
      [ "$(jq -r .images.computer.tag repo/image-lock.json)" = "sha-$3" ] || failed "computer tag"
      [ "$(grep -c 'url = "github:' repo/flake.nix)" = "$(grep -c 'url = "github:' ${../flake.nix})" ] ||
        failed "another input was rewritten"
    }

    fresh
    rakazo-update --flake-dir repo
    agree v9.9.9 ref "$nines"
    [ "$(jq -r .version repo/image-lock.json)" = 9.9.9 ] || failed "no version"
    jq -e '. == {api: ["API_ONLY", "EMPTY", "SHARED"], dropped: ["KEPT"]}' repo/pins/compose-passthrough.json ||
      failed "the passed-through variables do not follow the Compose file"
    rakazo-update --flake-dir repo | grep -q 'Nothing to do' || failed "a second run must do nothing"

    # A tag that is not a plain version is passed over (the hostile one is newest), and
    # naming one is refused; flake.nix is never written with it.
    fresh
    if rakazo-update --flake-dir repo 'v9.9.10";inputs.x.url="github:evil/x' 2>err; then
      failed "a hostile tag must be refused"
    fi
    unchanged hostile-tag

    # A named commit is written as a commit, with no release version.
    rakazo-update --flake-dir repo 888
    agree "$eights" rev "$eights"
    [ "$(jq 'has("version")' repo/image-lock.json)" = false ] || failed "a commit has no version"

    # A release without images is passed over.
    fresh
    FAKE_UNPUBLISHED=$nines rakazo-update --flake-dir repo
    agree v9.9.8 ref "$eights"

    # Never backwards unless asked.
    fresh
    FAKE_COMPARE=behind rakazo-update --flake-dir repo | grep -q 'ahead of the newest release' ||
      failed "expected the downgrade to be skipped"
    unchanged downgrade

    fresh
    rakazo-update --flake-dir repo --dry-run
    unchanged dry-run

    fresh
    if FAKE_DRIFT=1 rakazo-update --flake-dir repo 2>err; then failed "drift must refuse"; fi
    grep -q 'environment.NEW' err || failed "drift report missing"
    unchanged drift

    # With --drift-report the pin moves and the difference is in the file, once.
    FAKE_DRIFT=1 rakazo-update --flake-dir repo --drift-report drift.txt || failed "drift with a report must go on"
    agree v9.9.9 ref "$nines"
    [ "$(cat drift.txt)" = 'api: environment.NEW is new upstream' ] || failed "drift report: $(cat drift.txt)"
    fresh
    rakazo-update --flake-dir repo --drift-report drift.txt
    [ ! -s drift.txt ] || failed "no drift must leave the report empty"
    # Any other failure of the check is not drift.
    fresh
    if FAKE_BROKEN=1 rakazo-update --flake-dir repo --drift-report drift.txt; then
      failed "a check that did not run must fail the update"
    fi
    unchanged broken-check

    # Hooks see the new pin; one that fails undoes everything, pins/ included.
    fresh
    mkdir repo/update-hooks
    cat >repo/update-hooks/example <<'HOOK'
    #!/bin/sh
    echo "$RAKAZO_VERSION $RAKAZO_REV" >"$RAKAZO_FLAKE_DIR/pins/example"
    HOOK
    sed -i 's/^ *//' repo/update-hooks/example
    patchShebangs repo/update-hooks
    chmod +x repo/update-hooks/example
    keep
    rakazo-update --flake-dir repo
    [ "$(cat repo/pins/example)" = "9.9.9 $nines" ] || failed "the hook did not run"
    rm -rf repo && cp -a before repo
    echo 'exit 1' >>repo/update-hooks/example
    keep
    if rakazo-update --flake-dir repo; then failed "a failing hook must fail the update"; fi
    unchanged failing-hook

    touch $out
  ''
