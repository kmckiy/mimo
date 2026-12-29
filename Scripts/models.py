#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Populate the offline model bundle, or check an existing bundle without network access."""

import argparse
import gzip
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from typing import Optional
from urllib.parse import urlsplit


ROOT = Path(__file__).resolve().parents[1]
TINY_BASE = (
    "https://raw.githubusercontent.com/dkaraush/tinyasr/"
    "5ee3fa3c24119d34ef9789da3b27111e1c1d40c8/models/"
)
BLOCK = 1024 * 1024
ATTEMPTS = 4


@dataclass(frozen=True)
class Digest:
    size: int
    sha256: str

    def matches(self, path: Path) -> bool:
        if not path.is_file() or path.stat().st_size != self.size:
            return False
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(BLOCK), b""):
                digest.update(chunk)
        return digest.hexdigest() == self.sha256


@dataclass(frozen=True)
class Asset:
    path: Path
    url: str
    unpacked: Digest
    compressed: Optional[Digest] = None


def manifest():
    yield Asset(
        Path("tiny/en-ru-uk.tzf"), TINY_BASE + "en-ru-uk.tzf.gz",
        Digest(38257705, "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69"),
        Digest(33400935, "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"),
    )
    yield Asset(
        Path("tiny/silero_vad.onnx"), TINY_BASE + "silero_vad.onnx.gz",
        Digest(2204103, "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31"),
        Digest(1936861, "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"),
    )
    name = "ggml-large-v3-turbo-q5_0.bin"
    yield Asset(
        Path("whisper", name),
        "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/" + name,
        Digest(574041195, "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
    )
    entries = json.loads((ROOT / "Engines/Parakeet/files.json").read_text(encoding="utf-8"))
    seen = set()
    for entry in entries:
        path = Path(entry["path"])
        url = entry["url"]
        if (path.is_absolute() or not path.parts or ".." in path.parts or path in seen
                or urlsplit(url).scheme != "https" or not urlsplit(url).hostname
                or not re.fullmatch(r"[a-f0-9]{64}", entry["sha256"])
                or not isinstance(entry["size"], int) or entry["size"] <= 0):
            raise ValueError(f"Invalid Parakeet manifest entry: {path}")
        seen.add(path)
        yield Asset(Path("parakeet") / path, url, Digest(entry["size"], entry["sha256"]))
    if len(seen) != 21:
        raise ValueError("Expected 21 files in the Parakeet v3 manifest")


def download(asset: Asset, destination: Path) -> None:
    # Keep incomplete data off the final path. The old file survives failed attempts.
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".mimo-", dir=destination.parent) as tmp:
        staged = Path(tmp) / "model"
        payload = Path(tmp) / "model.gz" if asset.compressed else staged
        # macOS curl uses the system trust store. Disable user curlrc and HTTP redirects.
        command = [
            "/usr/bin/curl", "-q", "--fail", "--silent", "--show-error", "--location",
            "--proto", "=https", "--proto-redir", "=https", "--max-redirs", "8",
            "--connect-timeout", "20", "--max-time", "1200",
            "--speed-limit", "1024", "--speed-time", "60",
            "--max-filesize", str((asset.compressed or asset.unpacked).size),
            "--output", str(payload), asset.url,
        ]
        try:
            subprocess.run(command, check=True, timeout=1220)
        except subprocess.CalledProcessError as error:
            raise ValueError(f"curl failed with status {error.returncode}") from error
        except subprocess.TimeoutExpired as error:
            raise ValueError("download timed out") from error
        if asset.compressed:
            if not asset.compressed.matches(payload):
                raise ValueError("gzip size or SHA-256 mismatch")
            with gzip.open(payload, "rb") as src, staged.open("wb") as out:
                shutil.copyfileobj(src, out, length=BLOCK)
        if not asset.unpacked.matches(staged):
            raise ValueError("model size or SHA-256 mismatch")
        os.replace(staged, destination)


def ensure(asset: Asset, output: Path, verify_only: bool) -> None:
    target = output / asset.path
    if asset.unpacked.matches(target):
        return
    if verify_only:
        raise ValueError("missing file or size/SHA-256 mismatch")
    if not target.parent.resolve().is_relative_to(output):
        raise ValueError("output path escapes the model directory")
    for attempt in range(1, ATTEMPTS + 1):
        print(f"Downloading {asset.path} ({attempt}/{ATTEMPTS})", file=sys.stderr, flush=True)
        try:
            download(asset, target)
            return
        except (ValueError, gzip.BadGzipFile, EOFError) as error:
            if attempt == ATTEMPTS:
                raise
            print(f"{asset.path}: {error}. Retrying…", file=sys.stderr, flush=True)
            time.sleep(2 ** attempt)


def write_catalog(path: Path) -> None:
    """The signed app and the optional full build share a single pinned manifest."""
    records = []
    for asset in manifest():
        record = dict(model=asset.path.parts[0], path=asset.path.relative_to(asset.path.parts[0]).as_posix(),
                      url=asset.url, size=asset.unpacked.size, sha256=asset.unpacked.sha256)
        if asset.compressed:
            record.update(gzipSize=asset.compressed.size, gzipSHA256=asset.compressed.sha256)
        records.append(record)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(records, sort_keys=True, indent=2) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output_models_dir", type=Path, nargs="?")
    parser.add_argument("--write-catalog", type=Path, metavar="PATH", help="Export the manifest without downloading models")
    parser.add_argument("--verify-only", action="store_true", help="Never download or write files")
    args = parser.parse_args()
    if args.write_catalog:
        if args.output_models_dir or args.verify_only:
            parser.error("--write-catalog accepts only a destination file")
        write_catalog(args.write_catalog)
        return 0
    if not args.output_models_dir:
        parser.error("output_models_dir is required")
    output = args.output_models_dir.expanduser().resolve()
    try:
        assets = list(manifest())
    except (OSError, ValueError, TypeError, KeyError) as error:
        print(f"Invalid model manifest: {error}", file=sys.stderr)
        return 1
    failures = 0
    with ThreadPoolExecutor(max_workers=4) as pool:
        jobs = {pool.submit(ensure, asset, output, args.verify_only): asset for asset in assets}
        for job, asset in jobs.items():
            try:
                job.result()
            except (OSError, ValueError, EOFError) as error:
                print(f"{asset.path}: {error}", file=sys.stderr)
                failures += 1
    if failures:
        print(f"Model verification failed for {failures} files.", file=sys.stderr)
        return 1
    print(f"Verified {len(assets)} model files ({sum(a.unpacked.size for a in assets)} bytes).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
