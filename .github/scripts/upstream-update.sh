#!/usr/bin/env bash
# Run by upstream-update.yml in a checkout of main: runs `rakazo-update` and, if it moved
# the pin, pushes the result to update/rakazo-<ref> and opens a pull request. It leaves a
# branch that already exists alone, so a person's commits on it are never overwritten.
set -euo pipefail

nix run .#rakazo-update
if [ -z "$(git status --porcelain)" ]; then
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
branch=update/rakazo-$name

if git ls-remote --exit-code --heads origin "$branch" >/dev/null; then
  echo "$branch is already pushed; leaving it as it is"
  exit 0
fi

# The bot computer image with Nix is built on upstream's, so a new release needs a new one. It
# is pushed first and the lock names its digest in this same commit; until the pull request
# merges, nothing uses it. Before the first one is published (computer-image.yml), skip it.
if jq -e '.images["computer-nix"]' image-lock.json >/dev/null; then
  nix run .#computer-image-publish
fi

title="fix(deps): move the upstream pin to Rakazo $name"
git switch -c "$branch"
git add -A
git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
  commit -m "$title"
git push origin "$branch"

gh pr create --base main --head "$branch" --title "$title" --body "\`rakazo-update\` moved the pin to [Rakazo \`$name\`](https://github.com/elie222/rakazo/tree/$ref).

Upstream's database migrations are one-way. Read the release notes before merging, and back up
before rebuilding a host (docs/reference/operations.md)."

for workflow in check.yml pr-policy.yml; do
  gh workflow run "$workflow" --ref "$branch"
done
