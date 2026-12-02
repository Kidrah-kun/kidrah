#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

source_dir="$PWD/.build/extension"
destination="$HOME/Library/Application Support/Kidrah/Chrome Extension"
if [[ ! -f "$source_dir/config.js" ]]; then
  echo "Run npm run build first." >&2
  exit 1
fi

mkdir -p -m 700 "$destination"
/usr/bin/ditto --noextattr "$source_dir" "$destination"
printf 'Kidrah extension staged at %s\n' "$destination"
