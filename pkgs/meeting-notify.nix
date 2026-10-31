# Desktop notifications when a transcript is ready or a recording failed.
# The meetings module runs it as a user service in the desktop session.
{ writers }:
writers.writePython3Bin "meeting-notify" {
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./meeting-notify.py)
