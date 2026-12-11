# Evaluates a system with the meetings module at its defaults (real whisperx,
# meeting-record), without building it, and checks a secret given as a Nix path
# is refused rather than copied into the store.
{
  nixpkgs,
  system,
  nixosModules,
  writeText,
}:
let
  evalHost =
    extra:
    (nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        nixosModules.desktop
        {
          boot.loader.grub.device = "nodev";
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "26.11";
          users.users.alice.isNormalUser = true;
          services.rakazo-nix.meetings = {
            enable = true;
            user = "alice";
          };
        }
        extra
      ];
    }).config;

  evaluates = config: builtins.unsafeDiscardStringContext config.system.build.toplevel.drvPath;

  withToken = evalHost {
    services.rakazo-nix.meetings.hfTokenFile = "/var/lib/meetings/hf-token";
    services.rakazo-nix.meetings.recorder.voiceModel = "/etc/piper/voice/en_US-amy-medium.onnx";
  };
  storeToken = builtins.tryEval (
    evaluates (evalHost {
      services.rakazo-nix.meetings.hfTokenFile = ./meetings-eval.nix;
    })
  );
in
assert !storeToken.success;
# Noctalia's plugin source points at /run/current-system/sw/share/noctalia-plugins.
assert builtins.elem "/share/noctalia-plugins" withToken.environment.pathsToLink;
writeText "meetings-eval" ''
  ${evaluates withToken}
''
