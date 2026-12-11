# Desktop notifications when a transcript is ready or a recording failed.
# The meetings module runs it as a user service in the desktop session.
{ writers }:
writers.writePython3Bin "meeting-notify" {
  flakeIgnore = [
    "E501"
    "E203" # ruff format slices with a space before the colon
    "W503" # and breaks lines before operators
  ];
} (builtins.readFile ./meeting-notify.py)
