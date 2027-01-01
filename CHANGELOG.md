# Release history

## 0.3.2

Pad an incomplete microphone lead-in before offline decoding. Preserve existing speech timers and reject “okay” as a wake word. Handle standalone K wrapped as a heading by Whisper. Added a repeatable six-clip speech test.

## 0.3.1

Support macOS system Bash when optional Whisper headers are absent. The prior archive built on a Mac with the headers installed but could stop before Swift compilation on a fresh machine.

## 0.3.0

Added interruption by push-to-talk, history controls, local time and date skills, and a parser benchmark.
