# /// script
# requires-python = ">=3.11"
# dependencies = [
#     "mlx-audio>=0.6.10",
# ]
# ///
"""Transcription worker for WA Transcriber.

Launched by the native (Swift) app and kept alive so the model is loaded only once.
Protocol: one JSON line per request on stdin, one JSON line per response on stdout.

  -> {"id": 123, "path": "/…/x.opus", "language": "it" | null}
  <- {"id": 123, "text": "…", "language": "it" | null}   or   {"id": 123, "error": "…"}

The model does not report the language it detected, so "language" is the requested one.

Manual test:  uv run worker/worker.py --file audio.opus
"""

import json
import os
import sys
from pathlib import Path

MODEL = os.environ.get("WA_MODEL", "mlx-community/cohere-transcribe-2.0-6bit")

# mlx-audio needs ffmpeg to decode audio
os.environ["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + os.environ.get("PATH", "")
# If the model is already cached, don't touch the network
_cache = Path.home() / ".cache/huggingface/hub" / ("models--" + MODEL.replace("/", "--"))
if _cache.exists():
    os.environ.setdefault("HF_HUB_OFFLINE", "1")
os.environ.setdefault("TQDM_DISABLE", "1")

import mlx.core as mx  # noqa: E402
import numpy as np  # noqa: E402
from mlx_audio.stt.utils import load_model  # noqa: E402

# Without a cap MLX keeps freed buffers for reuse: 12 GB after 60 voice messages with the 8-bit model,
# against 3.6 GB with a 0.5 GB cap, at the same speed.
mx.set_cache_limit(512 * 2**20)
model = load_model(MODEL)


def transcribe(path: str, language: str | None) -> tuple[str, str | None]:
    return model.generate(path, language=language or "auto").text.strip(), language


def serve() -> None:
    out = sys.stdout
    # Compile the kernels before reporting ready: one second of silence.
    model.generate(np.zeros(16_000, dtype=np.float32), language="auto")
    print(json.dumps({"ready": True}), file=out, flush=True)
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            job = json.loads(line)
        except ValueError:
            continue
        try:
            text, lang = transcribe(job["path"], job.get("language"))
            resp = {"id": job.get("id"), "text": text, "language": lang}
        except Exception as e:  # noqa: BLE001
            resp = {"id": job.get("id"), "error": f"{type(e).__name__}: {e}"}
        print(json.dumps(resp, ensure_ascii=False), file=out, flush=True)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--file":
        t, l = transcribe(sys.argv[2], None)
        print(f"[{l or 'auto'}] {t}")
    else:
        serve()
