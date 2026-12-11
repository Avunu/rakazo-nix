# Read-only MCP bridge from Rakazo to Beeper Desktop, on Beeper's official
# Python SDK. The SDK isn't in nixpkgs, so its PyPI wheel is packaged here.
{
  lib,
  python3Packages,
}:
let
  beeper-desktop-api = python3Packages.buildPythonPackage rec {
    pname = "beeper_desktop_api";
    version = "6.0.0";
    format = "wheel";
    src = python3Packages.fetchPypi {
      inherit pname version format;
      dist = "py3";
      python = "py3";
      hash = "sha256-iKmXXqKeWTHFvLsQssW7TE64FSvlrgyuJCfan3CHopU=";
    };
    dependencies = with python3Packages; [
      anyio
      distro
      httpx
      pydantic
      sniffio
      typing-extensions
    ];
    pythonImportsCheck = [ "beeper_desktop_api" ];
  };
in
python3Packages.buildPythonApplication {
  pname = "beeper-bridge";
  version = "0.1.0";
  pyproject = false;
  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.fileFilter (f: f.hasExt "py") ./.;
  };

  dependencies = [
    beeper-desktop-api
    python3Packages.anyio
    python3Packages.httpx
    python3Packages.mcp
    python3Packages.uvicorn
  ];
  nativeCheckInputs = [ python3Packages.pytestCheckHook ];

  installPhase = ''
    runHook preInstall
    site=$out/${python3Packages.python.sitePackages}
    install -Dm644 beeper_bridge.py beeper_bridge_login.py -t $site
    mkdir -p $out/bin
    printf '#!${python3Packages.python.interpreter}\nimport beeper_bridge\nbeeper_bridge.main()\n' >$out/bin/beeper-bridge
    printf '#!${python3Packages.python.interpreter}\nimport beeper_bridge_login\nbeeper_bridge_login.main()\n' >$out/bin/beeper-bridge-login
    chmod +x $out/bin/*
    runHook postInstall
  '';

  meta = {
    description = "Read-only MCP server over Beeper Desktop for Rakazo bots";
    mainProgram = "beeper-bridge";
    license = lib.licenses.mit;
  };
}
