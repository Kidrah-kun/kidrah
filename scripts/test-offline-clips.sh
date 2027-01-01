#!/bin/bash
# Requires the offline Whisper and Silero models, ffmpeg and the Samantha voice.
set -euo pipefail
cd "$(dirname "$0")/.."
clips="$(mktemp -d "${TMPDIR:-/tmp}/kidrah-clips.XXXXXXXX")"
trap 'rm -r "$clips"' EXIT
index=0
for phrase in 'Okay, open Finder.' 'Kay.' 'Open Finder.' 'Take a break.' 'Kay, open Finder.' 'Kay, break time.'; do
  say -v Samantha -o "$clips/$index.aiff" "$phrase"
  ffmpeg -loglevel error -i "$clips/$index.aiff" -ar 16000 -ac 1 -af apad=pad_dur=1 "$clips/$index.wav"
  index=$((index + 1))
done
.build/evaluate-wake --speech --require-gate "$clips"/*.wav
