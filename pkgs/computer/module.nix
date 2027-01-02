# A bot's computer as a NixOS system: Avunu's development machine (nixos-common), and the
# desktop Rakazo drives. Incus runs it as a system container, so systemd is its init and Nix has
# its daemon; the bot is uid 1000 and has no way to become root.
#
# Rakazo names paths of its own Debian image in what it runs here (/usr/local/bin,
# /usr/libexec, /usr/share/novnc, ...). They are links, below.
{ files, nixosCommon }:
{
  config,
  lib,
  modulesPath,
  pkgs,
  ...
}:
let
  sw = "/run/current-system/sw";
  home = "/home/rakazo";

  # Chromium's window class is `chromium-browser`; Rakazo finds and maximizes `chromium`'s.
  browser = pkgs.chromium.override { commandLineArgs = "--class=chromium"; };

  # NumPy only speeds up unmasking what a viewer sends, which is little, and is 250 MB with BLAS.
  websockify = pkgs.python3Packages.websockify.overridePythonAttrs (old: {
    dependencies = lib.filter (p: lib.getName p != "numpy") old.dependencies;
    pythonRemoveDeps = [ "numpy" ];
    doCheck = false;
  });

  portals = pkgs.linkFarm "rakazo-computer-libexec" {
    xdg-desktop-portal = "${pkgs.xdg-desktop-portal}/libexec/xdg-desktop-portal";
    xdg-desktop-portal-gtk = "${pkgs.xdg-desktop-portal-gtk}/libexec/xdg-desktop-portal-gtk";
  };
