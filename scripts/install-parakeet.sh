#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ "$(uname -m)" != arm64 ]]; then
  echo "Parakeet MLX needs Apple Silicon." >&2
  exit 1
fi
if ! command -v python3.12 >/dev/null; then
  echo "Install Python 3.12, then rerun this setup." >&2
  exit 1
fi

mkdir -p .build/speech/parakeet
python3.12 -m venv .build/speech/parakeet/venv
python=.build/speech/parakeet/venv/bin/python
"$python" -m pip install 'parakeet-mlx==0.8.0'
HF_HUB_DISABLE_TELEMETRY=1 HF_HUB_DISABLE_IMPLICIT_TOKEN=1 "$python" - <<'PY'
from huggingface_hub import snapshot_download

snapshot_download(
    repo_id="mlx-community/parakeet-tdt-0.6b-v2",
    revision="8ae155301e23d820d82aa60d24817c900e69e487",
    local_dir=".build/speech/parakeet/model",
    allow_patterns=["*.json", "*.safetensors", "tokenizer.model", "tokenizer.vocab", "vocab.txt"],
)
PY
printf '%s\n' 'Parakeet is ready. Select Parakeet (EN) in Kidrah’s speech settings.'
