#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
case "$(uname -m)" in
  arm64)
    platform=aarch64-apple-darwin
    checksum=ee9ca6c7c000ee72c5846e3a8ba01d08f56636d94a614d2259c3f12b8fd69afa
    ;;
  x86_64)
    platform=x86_64-apple-darwin
    checksum=f04baa94d4fc47a689cc9f11ca2b0ba869dc002f9e78e15d387c6ecaeb1d654b
    ;;
  *) echo "Pocket TTS requires an Apple Silicon or Intel Mac." >&2; exit 1 ;;
esac

root="$PWD/.build/pocket"
release="pocket-tts-3.3.0-$platform"
engine="$root/$release/pocket-tts"
mkdir -p "$root/samples"
if [[ ! -x "$engine" ]]; then
  stage="$(mktemp -d "$root/install.XXXXXXXX")"
  trap 'rm -r "$stage"' EXIT
  curl --fail --location --max-time 180 --retry 1 \
    "https://github.com/kyutai-labs/pocket-tts/releases/download/v4.0.1/$release.tar.gz" \
    -o "$stage/runtime.tar.gz"
  printf '%s  %s\n' "$checksum" "$stage/runtime.tar.gz" | shasum -a 256 -c
  tar -xzf "$stage/runtime.tar.gz" -C "$root"
fi
export HF_HOME="$root/hf"
export HF_HUB_CACHE="$HF_HOME/hub"
export HF_HUB_DISABLE_IMPLICIT_TOKEN=1
for voice in marius jean javert charles george michael paul stuart_bell peter_yearsley bill_boerst; do
  candidate="$root/samples/$voice.part.wav"
  "$engine" generate --quiet --language english --voice "$voice" \
    --text "Hey, I'm K. Want to talk something through, or should we get started?" \
    --output-path "$candidate"
  mv "$candidate" "$root/samples/$voice.wav"
  printf 'Ready: %s\n' "$voice"
done
