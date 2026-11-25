#!/usr/bin/env python3
"""Verify conversion completed and assets have not changed before bundling."""
import hashlib
import json
from pathlib import Path
import sys

directory = Path(sys.argv[1]).resolve()
manifest_path = directory / "manifest.json"
if not manifest_path.exists():
    sys.exit("error: Missing validated BirdNET assets. Run tools/convert_models.py as described in README.md.")
manifest = json.loads(manifest_path.read_text())
if manifest["version"] != "birdnet-v2.4-fp32-realfft-1" or manifest["labelCount"] != 6522:
    sys.exit("error: Unsupported model manifest.")
for name, expected in manifest["files"].items():
    file = (directory / name).resolve()
    if not file.is_relative_to(directory) or not file.is_file():
        sys.exit(f"error: Missing model artifact: {name}")
    if hashlib.sha256(file.read_bytes()).hexdigest() != expected:
        sys.exit(f"error: Model checksum mismatch: {name}; regenerate validated assets.")
for model in ["Acoustic", "Metadata"]:
    if not (directory / f"{model}.mlpackage").is_dir():
        sys.exit(f"error: Missing {model}.mlpackage; regenerate validated assets.")
print("Validated BirdNET asset checksums.")
