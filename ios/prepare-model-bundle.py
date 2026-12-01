#!/usr/bin/env python3
"""Validate and optionally stage the offline model files for the iOS app."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import shutil

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--profile", choices=("standard", "full"), default="standard")
parser.add_argument("output", nargs="?", type=Path)
args = parser.parse_args()

root = Path(__file__).resolve().parent.parent
manifest = root / "ios" / "bundled-models.json"
inventory = json.loads(manifest.read_text())
if not isinstance(inventory, list) or not inventory:
    raise SystemExit("The offline model manifest is empty or invalid")
models = [model for model in inventory if args.profile == "full" or model.get("standard") is True]
if not models:
    raise SystemExit(f"No models configured for the {args.profile} profile")

destinations = set()
for model in models:
    source = PurePosixPath(model["source"])
    destination = PurePosixPath(model["destination"])
    if (source.is_absolute() or destination.is_absolute()
            or any(part in ("", ".", "..") for part in source.parts + destination.parts)
            or str(destination) in destinations):
        raise SystemExit(f"Invalid or duplicate model path: {model}")
    destinations.add(str(destination))
    path = root.joinpath(*source.parts)
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            digest.update(chunk)
    if path.stat().st_size != model["bytes"] or digest.hexdigest() != model["sha256"]:
        raise SystemExit(f"Offline model failed verification: {path}")
    if args.output is not None:
        target = args.output.joinpath(*destination.parts)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(path, target)

if args.output is not None:
    (args.output / "bundled-models.json").write_text(json.dumps(models, indent=2) + "\n")
