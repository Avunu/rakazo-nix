# Upstream's desktop app: the release AppImage, unpacked and run in an FHS environment.
# pins/desktop.json holds the version and hash; update-hooks/desktop moves them.
{
  lib,
  appimageTools,
  fetchurl,
}:
let
  pins = lib.importJSON ../pins/desktop.json;
  pname = "rakazo-desktop";
  inherit (pins) version;
  src = fetchurl {
    url = "https://github.com/elie222/rakazo/releases/download/v${version}/Rakazo-${version}.AppImage";
    inherit (pins.appimage) hash;
  };
  contents = appimageTools.extract { inherit pname version src; };
in
appimageTools.wrapType2 {
  inherit pname version src;

  profile = ''
    # The app can't replace itself in the Nix store; rakazo-update moves it.
    export RAKAZO_DISABLE_AUTO_UPDATE=1
    # What the app writes into the launchers of pages installed as apps: this command, by
    # name, so they survive an upgrade (the path inside the store would not).
    export APPIMAGE=${pname}
  '';

  extraInstallCommands = ''
    # Named rakazo.desktop as upstream's is, which is what the app registers rakazo:// to.
    install -Dm444 ${contents}/rakazo.desktop $out/share/applications/rakazo.desktop
    substituteInPlace $out/share/applications/rakazo.desktop \
      --replace-fail 'Exec=AppRun --no-sandbox %U' 'Exec=${pname} %U'
    cp -r ${contents}/usr/share/icons $out/share/icons
  '';

  passthru = { inherit contents; };

  meta = {
    description = "Rakazo desktop app (upstream's AppImage, with auto-update off)";
    homepage = "https://github.com/elie222/rakazo";
    license = lib.licenses.asl20;
    mainProgram = pname;
    platforms = [ "x86_64-linux" ];
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
