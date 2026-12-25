{
  lib,
  writeShellApplication,
  compose-drift,
  coreutils,
  curl,
  gnugrep,
  gnused,
  git,
  jq,
  nix,
}:
writeShellApplication {
  name = "rakazo-update";
  runtimeInputs = [
    compose-drift
    coreutils
    curl
    gnugrep
    gnused
    git
    jq
    nix
  ];
  text = ''
    usage() {
      cat <<'EOF'
    Usage: rakazo-update [--flake-dir DIR] [--dry-run] [--drift-report FILE] [TAG|COMMIT]

    Run in a checkout of the rakazo-nix repo (default: the current directory).
    Moves the pinned upstream Rakazo: picks the newest upstream release whose
    images are published (or checks TAG or COMMIT), then writes flake.nix (the
    rakazo input), flake.lock and image-lock.json (the commit, the digests and the
    bot computer image's Nix hash). The server itself is built from the commit's
    pnpm lock, so moving the input moves it.

    Then every executable in update-hooks/ runs, with RAKAZO_REV, RAKAZO_VERSION
    (empty for a plain commit) and RAKAZO_FLAKE_DIR set, to move whatever else
    follows the pin. A hook writes only under pins/. The names of the variables each
    service passes through (pins/compose-passthrough.json) follow upstream's Compose
    file by themselves.

    If anything else in that file no longer matches lib/manifest.nix it refuses,
    prints the difference and puts every file back byte for byte. Any other
    failure does the same. It never commits, pushes or rebuilds, and needs no root.

    With --drift-report FILE it moves the pin all the same and writes the difference
    to FILE (empty when there is none), for someone to update the manifest on top of.
    The compose-drift check fails until they do.
    EOF
    }

    repo=elie222/rakazo
    registry=ghcr.io
    flake_dir=.
    dry_run=0
    drift_report=""
    target=""
    system=x86_64-linux

    while [ $# -gt 0 ]; do
      case $1 in
        --flake-dir) flake_dir=''${2:?--flake-dir needs a directory}; shift 2 ;;
        --dry-run) dry_run=1; shift ;;
        --drift-report) drift_report=''${2:?--drift-report needs a file}; shift 2 ;;
        -h | --help) usage; exit 0 ;;
        -*) usage >&2; exit 2 ;;
        *) target=$1; shift ;;
      esac
    done

    die() {
      echo "rakazo-update: $*" >&2
      exit 1
    }

    nix_() { nix --extra-experimental-features 'nix-command flakes' "$@"; }

    # registry_digest <image> <rev>: the digest the tag points at, or nothing
    # (exit 1) if the image isn't published. Dies on anything else.
    registry_digest() {
      local token headers code
      token=$(curl -fsS "https://$registry/token?scope=repository:$repo/$1:pull" | jq -r .token) ||
        die "could not reach $registry to check images; check the network and try again"
      headers=$(curl -sS --head \
        -H "Authorization: Bearer $token" \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
        -w 'status: %{http_code}\n' -o /dev/null -D - \
        "https://$registry/v2/$repo/$1/manifests/sha-$2") ||
        die "could not reach $registry to check images; check the network and try again"
      code=$(sed -n 's/^status: //p' <<<"$headers")
      case $code in
        200) tr -d '\r' <<<"$headers" | sed -n 's/^[Dd]ocker-[Cc]ontent-[Dd]igest: //p' ;;
        404) return 1 ;;
        *) die "$registry answered HTTP $code when checking $1:sha-$2" ;;
      esac
    }

    # Both images must be published: the app's digest is the drift check's reference.
    both_published() {
      registry_digest app "$1" >/dev/null && registry_digest computer "$1" >/dev/null
    }

    github() {
      curl -fsS -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$repo/$1"
    }

    lockfile=$flake_dir/image-lock.json
    flakelock=$flake_dir/flake.lock
    flakenix=$flake_dir/flake.nix
    [ -f "$lockfile" ] && [ -f "$flakelock" ] && [ -f "$flakenix" ] ||
      die "no flake.nix, flake.lock and image-lock.json in $flake_dir; run this in a checkout of the rakazo-nix repo"
    current=$(jq -re .rev "$lockfile") || die "$lockfile has no rev"
    input='url = "github:'$repo'/'
    [ "$(grep -cF "$input" "$flakenix")" = 1 ] ||
      die "$flakenix must name the rakazo input once, as $input<tag or commit>\";"

    # commit_of <tag or commit>: the full commit it names.
    commit_of() {
      github "commits/$1" 2>/dev/null | jq -re .sha
    }

    # What may be written into flake.nix: a plain release tag or a full commit. A tag
    # name is upstream's to choose and ends up in a sed replacement and a URL.
    valid_ref() {
      [[ $1 =~ ^v[0-9]+\.[0-9]+\.[0-9]+([.-][0-9A-Za-z.]+)?$ || $1 =~ ^[0-9a-f]{40}$ ]]
    }

    # ref is what flake.nix names: a release tag, or a full commit.
    ref="" version=""
    if [ -n "$target" ]; then
      full=$(commit_of "$target") ||
        die "can't find $target in $repo on GitHub (or GitHub is unreachable)"
      case $target in
        v[0-9]*) ref=$target version=''${target#v} ;;
        # Accept a short commit, but always write the full one.
        *) ref=$full ;;
      esac
      valid_ref "$ref" || die "$ref is not a release tag like v1.2.3 or a commit"
      target=$full
      if ! both_published "$target"; then
        die "the images for $ref aren't published yet (app:sha-$target and computer:sha-$target).
    Upstream publishes them 5 to 10 minutes after a merge, and a cancelled build never does.
    Try again in about 10 minutes, or run rakazo-update with no argument to pick the newest published release."
      fi
    else
      tags=$(github "releases?per_page=10" |
        jq -r '.[] | select((.draft or .prerelease) | not) | .tag_name') ||
        die "could not reach GitHub to list $repo releases"
      for tag in $tags; do
        if ! valid_ref "$tag"; then
          echo "rakazo-update: skipping the release tag '$tag', it is not like v1.2.3" >&2
          continue
        fi
        rev=$(commit_of "$tag") || die "can't find the commit of release $tag"
        if [ "$rev" = "$current" ] || both_published "$rev"; then
          ref=$tag version=''${tag#v} target=$rev
          break
        fi
        echo "rakazo-update: skipping $tag, its images aren't published (yet)" >&2
      done
      [ -n "$target" ] || die "none of the newest releases has published images; try again later"
      if [ "$target" != "$current" ]; then
        # The pin may be a commit newer than any release: never move it back unasked.
        relation=$(github "compare/$current...$target" | jq -r .status) ||
          die "could not compare $ref with the current pin"
        if [ "$relation" = behind ]; then
          echo "The pin ($current) is ahead of the newest release, $ref. Nothing to do."
          exit 0
        fi
      fi
    fi

    if [ "$target" = "$current" ] && grep -qF "$input$ref\"" "$flakenix"; then
      echo "Already at $ref ($current). Nothing to do."
      exit 0
    fi

    echo "current: $current"
    echo "new:     $target  ($ref, images published)"
    if [ "$dry_run" = 1 ]; then
      echo "Dry run: nothing changed."
      exit 0
    fi

    [ -z "$drift_report" ] || : >"$drift_report"

    # Put every file back, byte for byte, unless we reach the end. Written in
    # place so a read-only directory with writable files still works.
    snapshot=$(mktemp -d)
    cp -p "$lockfile" "$snapshot/image-lock.json"
    cp -p "$flakelock" "$snapshot/flake.lock"
    cp -p "$flakenix" "$snapshot/flake.nix"
    if [ -d "$flake_dir/pins" ]; then cp -a "$flake_dir/pins" "$snapshot/pins"; fi
    finished=0
    cleanup() {
      if [ "$finished" = 0 ]; then
        cat "$snapshot/image-lock.json" >"$lockfile"
        cat "$snapshot/flake.lock" >"$flakelock"
        cat "$snapshot/flake.nix" >"$flakenix"
        rm -rf "$flake_dir/pins"
        if [ -d "$snapshot/pins" ]; then cp -a "$snapshot/pins" "$flake_dir/pins"; fi
        echo "rakazo-update: failed; flake.nix, flake.lock, image-lock.json and pins/ are back as they were" >&2
      fi
      rm -rf "$snapshot"
    }
    trap cleanup EXIT
    trap 'exit 130' INT TERM HUP

    # 1. Move the rakazo input to the new commit: the URL in flake.nix, and both
    #    halves of its flake.lock entry. Moving the lock alone would not last: Nix
    #    re-locks an input whose URL disagrees with the lock, back to the old rev.
    fetched=$(nix_ flake prefetch "github:$repo/$target" --json) ||
      die "could not fetch $repo at $target"
    sed "s|\($input\)[^\"]*\"|\1$ref\"|" "$snapshot/flake.nix" >"$flakenix"
    kind=rev
    [ -z "$version" ] || kind=ref
    jq -S --argjson f "$fetched" --arg kind "$kind" --arg ref "$ref" '
      .nodes[.nodes.root.inputs.rakazo] |= (
        .locked = ($f.locked + {narHash: $f.hash})
        | .original |= (del(.rev, .ref) + {($kind): $ref}))' \
      "$snapshot/flake.lock" >"$flakelock"
    src=$(jq -r .storePath <<<"$fetched")

    # 2. The image lock. The bot computer image is run from its Nix hash. The app
    #    and Postgres digests are only references for the drift check: the server
    #    is built from source and Postgres is nixpkgs', so neither is fetched.
    app_digest=$(registry_digest app "$target")
    computer_digest=$(registry_digest computer "$target")
    compose=$src/infra/compose/docker-compose.images.yml
    pg=$(grep -oE 'postgres:[A-Za-z0-9._-]+@sha256:[0-9a-f]{64}' "$compose" | head -n 1) ||
      die "found no digest-pinned postgres image in upstream's Compose file at $target"
    pg_tag=''${pg%%@*}; pg_tag=''${pg_tag#postgres:}
    pg_digest=''${pg#*@}
    # write_lock <computer hash>
    write_lock() {
      jq --arg rev "$target" --arg version "$version" \
        --arg ad "$app_digest" --arg cd "$computer_digest" --arg ch "$1" \
        --arg pt "$pg_tag" --arg pd "$pg_digest" '
        .rev = $rev
        | (if $version == "" then del(.version) else .version = $version end)
        | .images.app |= (.tag = "sha-" + $rev | .digest = $ad)
        | .images.computer |= (.tag = "sha-" + $rev | .digest = $cd | .hash = $ch)
        | .images.postgres |= (.tag = $pt | .digest = $pd)' \
        "$snapshot/image-lock.json" >"$lockfile"
    }
    # The variables that are only passed through: data the manifest reads.
    passthrough=pins/compose-passthrough.json
    if [ -f "$snapshot/$passthrough" ]; then
      compose-drift --passthrough "$compose" "$snapshot/$passthrough" >"$flake_dir/$passthrough" ||
        die "could not read the variables in upstream's Compose file at $target"
    fi

    # Digests first, with the old hash standing in, so the drift check sees the
    # new tags and a refusal doesn't cost a download.
    write_lock "$(jq -r '.images.computer.hash' "$snapshot/image-lock.json")"

    # 3. The drift check: upstream's Compose file at the new commit against
    #    the service manifest, which still names the environment each service reads.
    if ! drift=$(nix_ build -L --no-link "$(realpath "$flake_dir")#checks.$system.compose-drift" 2>&1); then
      if ! grep -q 'compose-drift> ' <<<"$drift"; then
        echo "$drift" >&2
        die "could not run the drift check at $target"
      fi
      # Only the check's own lines, once: nix prints the end of a failed log again.
      drift=$(sed -n 's/^compose-drift> //p' <<<"$drift" | grep -v '^structuredAttrs' || true)
      echo "$drift" >&2
      [ -n "$drift_report" ] || die "refusing to move to $target: its Compose file no longer matches lib/manifest.nix (above).
    Update the manifest, then run rakazo-update again."
      echo "rakazo-update: going on; lib/manifest.nix is still to be updated (above)" >&2
      printf '%s\n' "$drift" >"$drift_report"
    fi

    # 4. Hash the computer image if its digest moved (this downloads it). pullImage
    #    fetches the tarball; the mismatch error names its hash.
    image_hash() { # <name> <digest> <tag>
      local out
      # shellcheck disable=SC2016  # the quoted text is a Nix expression
      out=$(RU_NAME=$1 RU_DIGEST=$2 RU_TAG=$3 RU_DIR=$(realpath "$flake_dir") \
        nix_ build --impure --no-link --expr '
          let
            e = n: builtins.getEnv n;
            flake = builtins.getFlake (e "RU_DIR");
            pkgs = flake.inputs.nixpkgs.legacyPackages.''${builtins.currentSystem};
          in
          pkgs.dockerTools.pullImage {
            imageName = e "RU_NAME";
            imageDigest = e "RU_DIGEST";
            finalImageTag = e "RU_TAG";
            hash = pkgs.lib.fakeHash;
          }' 2>&1) && die "expected a hash mismatch fetching $1, got a build"
      grep -oE 'got: +sha256-[A-Za-z0-9+/=]+' <<<"$out" | grep -oE 'sha256-.*' ||
        die "could not fetch image $1@$2: $(tail -n 5 <<<"$out")"
    }
    old=$(jq -c '.images.computer' "$snapshot/image-lock.json")
    if [ "$(jq -r .digest <<<"$old")" = "$computer_digest" ] &&
      [ "$(jq -r .name <<<"$old")" = ghcr.io/elie222/rakazo/computer ]; then
      computer_hash=$(jq -r .hash <<<"$old")
    else
      echo "rakazo-update: fetching ghcr.io/elie222/rakazo/computer@$computer_digest to hash it (this can take a while)" >&2
      computer_hash=$(image_hash ghcr.io/elie222/rakazo/computer "$computer_digest" "sha-$target")
    fi
    write_lock "$computer_hash"

    # 5. Whatever else follows the pin.
    for hook in "$flake_dir"/update-hooks/*; do
      [ -x "$hook" ] || continue
      RAKAZO_REV=$target RAKAZO_VERSION=$version RAKAZO_FLAKE_DIR=$(realpath "$flake_dir") "$hook" ||
        die "$hook failed"
    done

    finished=1
    cat <<EOF

    Moved rakazo from $current
                   to $target ($ref)
    Changed: flake.nix, flake.lock, image-lock.json and pins/ (nothing is committed or rebuilt).

    Next:
      git diff                    # review the new computer image digest
      back up the database ('sudo systemctl start rakazo-backup'): migrations are one-way
      git commit, push, then rebuild the host
      rakazo-check

    To undo before committing: git checkout flake.nix flake.lock image-lock.json pins
    After rebuilding, 'sudo nixos-rebuild switch --rollback' returns to the old version.
    EOF
  '';
  meta.license = lib.licenses.mit;
}
