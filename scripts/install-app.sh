#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

bundle="$PWD/.build/Kidrah.app"
destination=/Applications/Kidrah.app
if [[ -L "$destination" ]] ||
   { [[ -e "$destination" ]] &&
     [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$destination/Contents/Info.plist" 2>/dev/null)" != dev.kidrah.local ]]; }; then
  echo "A different app already occupies $destination." >&2
  exit 1
fi

/usr/bin/codesign --verify "$bundle"
/usr/bin/ditto --noextattr "$bundle" "$destination"
if /usr/bin/xattr -p com.apple.FinderInfo "$destination" >/dev/null 2>&1; then
  /usr/bin/xattr -d com.apple.FinderInfo "$destination"
fi
/usr/bin/codesign --verify --strict "$destination"
printf 'Installed %s\n' "$destination"
