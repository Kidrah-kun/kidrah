# Sourced from the Swift build and test scripts, with the repository as cwd.
whisper_flags=()
for brew_prefix in /opt/homebrew /usr/local; do
  whisper_root="$brew_prefix/opt/whisper.cpp"
  whisper_library="$whisper_root/lib/libwhisper.dylib"
  ggml_headers="$brew_prefix/opt/ggml/include"
  if [[ -f "$whisper_root/include/whisper.h" && -f "$ggml_headers/ggml.h" && -f "$whisper_library" ]]; then
    # Bind to the library version whose headers built this bridge. A Homebrew
    # upgrade can remove it, in which case Swift falls back to whisper-cli.
    clang -O2 -Werror -mmacosx-version-min=15.0 -I "$whisper_root/include" -I "$ggml_headers" \
      "-DKIDRAH_WHISPER_LIBRARY=\"$(realpath "$whisper_library")\"" \
      -c mac/WhisperBridge.c -o "$whisper_build_object"
    whisper_flags=(-D KIDRAH_WHISPER -import-objc-header mac/WhisperBridge.h "$whisper_build_object")
    break
  fi
done
