#!/usr/bin/env bash
# Run by computer-image.yml in a checkout of main: publishes the bot computer image with Nix if
# image-lock.json does not name the one this commit makes, then pushes the changed lock to
# update/computer-image-<tag> and opens a pull request.
set -euo pipefail

nix run .#computer-image-publish
if [ -z "$(git status --porcelain)" ]; then
  echo "the lock names the current image"
  exit 0
fi

tag=$(jq -re '.images["computer-nix"].tag' image-lock.json)
branch=update/computer-image-$tag

if git ls-remote --exit-code --heads origin "$branch" >/dev/null; then
  echo "$branch is already pushed; leaving it as it is"
  exit 0
fi

title="fix(incus): use the bot computer image $tag"
git switch -c "$branch"
git add image-lock.json
git -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
  commit -m "$title"
git push origin "$branch"

gh pr create --base main --head "$branch" --title "$title" --body "\`computer-image-publish\` built and pushed the bot computer image with Nix. Hosts with \`computers.nix.enable\` start computers from it once this is merged and released."

for workflow in check.yml pr-policy.yml; do
  gh workflow run "$workflow" --ref "$branch"
done
