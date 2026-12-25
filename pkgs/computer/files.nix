# What upstream's computer image holds besides packages: its own scripts and settings
# (infra/sandboxes/computer), from the source the server is built from, so the two always match.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  libx11,
  libxi,
  libxext,
  libxdamage,
  libxfixes,
  libxtst,
  libpng,
  novnc,
  upstream,
}:
let
  source = upstream + "/infra/sandboxes/computer";

  # The release its installer pins, by the version and hash the installer has.
  installer = builtins.readFile (source + "/install-agent-browser.sh");
  pinned =
    what: pattern:
    let
      found = builtins.match ".*${pattern}.*" installer;
    in
    if found == null then
      throw "upstream's install-agent-browser.sh no longer names agent-browser's ${what} as pkgs/computer/files.nix reads it"
    else
      lib.head found;
  agentBrowser = fetchurl {
    url = "https://github.com/vercel-labs/agent-browser/releases/download/v${pinned "version" "\nversion=([0-9.]+)\n"}/agent-browser-linux-x64";
    sha256 = pinned "hash" "arch=x64; sha256=([0-9a-f]{64}) ";
  };
in
stdenv.mkDerivation {
  name = "rakazo-computer-files";
  src = source;

  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [
    stdenv.cc.cc.lib
    libx11
    libxi
    libxext
    libxdamage
    libxfixes
    libxtst
    libpng
  ];

  # As the Dockerfile builds it.
  buildPhase = ''
    runHook preBuild
    $CC -O3 -fPIC -shared -Wall -Wextra -Werror -o librakazo-xcapture.so xcapture.c \
      -lX11 -lXext -lXdamage -lXfixes -lXtst -lpng
    runHook postBuild
  '';

  # The scripts keep their shebangs and the paths they name: module.nix puts those there.
  dontPatchShebangs = true;
  installPhase = ''
    runHook preInstall
    mkdir -p $out/bin $out/lib/rakazo $out/share/applications $out/etc/fluxbox

    install -m 755 start.sh $out/bin/rakazo-computer
    install -m 755 control.py $out/bin/rakazo-computer-control
    install -m 755 rakazo-browser rakazo-browser-egress rakazo-focus-or-launch rakazo-page-browser $out/bin/
    install -m 755 ${agentBrowser} $out/bin/agent-browser
    # fluxbox's styles set a wallpaper through it, and report a missing one in a window.
    printf '#!/bin/sh\nexec xsetroot -solid "#111113"\n' >$out/bin/fbsetbg
    chmod 755 $out/bin/fbsetbg
    ln -s /run/current-system/sw/bin/python3 $out/bin/python

    install -m 644 page_secrets.py session_hydrate.py $out/lib/rakazo/
    install -m 755 librakazo-xcapture.so $out/lib/
    # Upstream's makes a passwd entry for whatever uid runs the image, through a preloaded
    # library. Here the user is in /etc/passwd.
    echo '# NixOS has the user: nothing to set up.' >$out/lib/rakazo-user-env.sh

    install -m 644 rakazo-browser.desktop $out/share/applications/
    install -m 644 fluxbox.init $out/etc/fluxbox/init
    install -m 644 fluxbox.apps $out/etc/fluxbox/apps
    install -m 644 fluxbox.menu $out/etc/fluxbox/menu
    install -m 644 mimeapps.list browser-policy.json chromium-policy.json $out/etc/

    cp -r --no-preserve=mode ${novnc}/share/webapps/novnc $out/share/novnc
    install -m 644 embed.html clipboard-bridge.js mobile-keyboard.js $out/share/novnc/
    runHook postInstall
  '';

  meta = {
    description = "Rakazo's own files for a bot computer";
    license = lib.licenses.asl20;
    platforms = [ "x86_64-linux" ];
  };
}
