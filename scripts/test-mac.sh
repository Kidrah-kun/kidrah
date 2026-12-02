#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/cache
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache"
swift_flags=(-swift-version 6 -parse-as-library -module-cache-path "$PWD/.build/cache")
whisper_build_object="$PWD/.build/WhisperBridge-test.o"
source scripts/whisper-build-flags.sh
swiftc "${swift_flags[@]}" -o .build/evaluate-wake mac/WakeListener.swift mac/OfflineSpeech.swift mac/KidrahWorkspace.swift scripts/evaluate-wake.swift "${whisper_flags[@]}"
.build/evaluate-wake
swiftc "${swift_flags[@]}" -o .build/evaluate-quick-tools mac/QuickTools.swift mac/InteractiveSkills.swift mac/ChromeCommand.swift mac/ScreenCommands.swift scripts/evaluate-quick-tools.swift
.build/evaluate-quick-tools
swiftc "${swift_flags[@]}" -o .build/evaluate-music mac/MusicReactions.swift scripts/evaluate-music.swift
.build/evaluate-music
if [[ "${1:-}" == "--music" ]]; then
  .build/evaluate-music --classifier
fi
swiftc "${swift_flags[@]}" -o .build/evaluate-companion mac/Dialogue.swift mac/DesktopPlacement.swift mac/KidrahCharacter.swift mac/ScreenReactions.swift scripts/evaluate-companion.swift
.build/evaluate-companion "${1:-}"
if [[ "${1:-}" == "--audio" || "${1:-}" == "--droid" ]]; then
  swiftc "${swift_flags[@]}" -o .build/evaluate-voice mac/VoiceOptions.swift mac/PocketVoice.swift mac/DroidSpeech.swift mac/KidrahVoice.swift mac/KidrahWorkspace.swift mac/Dialogue.swift scripts/evaluate-voice.swift
  .build/evaluate-voice "${1:-}"
fi
