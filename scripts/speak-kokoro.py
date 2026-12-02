import argparse
from pathlib import Path
import struct
import sys

import sherpa_onnx


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("speaker", type=int, choices=[*range(11, 20), *range(24, 28), 33, 34])
    speaker = parser.parse_args().speaker
    voices_root = Path(__file__).resolve().parent.parent / ".build/voices"
    for folder, weights in (("kokoro-int8-multi-lang-v1_0", "model.int8.onnx"),
                            ("kokoro-multi-lang-v1_0", "model.onnx")):
        root = voices_root / folder
        if all((root / file).is_file() for file in (weights, "voices.bin", "tokens.txt",
                                                    "lexicon-us-en.txt", "espeak-ng-data/phondata")):
            break
    else:
        raise RuntimeError("Kokoro voice files are missing.")
    voice = sherpa_onnx.OfflineTtsKokoroModelConfig(
        model=str(root / weights),
        voices=str(root / "voices.bin"),
        tokens=str(root / "tokens.txt"),
        data_dir=str(root / "espeak-ng-data"),
        lexicon=str(root / "lexicon-us-en.txt"),
    )
    model = sherpa_onnx.OfflineTtsModelConfig(kokoro=voice, num_threads=2)
    config = sherpa_onnx.OfflineTtsConfig(model=model, max_num_sentences=2)
    if not config.validate():
        raise RuntimeError("Kokoro voice files are missing.")
    text = sys.stdin.read(2400).strip()
    audio = sherpa_onnx.OfflineTts(config).generate(text, sid=speaker, speed=1.0)
    if len(audio.samples) == 0:
        raise RuntimeError("The voice returned no audio.")
    pcm = bytearray(len(audio.samples) * 2)
    for index, sample in enumerate(audio.samples):
        struct.pack_into("<h", pcm, index * 2, int(max(-1, min(1, sample)) * 32767))
    sys.stdout.buffer.write(struct.pack(
        "<4sI4s4sIHHIIHH4sI", b"RIFF", 36 + len(pcm), b"WAVE", b"fmt ", 16,
        1, 1, audio.sample_rate, audio.sample_rate * 2, 2, 16, b"data", len(pcm)
    ))
    sys.stdout.buffer.write(pcm)


if __name__ == "__main__":
    main()
