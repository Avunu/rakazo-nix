#!/usr/bin/env bash
# Run by upstream-update.yml in a full clone of main: runs `rakazo-update` and keeps one pull
# request, from the branch update/rakazo, at what it gives.
#
# While only this script has committed to the branch, each run makes it again from main. Once a
# person has (a manifest change, a patch rebased), the branch is theirs: later releases go on top
# as one more commit, and nothing is ever force-pushed over them.
#
# A Compose file that no longer matches lib/manifest.nix does not stop the update. The pull
# request is opened as a draft that lists the difference.
set -euo pipefail

branch=update/rakazo
bot_name='github-actions[bot]'
bot_email='41898282+github-actions[bot]@users.noreply.github.com'

# pr_of <jq filter>: the open pull request's field, or nothing.
pr_of() {
  gh pr list --head "$branch" --base main --state open --json number,isDraft --jq "$1"
}

# tip_has_pr <state>: whether a pull request in that state ends at the branch's tip.
tip_has_pr() {
  gh pr list --head "$branch" --base main --state "$1" --json headRefOid --jq "any(.headRefOid == \"$tip\")"
}

main() {
  local base tip="" theirs="" drift body title name ref rev version number

  base=$(git rev-parse HEAD)
  if git fetch --quiet origin "+refs/heads/$branch:refs/remotes/origin/$branch" 2>/dev/null; then
    tip=$(git rev-parse "origin/$branch")
    theirs=$(git log --format=%ae "$base..$tip" | grep -vxF "$bot_email" || true)
    # Squashed into main, and the branch left behind: there is nothing on it to keep.
    if [ -n "$theirs" ] && [ "$(tip_has_pr merged)" = true ]; then theirs=""; fi
  fi
  if [ -n "$theirs" ]; then
    echo "$branch has commits by a person: adding to it"
    git switch --quiet -C "$branch" "$tip"
  else
    git switch --quiet -C "$branch" "$base"
  fi

  drift=$(mktemp)
  body=$(mktemp)
  nix run .#rakazo-update -- --drift-report "$drift"
  git add -A
  if git diff --cached --quiet; then
    echo "the pin is current"
    exit 0
  fi

  rev=$(jq -re .rev image-lock.json)
  version=$(jq -r '.version // empty' image-lock.json)
  if [ -n "$version" ]; then
    name=v$version ref=v$version
  else
    name=${rev:0:12} ref=$rev
  fi
  title="fix(deps): move the upstream pin to Rakazo $name"

  number=$(pr_of '.[0].number // empty')
  if [ -z "$theirs" ] && [ -n "$tip" ] && git diff --cached --quiet "$tip"; then
    # The same update as last time. Without an open pull request, either someone closed it, which
    # is an answer, or the last run ended before it could open one.
    if [ -n "$number" ] || [ "$(tip_has_pr all)" = true ]; then
      echo "$branch is already at Rakazo $name"
      exit 0
    fi
  else
    GIT_AUTHOR_NAME=$bot_name GIT_AUTHOR_EMAIL=$bot_email \
      GIT_COMMITTER_NAME=$bot_name GIT_COMMITTER_EMAIL=$bot_email \
      git commit --quiet -m "$title"
    if [ -n "$theirs" ] || [ -z "$tip" ]; then
      git push origin "$branch"
    else
      # Refused if the branch moved since it was read.
      git push --force-with-lease="$branch:$tip" origin "$branch"
    fi
  fi

  {
    echo "\`rakazo-update\` moved the pin to [Rakazo \`$name\`](https://github.com/elie222/rakazo/tree/$ref)."
    if [ -n "$version" ]; then
      echo "Release notes: https://github.com/elie222/rakazo/releases/tag/$ref"
    fi
    echo
    echo "Upstream's database migrations are one-way. Read the release notes before merging, and back up"
    echo "before rebuilding a host (docs/reference/operations.md)."
    echo
    if [ -s "$drift" ]; then
      echo "## To do: \`lib/manifest.nix\`"
      echo
      echo "Upstream's Compose file changed in ways the manifest does not have. Push the change to this"
      echo "branch (and to the module, if a new field needs wiring), then mark this ready for review."
      echo
      echo '~~~text'
      # GitHub refuses a body over 65536 characters.
      head -c 50000 "$drift"
      echo '~~~'
      echo
    fi
    echo "A newer release updates this pull request. Commits pushed to \`$branch\` are kept."
  } >"$body"

  if [ -n "$number" ]; then
    gh pr edit "$number" --title "$title" --body-file "$body"
    if [ -s "$drift" ] && [ "$(pr_of '.[0].isDraft')" = false ]; then
      gh pr ready "$number" --undo || echo "::warning::could not make #$number a draft"
    elif [ ! -s "$drift" ] && [ -z "$theirs" ] && [ "$(pr_of '.[0].isDraft')" = true ]; then
      # Drafted by an earlier release's difference, which this one does not have.
      gh pr ready "$number" || echo "::warning::could not mark #$number ready"
    fi
  else
    local draft=()
    if [ -s "$drift" ]; then draft=(--draft); fi
    gh pr create --base main --head "$branch" --title "$title" --body-file "$body" "${draft[@]}"
  fi

  # A GITHUB_TOKEN push raises no event.
  local workflow
  for workflow in check.yml pr-policy.yml; do
    gh workflow run "$workflow" --ref "$branch"
  done
}

# In a function, so that bash has read it all before `git switch` replaces this file.
main
exit
