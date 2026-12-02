#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if ! command -v whisper-cli >/dev/null && [[ ! -x /opt/homebrew/bin/whisper-cli && ! -x /usr/local/bin/whisper-cli ]]; then
  if ! command -v brew >/dev/null; then
    echo "Install Homebrew, then rerun this command." >&2
    exit 1
  fi
  brew install whisper-cpp
fi

mkdir -p .build/speech
filename=ggml-large-v3-turbo-q5_0.bin
model=.build/speech/$filename
if [[ ! -s "$model" ]]; then
  download="$(mktemp .build/speech/whisper.XXXXXXXX)"
  trap 'rm -f "$download"' EXIT
  curl --fail --location --retry 2 \
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/fb5ed9369c26eaf08392504d8446da431e0fffb9/$filename" -o "$download"
  shasum -a 256 -c <<< "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2  $download"
  mv "$download" "$model"
fi
echo "Kidrah's offline speech model is ready."
