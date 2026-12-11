# Upstream's command-line client, @rakazo/cli from npm: one bundled script with no
# dependencies, run with Node 24. (The unscoped `rakazo` package on npm is an unrelated
# project.) pins/desktop.json holds the version and hash.
{
  lib,
  stdenvNoCC,
  fetchurl,
  makeWrapper,
  nodejs_24,
  # The server's account tools are also `rakazo`; the module renames this one there.
  binName ? "rakazo",
}:
let
  pins = (lib.importJSON ../pins/desktop.json).cli;
in
stdenvNoCC.mkDerivation {
  pname = "rakazo-cli";
  inherit (pins) version;

  src = fetchurl {
    url = "https://registry.npmjs.org/@rakazo/cli/-/cli-${pins.version}.tgz";
    inherit (pins) hash;
  };

  nativeBuildInputs = [ makeWrapper ];

  installPhase = ''
    runHook preInstall
    install -Dm444 rakazo.js package.json -t $out/lib/rakazo-cli
    makeWrapper ${lib.getExe nodejs_24} $out/bin/${binName} \
      --add-flags $out/lib/rakazo-cli/rakazo.js
    runHook postInstall
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    $out/bin/${binName} --help | grep -F 'Usage: rakazo'
    runHook postInstallCheck
  '';

  meta = {
    description = "Hand work to Rakazo bots from a terminal or script";
    homepage = "https://github.com/elie222/rakazo";
    license = lib.licenses.asl20;
    mainProgram = binName;
  };
}
