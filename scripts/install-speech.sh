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
download_model() {
  local repository="$1" revision="$2" filename="$3" checksum="$4"
  local model=".build/speech/$filename"
  (
    if [[ -s "$model" ]]; then exit 0; fi
    local download
    download="$(mktemp .build/speech/model.XXXXXXXX)"
    trap 'rm -f "$download"' EXIT
    curl --fail --location --retry 2 \
      "https://huggingface.co/$repository/resolve/$revision/$filename" -o "$download"
    shasum -a 256 -c <<< "$checksum  $download"
    mv "$download" "$model"
  )
}

download_model ggerganov/whisper.cpp fb5ed9369c26eaf08392504d8446da431e0fffb9 \
  ggml-small.en-q5_1.bin bfdff4894dcb76bbf647d56263ea2a96645423f1669176f4844a1bf8e478ad30
download_model ggml-org/whisper-vad 9ffd54a1e1ee413ddf265af9913beaf518d1639b \
  ggml-silero-v6.2.0.bin 2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987
echo "Kidrah’s offline English speech model and speech filter are ready."
