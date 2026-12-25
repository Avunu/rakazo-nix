# Every file upstream's Dockerfile copies into its computer image is one pkgs/computer knows:
# carried by files.nix, or left out here with the reason. A file upstream adds, which its other
# scripts may import, fails here by name instead of in a bot's hands.
{
  lib,
  runCommand,
  upstream,
}:
let
  source = upstream + "/infra/sandboxes/computer";
  leftOut = {
    "apt-security.sh" = "Debian's security updates";
    "install-agent-browser.sh" = "files.nix reads the version and hash from it";
    "rakazo-local-bin.sh" = "environment.localBinInPath";
    "user-env.sh" = "the user is in /etc/passwd";
  };
  copied = lib.unique (
    lib.concatMap (
      line:
      let
        found = builtins.match "COPY (--chmod=[0-9]+ )?([^ -][^ ]*) [^ ]+" line;
      in
      lib.optional (found != null) (lib.last found)
    ) (lib.splitString "\n" (builtins.readFile (source + "/Dockerfile")))
  );
  carried = lib.concatMap (lib.splitString " ") (
    lib.splitString "\n" (builtins.readFile ../pkgs/computer/files.nix)
  );
  unknown = lib.filter (name: !(leftOut ? ${name} || lib.elem name carried)) copied;
in
# Guards the reading itself.
assert lib.assertMsg (
  lib.length copied > 15
) "tests/computer-files.nix no longer reads upstream's Dockerfile";
assert lib.assertMsg (
  unknown == [ ]
) "upstream's computer image has files pkgs/computer does not: ${toString unknown}";
runCommand "computer-files" { } "touch $out"
