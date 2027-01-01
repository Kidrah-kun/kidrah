#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
node scripts/train.mjs
# Clang embeds absolute module paths in precompiled headers.
module_cache="$PWD/.build/cache/$(printf '%s' "$PWD" | cksum | cut -d' ' -f1)"
mkdir -p .build/extension/agent "$module_cache"
cp chrome/*.js chrome/manifest.json .build/extension/
cp agent/model.js agent/run.js .build/extension/agent/
cp .build/model.json .build/extension/
node --input-type=module <<'JS'
import { randomBytes } from 'node:crypto';
import { readFile, writeFile } from 'node:fs/promises';
const tokenFile = '.build/token';
const token = await readFile(tokenFile, 'utf8').catch(async error => {
  if (error.code !== 'ENOENT') throw error;
  const value = randomBytes(32).toString('hex');
  await writeFile(tokenFile, value, { mode: 0o600, flag: 'wx' });
  return value;
});
await writeFile('.build/extension/config.js', `export const token = ${JSON.stringify(token)};\nexport const base = 'http://127.0.0.1:43173';\n`, { mode: 0o600 });
JS
stage="$(mktemp -d "${TMPDIR:-/tmp}/kidrah-build.XXXXXXXX")"
trap 'rm -r "$stage"' EXIT
bundle="$stage/Kidrah.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp mac/Info.plist "$bundle/Contents/"
cp mac/Resources/AppIcon.icns mac/Resources/KidrahAvatars.png "$bundle/Contents/Resources/"
printf '%s' "$PWD" > "$bundle/Contents/Resources/WorkspacePath.txt"
whisper_build_object="$stage/WhisperBridge.o"
source scripts/whisper-build-flags.sh
CLANG_MODULE_CACHE_PATH="$module_cache" swiftc -O -module-cache-path "$module_cache" \
  -target "$(uname -m)-apple-macos15.0" -swift-version 6 -parse-as-library -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$bundle/Contents/Info.plist" -o "$bundle/Contents/MacOS/Kidrah" mac/*.swift ${whisper_flags[@]+"${whisper_flags[@]}"}
codesign --force --sign "${KIDRAH_SIGNING_IDENTITY:--}" "$bundle"
ditto --noextattr "$bundle" .build/Kidrah.app
if xattr -p com.apple.FinderInfo .build/Kidrah.app >/dev/null 2>&1; then
  xattr -d com.apple.FinderInfo .build/Kidrah.app
fi
codesign --verify .build/Kidrah.app
if [[ ! -e Kidrah.app && ! -L Kidrah.app ]]; then
  ln -s .build/Kidrah.app Kidrah.app
fi
echo "Built Kidrah.app and .build/extension"
