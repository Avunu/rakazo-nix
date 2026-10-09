# Turns recordings dropped in <base>/inbox into Markdown transcripts in
# <base>/transcripts, using whisperx. The meetings module runs it.
{ writers }:
writers.writePython3Bin "meeting-transcribe" {
  flakeIgnore = [ "E501" ];
} (builtins.readFile ./meeting-transcribe.py)
