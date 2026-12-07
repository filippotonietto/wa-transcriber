# /// script
# requires-python = ">=3.11"
# dependencies = [
#     "mlx-whisper>=0.4",
# ]
# ///
"""Transcription worker for WA Transcriber.

Launched by the native (Swift) app and kept alive so the model is loaded only once.
Protocol: one JSON line per request on stdin, one JSON line per response on stdout.

  -> {"id": 123, "path": "/…/x.opus", "language": "it" | null}
  <- {"id": 123, "text": "…", "language": "it"}   or   {"id": 123, "error": "…"}

Manual test:  uv run worker/worker.py --file audio.opus
"""

import json
import os
import sys
from pathlib import Path

MODEL = os.environ.get("WA_MODEL", "mlx-community/whisper-large-v3-turbo")

# mlx-whisper needs ffmpeg to decode audio
os.environ["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + os.environ.get("PATH", "")
# If the model is already cached, don't touch the network
_cache = Path.home() / ".cache/huggingface/hub" / ("models--" + MODEL.replace("/", "--"))
if _cache.exists():
    os.environ.setdefault("HF_HUB_OFFLINE", "1")
os.environ.setdefault("TQDM_DISABLE", "1")

import mlx_whisper  # noqa: E402
import numpy as np  # noqa: E402


def transcribe(path: str, language: str | None) -> tuple[str, str | None]:
    r = mlx_whisper.transcribe(
        path,
        path_or_hf_repo=MODEL,
        language=language or None,
        condition_on_previous_text=False,  # fewer "hallucinated" repetitions
        verbose=None,
    )
    text = " ".join(s["text"].strip() for s in r.get("segments", [])).strip()
    return text or r.get("text", "").strip(), r.get("language")


def serve() -> None:
    out = sys.stdout
    # Load the model and compile the kernels before reporting ready: one second of silence.
    mlx_whisper.transcribe(np.zeros(16_000, dtype=np.float32), path_or_hf_repo=MODEL, verbose=None)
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
        print(f"[{l}] {t}")
    else:
        serve()
