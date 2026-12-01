#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Stage the Android engine's offline Whisper models from the shared inventory."""

import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import shutil
import tempfile


android = Path(__file__).resolve().parents[1]
root = android.parents[2]
inventory = json.loads((root / "ios" / "bundled-models.json").read_text())
output = android / "app" / "build" / "generated" / "nousCutModelAssets"
output.mkdir(parents=True, exist_ok=True)
models = [
    model
    for model in inventory
    if PurePosixPath(model["destination"]).parent == PurePosixPath("whisper-models")
]
if not models:
    raise SystemExit("The shared inventory has no Whisper models.")

with tempfile.TemporaryDirectory(dir=output) as staging:
    staging = Path(staging)
    manifest = []
    for model in models:
        source = root / model["source"]
        relative = PurePosixPath(model["destination"])
        if not relative.name.startswith("ggml-") or relative.suffix != ".bin":
            raise SystemExit(f"Unexpected Whisper model path: {relative}")
        if source.stat().st_size != model["bytes"]:
            raise SystemExit(f"Incorrect model size: {source}")
        destination = staging.joinpath(*relative.parts)
        destination.parent.mkdir(parents=True, exist_ok=True)
        digest = hashlib.sha256()
        with source.open("rb") as model_file, destination.open("wb") as asset:
            for chunk in iter(lambda: model_file.read(1024 * 1024), b""):
                digest.update(chunk)
                asset.write(chunk)
        if digest.hexdigest() != model["sha256"]:
            raise SystemExit(f"Model checksum mismatch: {source}")
        manifest.append({
            "path": str(relative),
            "bytes": model["bytes"],
            "sha256": model["sha256"],
        })
    (staging / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    current = output / "models"
    if current.exists():
        shutil.rmtree(current)
    os.rename(staging, current)
print(f"Staged {len(manifest)} offline models ({sum(m['bytes'] for m in manifest):,} bytes).")
