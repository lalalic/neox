#!/usr/bin/env python3
"""Install a pinned FrameAtlas *private* offline cache, never publish the corpus.

Only literal JSON from the pinned atlas.js and exact git blobs for its thumbnail
images are read; no upstream JavaScript, hooks, scripts or dependencies execute.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

REV = "fbaf6a9cb6c64d39ffa0eb869817445d5b25f379"
SHA = "b3e1f1451019e3233090076aadd06b3ebb27a2d38fe79fbe2321bef3544884d2"
SOURCE = "https://github.com/lhlGitHub/frame-atlas"
IDS = [str(i) for i in [*range(101, 114), *range(201, 220)]]


def git(root, *args):
    return subprocess.check_output(["git", "-C", str(root), *args], timeout=120)


def blob(root, filename):
    # Refuse symlink/submodule tree entries; use the content of the pinned tree,
    # not mutable checked-out files or an upstream URL from the corpus.
    info = git(root, "ls-tree", REV, "--", filename).decode().split()
    if len(info) != 4 or info[:2] != ["100644", "blob"] or info[3] != filename:
        raise ValueError("Unexpected upstream file type")
    return git(root, "show", REV + ":" + filename)


def bounded(value, maxbytes, allow_empty=False):
    if not isinstance(value, str) or len(value.encode()) > maxbytes or (not allow_empty and not value.strip()):
        raise ValueError("Invalid Atlas text field")
    return value


def install(root, dest):
    if git(root, "rev-parse", REV).decode().strip() != REV:
        raise ValueError("Cannot resolve pinned source")
    raw = blob(root, "atlas.js")
    if hashlib.sha256(raw).hexdigest() != SHA:
        raise ValueError("Atlas data checksum mismatch")
    script = raw.decode("utf-8")
    if not script.startswith("const ATLAS="):
        raise ValueError("Expected literal Atlas JSON")
    rows, end = json.JSONDecoder().raw_decode(script[len("const ATLAS="):])
    if script[len("const ATLAS=") + end:].strip() != ";" or not isinstance(rows, list) or [r.get("id") for r in rows] != IDS:
        raise ValueError("Unexpected Atlas styles or source format")
    if dest.exists() or dest.is_symlink():
        raise FileExistsError("Private cache already exists; retain it for rollback before installing a replacement")
    dest.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.TemporaryDirectory(prefix=".atlas-", dir=dest.parent) as tmp:
        staging = Path(tmp) / "cache"
        staging.mkdir(mode=0o700)
        out = []
        for i, row in enumerate(rows, 1):
            original = IDS[i - 1]
            image_meta = row["images"]
            scene_prompts = row["scenes"]
            if not isinstance(image_meta, list) or not isinstance(scene_prompts, list) or len(image_meta) not in (1, 2) or len(image_meta) != len(scene_prompts):
                raise ValueError("Invalid Atlas examples")
            images = []
            for j, im in enumerate(image_meta, 1):
                filename = im.get("thumb")
                if not isinstance(filename, str) or not re.fullmatch(r"images/" + original + r"[a-z]-sm\.webp", filename):
                    raise ValueError("Unexpected Atlas thumbnail path")
                data = blob(root, filename)
                if not (256 < len(data) < 262_144 and data[:4] == b"RIFF" and data[8:12] == b"WEBP" and int.from_bytes(data[4:8], "little") + 8 == len(data)):
                    raise ValueError("Invalid or oversized thumbnail")
                name = f"{i}-{j}.webp"
                (staging / name).write_bytes(data)
                images.append({"name": name, "sha256": hashlib.sha256(data).hexdigest()})
            out.append({
                "id": i, "sourceID": original, "name": bounded(row["name"], 180),
                "english": bounded(row["en"], 180), "group": bounded(row["category"], 100),
                "recipe": bounded(row["style"], 2000),
                "note": bounded(row["note"], 1500, True), "caption": bounded(row["caption"], 300, True),
                "scenes": [bounded(scene, 3500) for scene in scene_prompts], "images": images,
                "negative": bounded(row.get("negative", ""), 1200, True),
            })
        manifest = json.dumps({"source": SOURCE, "revision": REV, "styles": out}, ensure_ascii=False, separators=(",", ":")).encode()
        if not (16_000 < len(manifest) <= 160_000) or sum(len(v["images"]) for v in out) != 33:
            raise ValueError("Unexpected private cache size")
        (staging / "catalog.json").write_bytes(manifest)
        staging.rename(dest)
    print(f"Installed private FrameAtlas cache: 32 styles, 33 thumbnails; pinned {REV[:12]}")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--source", type=Path, help="existing Git clone containing the pinned commit")
    p.add_argument("--destination", type=Path, required=True, help="owner-private cache directory (must not already exist)")
    args = p.parse_args()
    os.umask(0o077)
    if args.source:
        install(args.source.resolve(strict=True), args.destination.absolute())
    else:
        with tempfile.TemporaryDirectory(prefix="frameatlas-source-") as tmp:
            repo = Path(tmp) / "repo"
            subprocess.run(["git", "clone", "--no-checkout", SOURCE + ".git", str(repo)], check=True, timeout=180)
            install(repo, args.destination.absolute())


if __name__ == "__main__":
    main()
