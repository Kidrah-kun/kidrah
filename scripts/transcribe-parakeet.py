"""Run a warm Parakeet recognizer over stdin/stdout, without an audio file."""
import base64
import json
import socket
import sys
from pathlib import Path

# Downloads belong to explicit setup. A recognition worker can only use local sockets.
original_socket = socket.socket


class OfflineSocket(original_socket):
    def __init__(self, family=socket.AF_INET, *args, **kwargs):
        if family in (socket.AF_INET, socket.AF_INET6):
            raise OSError("Kidrah transcription is offline")
        super().__init__(family, *args, **kwargs)


socket.socket = OfflineSocket

def reject_dns(*_args, **_kwargs):
    raise OSError("Kidrah transcription is offline")

socket.getaddrinfo = reject_dns
socket.gethostbyname = reject_dns
socket.gethostbyname_ex = reject_dns
socket.gethostbyaddr = reject_dns


def main():
    import mlx.core as mx
    import numpy as np
    from parakeet_mlx import DecodingConfig, from_pretrained
    from parakeet_mlx.audio import get_logmel

    folder = Path(sys.argv[1]).resolve(strict=True)
    if not folder.is_dir():
        return 1
    model = from_pretrained(str(folder))
    if model.preprocessor_config.sample_rate != 16000:
        return 1
    def decode(payload):
        if len(payload) > 650000:
            raise ValueError("Audio request is too large")
        pcm = base64.b64decode(payload.rstrip(b"\r\n"), validate=True)
        if len(pcm) < 512 or len(pcm) % 2:
            raise ValueError("Expected mono PCM16")
        samples = mx.array(np.frombuffer(pcm, dtype="<i2").astype(np.float32) / 32768.0)
        mel = get_logmel(samples, model.preprocessor_config)
        result = model.generate(mel, decoding_config=DecodingConfig())[0]
        return {"text": result.text.strip()}

    for line in sys.stdin.buffer:
        try:
            response = decode(line)
        except Exception:
            response = {}
        print(json.dumps(response, ensure_ascii=False), flush=True)
        del line, response
    return 0


if __name__ == "__main__":
    sys.exit(main())
