# What rakazo-nix adds to upstream's bot computer image: Nix, direnv and devenv, for the image's
# user (uid 1000), who has no root. That user owns /nix, so Nix runs without a daemon.
#
# The package is the additions alone, on no base image: small enough for `nix flake check` and
# the cache. `.published` is the image CI pushes, on the computer image image-lock.json pins:
#   nix build .#computer-image.published     # fetches that image, about 2 GB
# `.on <docker archive>` is the same on another base. Each is a program that writes a docker
# archive to stdout.
{
  lib,
  dockerTools,
  buildEnv,
  closureInfo,
  runCommand,
  writeText,
  makeWrapper,
  jq,
  nix,
  sqlite,
  direnv,
  nix-direnv,
  devenv,
  imageLock,
}:
let
  user = "1000";
  profile = "/nix/var/nix/profiles/default";

  tools = buildEnv {
    name = "rakazo-computer-nix";
    paths = [
      nix
      direnv
      devenv
    ];
    pathsToLink = [
      "/bin"
      "/etc/profile.d"
      "/share"
    ];
  };

  # Avunu's caches, and the one devenv's own tools come from. All public: a computer reads them
  # and holds no credential for any.
  caches = {
    "https://cache.avunu.io/odoo-nix" = "odoo-nix-1:WTRUJiAGsQUDQiq7fO01e69NXowa6Wk2kdkUeTD1Zjw=";
    "https://cache.avunu.io/frappe-nix" = "frappe-nix-1:WikM9ST0YCWnD13Ex8hnYe0Y8xJbhVmiZ/qfqezZad4=";
    "https://cache.avunu.io/nix-devops" = "nix-devops-1:yB/UIHsKLQXLTkDUo+pIbsDj1R9gpKsjqVpR7ZHu1gE=";
    "https://cache.avunu.io/rakazo-nix" = "rakazo-nix-1:h7jUJ9CKPLIIM2Nxu/1dWVzXRx7s9fahAbPB1OnJd6c=";
    "https://devenv.cachix.org" = "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw=";
  };

  nixConf = writeText "nix.conf" ''
    experimental-features = nix-command flakes
    # A computer may not create the namespaces and mounts Nix's sandbox is made of.
    sandbox = false
    # Single-user: builds run as the user who asks.
    build-users-group =
    extra-substituters = ${toString (lib.attrNames caches)}
    extra-trusted-public-keys = ${toString (lib.attrValues caches)}
  '';

  # Debian's /etc/profile resets PATH, then reads this. Last on PATH, so that the image's own
  # tools stay the ones a bot gets.
  profileScript = writeText "rakazo-nix.sh" ''
    case ":''${PATH:-}:" in
      *":${profile}/bin:"*) ;;
      *) export PATH="''${PATH:+$PATH:}${profile}/bin" ;;
    esac
  '';

  direnvrc = writeText "direnvrc" ''
    source ${nix-direnv}/share/nix-direnv/direnvrc
    if [ -f "$HOME/.config/direnv/direnvrc" ]; then source "$HOME/.config/direnv/direnvrc"; fi
  '';

  registration = closureInfo {
    rootPaths = [
      tools
      nix-direnv
    ];
  };

  # The additions as an image of their own. Not dockerTools' `contents`: it would put /bin and
  # /etc of the packages over the base image's.
  layersOn =
    base:
    dockerTools.streamLayeredImage {
      name = "rakazo-computer-nix";
      tag = "local";
      fromImage = base;
      # The base has 37 layers. Fewer layers make fewer requests of a pull.
      maxLayers = 64;
      uid = lib.toInt user;
      gid = lib.toInt user;
      uname = "rakazo";
      gname = "rakazo";
      config.Env = [ "DIRENV_CONFIG=/etc/direnv" ];
      extraCommands = ''
        mkdir -p etc/nix etc/profile.d etc/direnv nix/store nix/var/nix/profiles nix/var/nix/gcroots
        install -m 0644 ${nixConf} etc/nix/nix.conf
        install -m 0644 ${profileScript} etc/profile.d/rakazo-nix.sh
        install -m 0644 ${direnvrc} etc/direnv/direnvrc
        ln -s ${tools} nix/var/nix/profiles/default
        ln -s ${nix-direnv} nix/var/nix/gcroots/nix-direnv

        # The database that says these store paths are valid, with fixed times.
        export USER=nobody
        ${lib.getExe' nix "nix-store"} --store "local?root=$PWD" --load-db <${registration}/registration
        ${lib.getExe sqlite} nix/var/nix/db/db.sqlite \
          'UPDATE ValidPaths SET registrationTime = 1; VACUUM;'
      '';
      fakeRootCommands = ''
        chown -R ${user}:${user} nix
      '';
    };

  # dockerTools keeps only the environment of a base image. This keeps the rest of its
  # configuration too: the user, the command, the working directory, the ports and the labels.
  on =
    base:
    let
      image = layersOn base;
      conf =
        runCommand "rakazo-computer-nix-conf.json"
          {
            nativeBuildInputs = [ jq ];
          }
          ''
            config=$(tar -xOf ${base} manifest.json | jq -re '.[0].Config')
            tar -xOf ${base} "$config" >base.json
            [ "$(jq -r '.config.User' base.json)" = ${user}:${user} ] || {
              echo "the base image's user is not ${user}:${user}, which owns /nix here" >&2
              exit 1
            }
            # The profile goes on the image's own PATH as well, for what is not a login shell.
            jq --slurpfile base base.json '
              ($base[0].config.Env | map(select(startswith("PATH=")))[0]) as $path
              | .config.Env += [$path + ":${profile}/bin"]
              | .config = $base[0].config + .config' ${image.conf} >$out
          '';
      stream =
        runCommand "stream-rakazo-computer-nix"
          {
            nativeBuildInputs = [ makeWrapper ];
            passthru = {
              inherit conf;
              isExe = true;
              # What this image is made of, base included, in a tag: known before it is built.
              contentTag = lib.substring 0 12 (baseNameOf (builtins.unsafeDiscardStringContext stream.outPath));
            };
          }
          ''
            makeWrapper ${image.streamScript} $out --add-flags ${conf}
          '';
    in
    stream;

  upstream = imageLock.images.computer;
in
(layersOn null).overrideAttrs (old: {
  passthru = old.passthru // {
    inherit on;
    published = on (
      dockerTools.pullImage {
        imageName = upstream.name;
        imageDigest = upstream.digest;
        inherit (upstream) hash;
        finalImageTag = upstream.tag;
      }
    );
  };
  meta = {
    description = "Nix, direnv and devenv for Rakazo's bot computer image";
    license = lib.licenses.mit;
    platforms = [ "x86_64-linux" ];
  };
})
