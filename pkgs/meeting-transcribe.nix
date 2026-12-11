# Turns recordings dropped in <base>/inbox into Markdown transcripts in
# <base>/transcripts, using whisperx. The meetings module runs it.
{ writers }:
writers.writePython3Bin "meeting-transcribe" {
  flakeIgnore = [
    "E501"
    "E203" # ruff format slices with a space before the colon
    "W503" # and breaks lines before operators
  ];
} (builtins.readFile ./meeting-transcribe.py)
