#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/voices
python3.12 -m venv .build/voices/runtime
.build/voices/runtime/bin/python -m pip install --no-cache-dir 'sherpa-onnx==1.12.40' 'huggingface-hub==0.36.0'

HF_HUB_DISABLE_XET=1 .build/voices/runtime/bin/python - <<'PY'
from huggingface_hub import snapshot_download

snapshot_download(
    "csukuangfj/kokoro-int8-multi-lang-v1_0",
    revision="57adb37",
    allow_patterns=["LICENSE", "model.int8.onnx", "voices.bin", "tokens.txt",
                    "lexicon-us-en.txt", "espeak-ng-data/**"],
    local_dir=".build/voices/kokoro-int8-multi-lang-v1_0",
    max_workers=5,
)
PY
