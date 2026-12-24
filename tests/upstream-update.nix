# Runs upstream-update.yml's script on real git repositories, with a fake `nix run
# .#rakazo-update` and a fake gh: no change opens nothing, a move opens one pull request
# with the checks dispatched, and a branch already pushed is left alone. Once the lock names a
# bot computer image with Nix, the same commit has the new release's. computer-image.yml's
# script, which publishes that image between releases, is run the same way.
{
  runCommand,
  writeShellScriptBin,
  git,
  jq,
}:
let
  # Stands in for `nix run .#rakazo-update`, which moves image-lock.json to $FAKE_LOCK, and for
  # `nix run .#computer-image-publish`, which names the image $FAKE_IMAGE in it.
  fakeNix = writeShellScriptBin "nix" ''
    case "$*" in
      "run .#rakazo-update")
        [ -z "''${FAKE_REFUSE:-}" ] || { echo "rakazo-update: refusing to move" >&2; exit 1; }
        [ -z "''${FAKE_LOCK:-}" ] || echo "$FAKE_LOCK" >image-lock.json
        ;;
      "run .#computer-image-publish")
        [ -n "''${FAKE_IMAGE:-}" ] || { echo "computer-image-publish: not public" >&2; exit 1; }
        lock=$(jq -c --arg tag "$FAKE_IMAGE" '.images["computer-nix"].tag = $tag' image-lock.json)
        echo "$lock" >image-lock.json
        ;;
      *) echo "fake nix: unexpected $*" >&2; exit 1 ;;
    esac
  '';
  fakeGh = writeShellScriptBin "gh" ''
    printf '%s\n' "$*" >>"$GH_LOG"
  '';
in
runCommand "upstream-update-test"
  {
    nativeBuildInputs = [
      fakeNix
      fakeGh
      git
      jq
    ];
  }
  ''
    failed() { echo "FAILED: $*"; exit 1; }
    export HOME=$TMPDIR GIT_CONFIG_NOSYSTEM=1 GH_LOG=$TMPDIR/gh.log
    export GIT_AUTHOR_NAME=alice GIT_AUTHOR_EMAIL=alice@example.com
    export GIT_COMMITTER_NAME=alice GIT_COMMITTER_EMAIL=alice@example.com
    script=${../.github/scripts/upstream-update.sh}

    git init -q --bare -b main origin.git
    git clone -q origin.git work 2>/dev/null
    echo '{"rev":"1111111111111111111111111111111111111111","version":"1.0.0"}' >work/image-lock.json
    git -C work add -A
    git -C work commit -qm "chore: start"
    git -C work push -q origin main

    # run <env...>: the script in a fresh checkout of main.
    run() {
      rm -rf checkout "$GH_LOG"
      touch "$GH_LOG"
      git clone -q origin.git checkout
      (cd checkout && env "$@" bash "$script")
    }
    branches() { git -C origin.git for-each-ref --format='%(refname:short)' refs/heads | tr '\n' ' '; }

    run
    [ "$(branches)" = "main " ] || failed "no change: pushed $(branches)"
    [ ! -s "$GH_LOG" ] || failed "no change: called gh"

    if run FAKE_REFUSE=1; then failed "a refused update must fail the run"; fi
    [ "$(branches)" = "main " ] || failed "refused: pushed $(branches)"

    new='{"rev":"2222222222222222222222222222222222222222","version":"2.0.0"}'
    run FAKE_LOCK="$new"
    [ "$(branches)" = "main update/rakazo-v2.0.0 " ] || failed "release: branches are $(branches)"
    [ "$(git -C origin.git log -1 --format=%s update/rakazo-v2.0.0)" = "fix(deps): move the upstream pin to Rakazo v2.0.0" ] ||
      failed "release: wrong commit subject"
    [ "$(git -C origin.git show update/rakazo-v2.0.0:image-lock.json)" = "$new" ] || failed "release: wrong content"
    grep -q '^pr create --base main --head update/rakazo-v2.0.0 ' "$GH_LOG" || failed "release: no pull request"
    grep -qx 'workflow run check.yml --ref update/rakazo-v2.0.0' "$GH_LOG" || failed "release: check not dispatched"
    grep -qx 'workflow run pr-policy.yml --ref update/rakazo-v2.0.0' "$GH_LOG" || failed "release: policy not dispatched"

    before=$(git -C origin.git rev-parse update/rakazo-v2.0.0)
    run FAKE_LOCK="$new"
    [ "$(git -C origin.git rev-parse update/rakazo-v2.0.0)" = "$before" ] || failed "rerun: the branch moved"
    [ ! -s "$GH_LOG" ] || failed "rerun: called gh"

    # A pin at a plain commit is named by it.
    run FAKE_LOCK='{"rev":"3333333333333333333333333333333333333333"}'
    case "$(branches)" in
      *"update/rakazo-333333333333 "*) ;;
      *) failed "commit: branches are $(branches)" ;;
    esac

    # The image with Nix: in the same commit as the release, and no pull request without it.
    with='{"rev":"4444444444444444444444444444444444444444","version":"4.0.0","images":{"computer-nix":{"tag":"old"}}}'
    if run FAKE_LOCK="$with"; then failed "an image that was not published must fail the run"; fi
    case "$(branches)" in *v4.0.0*) failed "image: pushed without it" ;; esac
    run FAKE_LOCK="$with" FAKE_IMAGE=4.0.0-new
    [ "$(git -C origin.git show update/rakazo-v4.0.0:image-lock.json | jq -r '.images["computer-nix"].tag')" = 4.0.0-new ] ||
      failed "image: the release's commit does not name it"

    # computer-image.yml's script: a changed image opens one pull request, an unchanged one none.
    script=${../.github/scripts/computer-image.sh}
    run FAKE_IMAGE=1.0.0-abc
    [ "$(git -C origin.git show update/computer-image-1.0.0-abc:image-lock.json | jq -r '.images["computer-nix"].tag')" = 1.0.0-abc ] ||
      failed "publish: the branch does not name the image"
    grep -q '^pr create --base main --head update/computer-image-1.0.0-abc ' "$GH_LOG" || failed "publish: no pull request"
    grep -qx 'workflow run check.yml --ref update/computer-image-1.0.0-abc' "$GH_LOG" || failed "publish: check not dispatched"
    git -C origin.git update-ref refs/heads/main update/computer-image-1.0.0-abc
    before=$(branches)
    run FAKE_IMAGE=1.0.0-abc
    [ "$(branches)" = "$before" ] && [ ! -s "$GH_LOG" ] || failed "publish: an unchanged image opened a pull request"

    touch $out
  ''
