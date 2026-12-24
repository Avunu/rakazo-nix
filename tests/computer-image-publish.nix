# Runs computer-image-publish against a fake nix and registry: the image is pushed and pulled
# back without credentials before the lock names it, and any failure leaves the lock as it was.
{
  runCommand,
  writeShellScriptBin,
  computer-image-publish,
  jq,
}:
let
  fakeNix = writeShellScriptBin "nix" ''
    shift 2 # --extra-experimental-features ...
    echo "nix $1" >>"$LOG"
    case "$1 $*" in
      eval*contentTag) echo -n "''${FAKE_CONTENT:-abc123}" ;;
      build*computer-image.published)
        printf '#!/bin/sh\necho archive\n' >"$TMPDIR/stream"
        chmod +x "$TMPDIR/stream"
        echo "$TMPDIR/stream"
        ;;
      *) echo "fake nix: unexpected $*" >&2; exit 1 ;;
    esac
  '';
  # The registry is a file per tag. FAKE_PRIVATE refuses a pull without credentials.
  fakeSkopeo = writeShellScriptBin "skopeo" ''
    echo "skopeo $*" >>"$LOG"
    digest=sha256:$(printf '%064d' 7)
    pushed=$REGISTRY/$(basename "''${!#}") # the last argument's image and tag
    case "$*" in
      "login "*) [ "$(cat)" = "$GHCR_TOKEN" ] ;;
      "inspect --format "*) [ -e "$pushed" ] && echo "$digest" ;;
      *" copy "*)
        [ "$(cat)" = archive ] || exit 1
        touch "$pushed"
        while [ "$1" != --digestfile ]; do shift; done
        echo -n "$digest" >"$2"
        ;;
      "inspect --no-creds --raw "*"@$digest") [ -z "''${FAKE_PRIVATE:-}" ] ;;
      *) echo "fake skopeo: unexpected $*" >&2; exit 1 ;;
    esac
  '';
  # Its runtimeInputs come first on PATH, so the fakes replace them in the text.
  tool = runCommand "computer-image-publish-with-fakes" { } ''
    sed '/^export PATH=/a export PATH="${fakeNix}/bin:${fakeSkopeo}/bin:$PATH"' \
      ${computer-image-publish}/bin/computer-image-publish >$out
    grep -q ${fakeNix} $out
    chmod +x $out
  '';
in
runCommand "computer-image-publish-test" { nativeBuildInputs = [ jq ]; } ''
  failed() { echo "FAILED: $*"; cat "$LOG"; exit 1; }
  export LOG=$TMPDIR/log REGISTRY=$TMPDIR/registry
  mkdir "$REGISTRY" repo
  cd repo
  cp ${../image-lock.json} image-lock.json
  chmod +w image-lock.json
  jq 'del(.images["computer-nix"])' image-lock.json >start.json
  cat start.json >image-lock.json
  version=$(jq -r .version image-lock.json)
  run() { : >"$LOG"; env "$@" ${tool}; }

  if run FAKE_PRIVATE=1 2>err; then failed "a private package must fail"; fi
  grep -q "Make the package public" err || failed "private: $(cat err)"
  cmp image-lock.json start.json || failed "private: the lock changed"

  # Again once it is public: pushed already, so only the lock is written.
  run GHCR_USER=ci GHCR_TOKEN=secret
  grep -q '^skopeo login --username ci --password-stdin ghcr.io$' "$LOG" || failed "no login"
  if grep -q ' copy ' "$LOG"; then failed "pushed a tag that was there"; fi
  jq -e --arg tag "$version-abc123" '
    .images as $i | $i["computer-nix"] == {
      name: "ghcr.io/avunu/rakazo-nix/computer", tag: $tag,
      digest: ("sha256:" + "0" * 63 + "7"), base: $i.computer.digest}' image-lock.json >/dev/null ||
    failed "lock: $(cat image-lock.json)"
  [ "$(jq 'del(.images["computer-nix"])' image-lock.json)" = "$(cat start.json)" ] || failed "the rest of the lock changed"

  cp image-lock.json done.json
  run
  if grep -q skopeo "$LOG"; then failed "current: asked the registry"; fi

  # Another content is another tag, and a push.
  run FAKE_CONTENT=def456
  grep -q "docker-archive:/dev/stdin docker://ghcr.io/avunu/rakazo-nix/computer:$version-def456$" "$LOG" || failed "no push"

  # The same content on another upstream image is not the same image.
  jq '.images.computer.digest = "sha256:other"' done.json >image-lock.json
  run
  [ "$(jq -r '.images["computer-nix"].base' image-lock.json)" = sha256:other ] || failed "base not moved"
  touch $out
''