in
{
  imports = [
    nixosCommon
    (modulesPath + "/virtualisation/lxc-container.nix")
  ];
  # What an image made for people to log in to brings: a channel, a configuration.nix.
  disabledModules = [
    "installer/cd-dvd/channel.nix"
    "profiles/clone-config.nix"
  ];

  options.rakazo.computer.environment = lib.mkOption {
    type = lib.types.attrsOf lib.types.str;
    readOnly = true;
    description = ''
      What a command that Rakazo runs in the computer starts with. Incus runs it outside any
      login, so the server module puts these on the instance.
    '';
  };

  config = {
    rakazo.computer.environment = {
      HOME = home;
      USER = "rakazo";
      DISPLAY = ":1";
      LANG = "C.UTF-8";
      PATH = lib.concatStringsSep ":" [
        "${home}/.local/bin"
        "/usr/local/bin"
        "/run/wrappers/bin"
        "${sw}/bin"
        "/bin"
      ];
      XDG_DATA_DIRS = "${sw}/share";
      NIX_XDG_DESKTOP_PORTAL_DIR = "${sw}/share/xdg-desktop-portal/portals";
      # One session bus for the desktop and every command. Without it at the socket, a client
      # gets an error and starts no bus of its own.
      DBUS_SESSION_BUS_ADDRESS = "unix:path=/tmp/rakazo/session-bus";
      # `uv tool install` puts tools in the home, which outlives the computer.
      UV_TOOL_DIR = "${home}/.local/share/uv/tools";
      UV_TOOL_BIN_DIR = "${home}/.local/bin";
      UV_PYTHON_INSTALL_DIR = "${home}/.local/share/uv/python";
    };

    nixosCommon = {
      nix = {
        enable = true;
        caches.avunu = true;
        # The computer is deleted when it sleeps, store and all.
        gc.enable = false;
        # For `nix shell nixpkgs#tool`, without 210 MB of nixpkgs' source in the image.
        pinNixpkgs = "github";
        nixpkgsRev = lib.trivial.revisionWithDefault null;
      };
      devTools = {
        enable = true;
        # Rakazo's own scripts run on the system's python3.
        python = {
          packages = ps: [ ps.websockets ];
          pandas = false;
        };
      };
      slim.enable = true;
    };
    nix = {
      channel.enable = false;
      optimise.automatic = false;
      # Rakazo starts computers with `security.nesting = false`, and the sandbox needs a proc
      # that only nesting makes mountable.
      settings.sandbox = false;
    };
    # Determinate's daemon waits for its makers' servers as it stops, 10 s without the internet,
    # and has nothing to lose: the computer goes with it.
    systemd.services.nix-daemon.serviceConfig.TimeoutStopSec = 2;
    programs.direnv.angrr.enable = false;

    users = {
      mutableUsers = false;
      users.root.hashedPassword = "!";
      users.rakazo = {
        isNormalUser = true;
        uid = 1000;
        group = "rakazo";
        inherit home;
      };
      groups.rakazo.gid = 1000;
      allowNoPasswordLogin = true;
    };
    security.sudo.enable = false;
    services.openssh.enable = false;
    systemd.services."getty@tty1".enable = false;
    systemd.services.console-getty.enable = false;

    networking = {
      hostName = "computer";
      useNetworkd = true;
      useDHCP = true;
      useHostResolvConf = false;
      # Rakazo's server reaches the screen's ports, and Incus's ACL lets nobody else in.
      firewall.enable = false;
    };
    services.resolved.enable = true;

    environment = {
      systemPackages = [
        files
        browser
        # The screen.
        pkgs.fluxbox
        pkgs.imagemagick
        websockify
        pkgs.wmctrl
        pkgs.x11vnc
        pkgs.xclip
        pkgs.xdotool
        pkgs.xdg-utils
        pkgs.xdpyinfo
        pkgs.xorg-server
        pkgs.xsetroot
        pkgs.xterm
        # What Rakazo tells bots they have.
        pkgs.fd
        pkgs.file
        pkgs.jq
        pkgs.openssh
        pkgs.ripgrep
        pkgs.sqlite
        pkgs.unzip
        pkgs.uv
      ];
      localBinInPath = true;
      sessionVariables = {
        inherit (config.rakazo.computer.environment)
          UV_PYTHON_INSTALL_DIR
          UV_TOOL_BIN_DIR
          UV_TOOL_DIR
          ;
      };
      etc = {
        "xdg/mimeapps.list".source = "${files}/etc/mimeapps.list";
        "chromium/policies/managed/rakazo-browser.json".source = "${files}/etc/browser-policy.json";
        "chromium/policies/managed/rakazo-chromium.json".source = "${files}/etc/chromium-policy.json";
      }
      # Each screen gets a copy that Rakazo then writes to. With a mode these are files, not links
      # to the store, so the copy is writable.
      // lib.genAttrs' [ "init" "apps" "menu" ] (
        name:
        lib.nameValuePair "rakazo/fluxbox/${name}" {
          source = "${files}/etc/fluxbox/${name}";
          mode = "0644";
        }
      );
      # /usr/bin is a link, below, and has env.
      usrbinenv = null;
    };
    systemd.tmpfiles.settings.rakazo-computer =
      lib.mapAttrs (_: argument: { "L+" = { inherit argument; }; })
        {
          "/bin/bash" = "${sw}/bin/bash";
          "/usr/bin" = "${sw}/bin";
          "/usr/libexec" = toString portals;
          "/usr/local/bin" = "${files}/bin";
          "/usr/local/lib" = "${files}/lib";
          "/usr/share/novnc" = "${files}/share/novnc";
        };

    xdg.portal = {
      enable = true;
      extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
      config.common.default = "gtk";
    };
    fonts = {
      enableDefaultPackages = false;
      packages = [
        pkgs.dejavu_fonts
        pkgs.liberation_ttf
        pkgs.noto-fonts-color-emoji
      ];
    };

    # Upstream's own start script: the X server, its window manager, and the page Rakazo waits for.
    systemd.services.rakazo-computer = {
      description = "The desktop Rakazo shows and drives";
      wantedBy = [ "multi-user.target" ];
      # mkForce: a unit has a PATH of its own.
      environment = lib.mapAttrs (_: lib.mkForce) config.rakazo.computer.environment;
      serviceConfig = {
        User = "rakazo";
        Group = "rakazo";
        WorkingDirectory = home;
        ExecStart = "/usr/local/bin/rakazo-computer";
        # What the instance's command has in upstream's image, too.
        NoNewPrivileges = true;
        Restart = "on-failure";
        RestartSec = 1;
      };
    };

    system.stateVersion = lib.trivial.release;
  };
}
