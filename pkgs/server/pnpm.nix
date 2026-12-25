# The pnpm Rakazo's package.json pins (`packageManager`), from the standalone binary npm
# publishes for it. nixpkgs' pnpm is a different version, and pnpm switches to the version
# package.json names when it can, so a build needs this one. update-hooks/pnpm writes the
# version and npm's integrity for it when the upstream pin moves.
{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:

let
  pin = lib.importJSON ../../pins/pnpm.json;
in
stdenv.mkDerivation {
  pname = "pnpm";
  inherit (pin) version;

  src = fetchurl {
    url = "https://registry.npmjs.org/@pnpm/exe.linux-x64/-/exe.linux-x64-${pin.version}.tgz";
    inherit (pin) hash;
  };

  sourceRoot = ".";
  nativeBuildInputs = [ autoPatchelfHook ];
  buildInputs = [ stdenv.cc.cc.lib ];
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    install -Dm755 package/pnpm $out/bin/pnpm
    runHook postInstall
  '';

  meta.mainProgram = "pnpm";
}
