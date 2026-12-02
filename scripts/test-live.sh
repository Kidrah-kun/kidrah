#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
node scripts/start.mjs --server-only --with-model &
kidrah_service=$!
trap 'kill "$kidrah_service" 2>/dev/null || true; wait "$kidrah_service" 2>/dev/null || true' EXIT
node --input-type=module -e '
  for (let attempt = 0; attempt < 80; attempt++) {
    const [bridge, model] = await Promise.all([
      fetch("http://127.0.0.1:43173/demo", { signal: AbortSignal.timeout(1000) }).then(r => r.ok, () => false),
      fetch("http://127.0.0.1:43174/api/tags", { signal: AbortSignal.timeout(1000) }).then(r => r.ok, () => false),
    ]);
    if (bridge && model) process.exit(0);
    await new Promise(resolve => setTimeout(resolve, 250));
  }
  console.error("Kidrah and Ollama did not become available.");
  process.exit(1);
'
node scripts/evaluate-intent.mjs --live
node scripts/smoke.mjs --with-model "$@"
