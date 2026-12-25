# Runs upstream-update.yml's script on real git repositories, with a fake `nix run
# .#rakazo-update` and a fake gh that keeps the pull requests in a file: one pull request
# follows upstream, a person's commits on it stay, and a difference with the manifest makes it
# a draft.
{
  runCommand,
  writeShellScriptBin,
  git,
  jq,
}:
let
  # Stands in for `nix run .#rakazo-update`, which moves image-lock.json to $FAKE_LOCK.
  fakeNix = writeShellScriptBin "nix" ''
    case "$*" in
      "run .#rakazo-update -- --drift-report "*)
        [ -z "''${FAKE_REFUSE:-}" ] || { echo "rakazo-update: refusing to move" >&2; exit 1; }
        [ -z "''${FAKE_LOCK:-}" ] || echo "$FAKE_LOCK" >image-lock.json
        [ -z "''${FAKE_DRIFT:-}" ] || echo "$FAKE_DRIFT" >"$5"
        ;;
      *) echo "fake nix: unexpected $*" >&2; exit 1 ;;
    esac
  '';
  # $PRS: [{number, state, isDraft, headRefOid, title, body}], newest first.
  fakeGh = writeShellScriptBin "gh" ''
    set -euo pipefail
    printf '%s\n' "$*" >>"$GH_LOG"
    head=$(git ls-remote origin refs/heads/update/rakazo | cut -f 1)
    save() { jq "$@" "$PRS" >"$PRS.new" && mv "$PRS.new" "$PRS"; }
    verb="$1 $2"; shift 2
    number=""
    case "$verb" in "pr edit" | "pr ready") number=$1; shift ;; esac
    title="" body=/dev/null draft=false state=open filter=.
    while [ $# -gt 0 ]; do
      case $1 in
        --title) title=$2; shift 2 ;;
        --body-file) body=$2; shift 2 ;;
        --state) state=$2; shift 2 ;;
        --jq) filter=$2; shift 2 ;;
        --draft) draft=true; shift ;;
        --undo) draft=true; shift ;;
        *) shift ;;
      esac
    done
    case "$verb" in
      "pr list")
        jq -r --arg s "$state" --arg h "$head" '
          map(if .state == "open" then .headRefOid = $h else . end | select($s == "all" or .state == $s))
          | '"$filter" "$PRS" ;;
      "pr create")
        [ -z "''${FAKE_CREATE_FAILS:-}" ] || exit 1
        save --arg t "$title" --rawfile b "$body" --argjson d "$draft" \
          '[{number: (length + 1), state: "open", isDraft: $d, title: $t, body: $b}] + .' ;;
      "pr edit")
        save --argjson n "$number" --arg t "$title" --rawfile b "$body" \
          'map(if .number == $n then .title = $t | .body = $b else . end)' ;;
      "pr ready") save --argjson n "$number" --argjson d "$draft" 'map(if .number == $n then .isDraft = $d else . end)' ;;
      "workflow run") ;;
      *) echo "fake gh: unexpected $verb" >&2; exit 1 ;;
    esac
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
    failed() { echo "FAILED: $*"; cat "$PRS"; exit 1; }
    export HOME=$TMPDIR GIT_CONFIG_NOSYSTEM=1 GH_LOG=$TMPDIR/gh.log PRS=$TMPDIR/prs.json
    export GIT_AUTHOR_NAME=alice GIT_AUTHOR_EMAIL=alice@example.com
    export GIT_COMMITTER_NAME=alice GIT_COMMITTER_EMAIL=alice@example.com
    script=${../.github/scripts/upstream-update.sh}
    branch=update/rakazo
    echo '[]' >"$PRS"

    git init -q --bare -b main origin.git
    git clone -q origin.git work 2>/dev/null
    commit() { git -C work add -A && git -C work commit -qm "$1" && git -C work push -q origin HEAD; }
    git -C work switch -qC main
    echo '{"rev":"1111111111111111111111111111111111111111","version":"1.0.0"}' >work/image-lock.json
    commit "chore: start"

    # run <env...>: the script in a fresh checkout of main.
    run() {
      rm -rf checkout "$GH_LOG"
      touch "$GH_LOG"
      git clone -q origin.git checkout
      (cd checkout && env "$@" bash "$script")
    }
    lock() { printf '{"rev":"%040d","version":"%s"}' "$1" "$2"; }
    tip() { git -C origin.git rev-parse -q --verify "refs/heads/$branch" || true; }
    ahead() { git -C origin.git rev-list --count "main..$branch"; }
    pr() { jq -e "$1" "$PRS" >/dev/null || failed "$2"; }
    dispatched() { [ "$(grep -c "^workflow run .* --ref $branch$" "$GH_LOG" || true)" = "$1" ] || failed "$2: dispatched"; }

    run
    [ -z "$(tip)" ] || failed "no change: pushed"
    [ ! -s "$GH_LOG" ] || failed "no change: called gh"

    if run FAKE_REFUSE=1; then failed "a refused update must fail the run"; fi
    [ -z "$(tip)" ] || failed "refused: pushed"

    # A run that ends after the push is taken up by the next one.
    if run FAKE_LOCK="$(lock 2 2.0.0)" FAKE_CREATE_FAILS=1; then failed "a failing gh must fail the run"; fi
    before=$(tip)
    run FAKE_LOCK="$(lock 2 2.0.0)"
    [ "$(tip)" = "$before" ] || failed "taken up: the branch moved"
    [ "$(git -C origin.git log -1 --format=%s $branch)" = "fix(deps): move the upstream pin to Rakazo v2.0.0" ] ||
      failed "release: wrong commit subject"
    [ "$(git -C origin.git show $branch:image-lock.json)" = "$(lock 2 2.0.0)" ] || failed "release: wrong content"
    pr 'length == 1 and (.[0] | .isDraft == false and (.title | endswith("v2.0.0")) and (.body | contains("To do") | not))' \
      "release: wrong pull request"
    dispatched 2 release

    run FAKE_LOCK="$(lock 2 2.0.0)"
    [ "$(tip)" = "$before" ] || failed "rerun: the branch moved"
    dispatched 0 rerun

    # main moves: the same update again, on top of it.
    git -C work switch -q main && echo x >work/other && commit "chore: other"
    run FAKE_LOCK="$(lock 2 2.0.0)"
    [ "$(ahead)" = 1 ] && git -C origin.git merge-base --is-ancestor main $branch || failed "main moved: not made again from it"

    # The next release replaces it, in the same pull request; a difference makes it a draft.
    run FAKE_LOCK="$(lock 3 3.0.0)" FAKE_DRIFT='api: image differs'
    [ "$(ahead)" = 1 ] || failed "next release: not one commit"
    pr 'length == 1 and (.[0] | .isDraft and (.title | endswith("v3.0.0")) and (.body | contains("api: image differs")))' \
      "drift: wrong pull request"
    dispatched 2 drift
    # One that has none is ready again.
    run FAKE_LOCK="$(lock 4 4.0.0)"
    pr 'length == 1 and (.[0].isDraft | not)' "no drift: still a draft"

    # A person's commit stays, and the next release goes on top.
    git -C work fetch -q && git -C work switch -qC $branch origin/$branch
    echo fixed >work/manifest && commit "fix: the manifest"
    person=$(tip)
    git -C work switch -q main && echo y >work/other && commit "chore: another"
    run FAKE_LOCK="$(lock 4 4.0.0)"
    [ "$(tip)" = "$person" ] || failed "person: the branch moved with nothing new"
    run FAKE_LOCK="$(lock 5 5.0.0)"
    [ "$(git -C origin.git rev-parse $branch^)" = "$person" ] || failed "person: not on top of their commit"
    [ "$(git -C origin.git show $branch:manifest)" = fixed ] || failed "person: their change is gone"
    pr 'length == 1 and (.[0].title | endswith("v5.0.0"))' "person: wrong pull request"

    # Squashed into main with the branch left behind: the next one starts from main.
    jq --arg h "$(tip)" 'map(.state = "merged" | .headRefOid = $h)' "$PRS" >p && mv p "$PRS"
    git -C work switch -q main && git -C work fetch -q && git -C work checkout -q origin/$branch -- manifest image-lock.json
    commit "fix(deps): squashed"
    run FAKE_LOCK="$(lock 5 5.0.0)"
    pr 'length == 1' "merged: opened again for the same release"
    run FAKE_LOCK="$(lock 6 6.0.0)"
    [ "$(ahead)" = 1 ] || failed "merged: not made from main"
    pr 'map(.state) == ["open", "merged"]' "merged: the next release opens none"

    # Closing the pull request is an answer for that release, not for the next.
    git -C origin.git update-ref -d refs/heads/$branch
    echo '[]' >"$PRS"
    run FAKE_LOCK="$(lock 6 6.0.0)"
    jq --arg h "$(tip)" 'map(.state = "closed" | .headRefOid = $h)' "$PRS" >p && mv p "$PRS"
    run FAKE_LOCK="$(lock 6 6.0.0)"
    pr 'length == 1' "closed: opened again for the same release"
    run FAKE_LOCK="$(lock 7 7.0.0)"
    pr 'map(.state) == ["open", "closed"]' "closed: the next release opens none"

    # A pin at a plain commit is named by it.
    run FAKE_LOCK='{"rev":"3333333333333333333333333333333333333333"}'
    pr '.[0].title | endswith("Rakazo 333333333333")' "commit: wrong title"

    touch $out
  ''
