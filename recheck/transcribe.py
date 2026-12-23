"""End-of-day transcription. Usage: transcribe.py <16 kHz mono 16-bit raw sound> <model> <language>
Prints a JSON list of {"text", "start", "end"}. Runs entirely on this Mac."""
import json
import os
import sys

os.environ.setdefault("HF_HUB_OFFLINE", "1")

import mlx_whisper  # noqa: E402
import numpy as np  # noqa: E402

sound = np.fromfile(sys.argv[1], dtype=np.int16).astype(np.float32) / 32768.0
result = mlx_whisper.transcribe(
    sound,
    path_or_hf_repo=sys.argv[2],
    language=sys.argv[3],
    word_timestamps=True,
    condition_on_previous_text=False,
    verbose=None,
)
words = [
    {"text": w["word"].strip(), "start": float(w["start"]), "end": float(w["end"])}
    for s in result["segments"]
    for w in s.get("words", [])
]
json.dump(words, sys.stdout)
