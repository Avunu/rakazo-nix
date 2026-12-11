# Meeting capture and transcription for agents to read.
#
# meeting-record captures a call with no bot in it: the mic plus whatever the
# speakers play, through PipeWire, saved straight to the inbox. Anything
# dropped in <baseDir>/inbox (a recording, a phone memo, a Zoom file) is
# transcribed by whisperx on this machine and written as Markdown to
# <baseDir>/transcripts, which is the one place Rakazo reads.
# Nothing here sends audio or text off the machine; the first run downloads
# the speech models from Hugging Face.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (lib)
    mkEnableOption
    mkIf
    mkOption
    types
    ;
  cfg = config.services.rakazo-nix.meetings;
  home = config.users.users.${cfg.user}.home;
  group = config.users.users.${cfg.user}.group;

  meeting-transcribe = pkgs.callPackage ../../pkgs/meeting-transcribe.nix { };
  meeting-notify = pkgs.callPackage ../../pkgs/meeting-notify.nix { };

  # As in connectors.nix: a string, so a secret file is never copied into the
  # world-readable Nix store.
  absolutePath = types.addCheck types.str (lib.hasPrefix "/") // {
    description = "absolute path (as a string, so the file is not copied into the Nix store)";
  };
in
{
  options.services.rakazo-nix.meetings = {
    enable = mkEnableOption "meeting transcription into Markdown for agents";

    user = mkOption {
      type = types.str;
      example = "alice";
      description = "Owns the meetings folder; transcription runs as this user.";
    };

    baseDir = mkOption {
      type = absolutePath;
      default = "${home}/Meetings";
      defaultText = lib.literalExpression ''"''${home}/Meetings"'';
      description = "Holds inbox/, audio/, transcripts/ and failed/.";
    };

    model = mkOption {
      type = types.str;
      default = "small";
      description = ''
        Whisper model. On a laptop CPU, `small` runs near real time;
        `medium` is more accurate and several times slower.
      '';
    };

    language = mkOption {
      type = types.nullOr types.str;
      default = "en";
      description = "Spoken language; null detects it per recording.";
    };

    hfTokenFile = mkOption {
      type = types.nullOr absolutePath;
      default = null;
      example = "/var/lib/meetings/hf-token";
      description = ''
        File holding a Hugging Face read token, for speaker labels
        (pyannote). Accept the terms of pyannote/speaker-diarization-community-1
        on huggingface.co first. Read as a systemd credential, so it can be
        root-only. Without it, transcripts have no speaker labels.
      '';
    };

    whisperx = mkOption {
      type = types.package;
      default = pkgs.whisperx;
      defaultText = lib.literalExpression "pkgs.whisperx";
      description = "Provides bin/whisperx.";
    };

    recorder.enable = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Install `meeting-record`, which toggles a recording of the default mic
        and speakers into the inbox. Needs PipeWire; bind it to a key, or add
        the Noctalia bar button it ships (see the README).
      '';
    };

    recorder.voiceModel = mkOption {
      type = types.nullOr absolutePath;
      default = null;
      example = "/etc/piper/voice/en_US-amy-medium.onnx";
      description = ''
        A Piper voice (.onnx) that says "let everyone know this call is being
        recorded" when a recording starts. Null shows the reminder as a
        notification only.
      '';
    };

    recorder.notify.enable = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Run `meeting-notify` in the user's desktop session: a notification
        when a transcript is ready (click to open it), and when a recording
        can't be transcribed (with a Try again button).
      '';
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = lib.optional cfg.recorder.enable (
      pkgs.callPackage ../../pkgs/meeting-record.nix {
        inherit (cfg) baseDir;
        inherit (cfg.recorder) voiceModel;
      }
    );
    # Only some share/ folders reach /run/current-system/sw by default. This
    # puts the bar plugin at /run/current-system/sw/share/noctalia-plugins,
    # where Noctalia's "meetings" plugin source points.
    environment.pathsToLink = lib.optional cfg.recorder.enable "/share/noctalia-plugins";

    # Outside the transcriber's sandbox, which can't reach the desktop on
    # purpose. It only reads the meetings folder, and moves a failed recording
    # back to the inbox when its Try again button is clicked.
    systemd.user.services.meeting-notify = mkIf (cfg.recorder.enable && cfg.recorder.notify.enable) {
      description = "Notifications for new meeting transcripts";
      wantedBy = [ "graphical-session.target" ];
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      unitConfig.ConditionUser = cfg.user;
      # NixOS gives units a bare PATH. Open hands the file to the user's
      # default app (xdg-open), so it needs the same programs a login shell sees.
      path = [
        "/run/wrappers"
        "/etc/profiles/per-user/${cfg.user}"
        "/run/current-system/sw"
      ];
      serviceConfig = {
        ExecStart = lib.escapeShellArgs [
          (lib.getExe meeting-notify)
          "--base-dir"
          cfg.baseDir
          "--state-file"
          "%S/meeting-notify/seen.json"
          "--notify-send"
          "${pkgs.libnotify}/bin/notify-send"
          "--open"
          "${pkgs.xdg-utils}/bin/xdg-open"
        ];
        Restart = "on-failure";
        Nice = 10;
      };
    };

    # Before boot finishes, so the path unit has an inbox to watch.
    systemd.tmpfiles.rules = map (d: "d ${d} 0700 ${cfg.user} ${group} -") [
      cfg.baseDir
      "${cfg.baseDir}/.cache"
      "${cfg.baseDir}/inbox"
      "${cfg.baseDir}/audio"
      "${cfg.baseDir}/transcripts"
      "${cfg.baseDir}/failed"
    ];

    # A change in the inbox starts a run; the run drains the inbox, so files
    # dropped while it works are taken too. The timer catches anything left
    # from before boot or a crash.
    systemd.paths.meeting-transcribe = {
      wantedBy = [ "paths.target" ];
      pathConfig.PathChanged = "${cfg.baseDir}/inbox";
    };
    systemd.timers.meeting-transcribe = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "5min";
        OnUnitInactiveSec = "1h";
      };
    };

    systemd.services.meeting-transcribe = {
      description = "Transcribe recordings in ${cfg.baseDir}/inbox";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      # Models live with the meetings, the one writable place.
      environment = {
        HOME = home;
        XDG_CACHE_HOME = "${cfg.baseDir}/.cache";
        HF_HOME = "${cfg.baseDir}/.cache/huggingface";
        TORCH_HOME = "${cfg.baseDir}/.cache/torch";
        # Otherwise matplotlib writes ~/.config, which the sandbox hides.
        MPLCONFIGDIR = "${cfg.baseDir}/.cache/matplotlib";
        # The sentence splitter whisperx's aligner loads, from the store.
        # Without it whisperx downloads it to ~/nltk_data, which the sandbox
        # hides, and the run fails.
        NLTK_DATA = "${pkgs.nltk-data.punkt-tab}";
      };
      serviceConfig = {
        Type = "oneshot";
        User = cfg.user;
        Group = group;
        ExecStart = lib.escapeShellArgs (
          [
            (lib.getExe meeting-transcribe)
            "--base-dir"
            cfg.baseDir
            "--whisperx"
            "${cfg.whisperx}/bin/whisperx"
            "--model"
            cfg.model
          ]
          ++ lib.optionals (cfg.language != null) [
            "--language"
            cfg.language
          ]
          ++ lib.optionals (cfg.hfTokenFile != null) [
            "--hf-token-file"
            "%d/hf-token"
          ]
        );
        LoadCredential = lib.optional (cfg.hfTokenFile != null) "hf-token:${cfg.hfTokenFile}";
        # Background work on a laptop: stay out of the way of calls.
        Nice = 15;
        CPUSchedulingPolicy = "idle";
        IOSchedulingClass = "idle";
        # The rest of the system is read-only, and the rest of /home isn't
        # there at all: strict alone leaves /home writable.
        ProtectSystem = "strict";
        ProtectHome = "tmpfs";
        BindPaths = [ cfg.baseDir ];
        PrivateTmp = true;
        PrivateDevices = true;
        # Network only for the first model download.
        RestrictAddressFamilies = [
          "AF_INET"
          "AF_INET6"
          "AF_UNIX"
        ];
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
      };
    };
  };
}
