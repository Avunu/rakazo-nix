# OpenWhispr, the desktop app that records meetings (mic plus system audio)
# and transcribes them on-device. Adapted from upstream's nix/package.nix
# (MIT), which wraps the release AppImage and was pinned three releases
# behind; bump `version` and `hash` here instead of waiting on it.
# New hash: nix store prefetch-file <AppImage URL>
{
  lib,
  appimageTools,
  fetchurl,
}:
let
  pname = "openwhispr";
  version = "1.10.2";

  src = fetchurl {
    url = "https://github.com/OpenWhispr/openwhispr/releases/download/v${version}/OpenWhispr-${version}-linux-x86_64.AppImage";
    hash = "sha256-DIHGn6K0xcFypMedDzmSqg6xoFG3JRnB3QRQhgvJgd4=";
  };

  appimageContents = appimageTools.extract { inherit pname version src; };
in
appimageTools.wrapType2 {
  inherit pname version src;

  # What the AppImage needs but doesn't bundle. Dictation's paste backends
  # are left out: this is for meetings, not typing into other apps.
  extraPkgs =
    pkgs: with pkgs; [
      libsecret # keyring for API keys at rest
      libnotify
      libpulseaudio # mic capture through PipeWire
      pipewire # system-audio helper links libpipewire-0.3
      playerctl # pauses media when a recording starts
      stdenv.cc.cc.lib # libstdc++ for the bundled whisper/llama/qdrant
    ];

  extraInstallCommands = ''
    install -Dm444 ${appimageContents}/open-whispr.desktop \
      $out/share/applications/${pname}.desktop
    substituteInPlace $out/share/applications/${pname}.desktop \
      --replace-fail 'Exec=AppRun --no-sandbox' 'Exec=${pname} --no-sandbox'
    cp -r ${appimageContents}/usr/share/icons $out/share/icons
  '';

  meta = {
    description = "Desktop meeting recorder and on-device transcription";
    homepage = "https://openwhispr.com/";
    changelog = "https://github.com/OpenWhispr/openwhispr/releases/tag/v${version}";
    license = lib.licenses.mit;
    sourceProvenance = with lib.sourceTypes; [ binaryNativeCode ];
    platforms = [ "x86_64-linux" ];
    mainProgram = pname;
  };
}
