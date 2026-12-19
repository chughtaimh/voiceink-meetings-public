#!/bin/bash
# decode.sh IN OUT.wav [START_S DURATION_S]
# Decode any library audio (m4a/opus/caf/mp4/wav) to 16 kHz mono 16-bit PCM WAV.
# Read-only on IN (ffmpeg only reads it). OUT must be inside the speaker-id workspace.
# Multi-channel input is averaged to mono (-ac 1). No playback, no device access.
set -euo pipefail
W="${SPKID_W:?set SPKID_W to the research workspace folder}"
[ $# -ge 2 ] || { echo "usage: decode.sh IN OUT.wav [START_S DURATION_S]" >&2; exit 2; }
IN="$1"; OUT="$2"
case "$(cd "$(dirname "$OUT")" && pwd -P)/" in
  "$W"/*|"$(cd "$W" && pwd -P)"/*) ;;
  *) echo "refusing to write outside $W: $OUT" >&2; exit 2;;
esac
if [ $# -ge 4 ]; then SEEK="-ss $3 -t $4"; else SEEK=""; fi
# shellcheck disable=SC2086
exec ffmpeg -nostdin -hide_banner -loglevel error -y $SEEK -i "$IN" \
  -map 0:a:0 -vn -ac 1 -ar 16000 -c:a pcm_s16le -f wav "$OUT"
