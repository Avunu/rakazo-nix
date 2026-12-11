# The pnpm Rakazo's package.json pins (`packageManager: pnpm@12.18.0`), from the
# standalone binary npm publishes for it. Its integrity is the one the lock
# records, so nothing here is trusted beyond the lock. nixpkgs' pnpm_12 is a
# different version (it builds 12.9.0 from source), and pnpm switches to the
# version package.json names when it can, so a build needs this one.
{
  stdenv,
  fetchurl,
  autoPatchelfHook,
}:

stdenv.mkDerivation {
  pname = "pnpm";
  version = "12.18.0";

  src = fetchurl {
    url = "https://registry.npmjs.org/@pnpm/exe.linux-x64/-/exe.linux-x64-12.18.0.tgz";
    hash = "sha512-OJ+X2wcraldCwj75pCIerWARQSRpdfj0eBTs/2ODyhfeW46ylOnjTIE/GKra6Mn6E72/gBmXS8igrUioa+F9fQ==";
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
