#!/usr/bin/env python3
"""Publish Studio's private static release atomically, without a daemon restart."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import tempfile

FILES = (
    "SpriteStudio.html", "SpriteStudioStyle.css", "SpriteStudioApp.mjs",
    "SpriteStudioCartoon.mjs", "SpriteStudioChibi.mjs", "SpriteStudioChibiSample.mjs",
    "SpriteStudioPrompts.json", "SpriteStudioGNM.mjs",
)


def trusted(path, kind):
    info = path.lstat()
    return kind(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o077


def publish(source, target):
    os.umask(0o077)
    payload = {name: (source / name).read_bytes() for name in FILES}
    if not all(0 < len(data) <= (16384 if name.endswith(".json") else 400000)
               for name, data in payload.items()):
        raise ValueError("Studio file size outside release bounds")
    prompts = json.loads(payload["SpriteStudioPrompts.json"])
    if not isinstance(prompts.get("base"), str) or not prompts["base"].strip() \
            or not isinstance(prompts.get("presets"), dict) \
            or not all(isinstance(k, str) and isinstance(v, str) and v.strip()
                       for k, v in prompts["presets"].items()) or "comic" not in prompts["presets"]:
        raise ValueError("Invalid Studio prompt catalog")
    digest = hashlib.sha256()
    for name in FILES:
        digest.update(name.encode() + b"\0" + hashlib.sha256(payload[name]).digest())
    revision = digest.hexdigest()
    # The first release must not expose an incomplete root. Subsequent releases
    # publish a new immutable directory before atomically changing the pointer.
    initial = not os.path.lexists(target)
    root = Path(tempfile.mkdtemp(prefix=".studio-web-", dir=target.parent)) if initial else target
    if not trusted(root, stat.S_ISDIR):
        raise ValueError("Studio release root must be owner-private")
    stage = Path(tempfile.mkdtemp(prefix=".release-", dir=root))
    try:
        for name, data in payload.items():
            (stage / name).write_bytes(data)
        destination = root / revision
        if os.path.lexists(destination):
            if not trusted(destination, stat.S_ISDIR) or not all(
                    trusted(destination / name, stat.S_ISREG)
                    and (destination / name).read_bytes() == data for name, data in payload.items()):
                raise ValueError("Existing Studio release does not match its revision")
        else:
            stage.rename(destination)
        fd, pending = tempfile.mkstemp(prefix=".current-", dir=root)
        with os.fdopen(fd, "w") as out:
            out.write(revision + "\n")
            out.flush()
            os.fsync(out.fileno())
        os.replace(pending, root / "current")
        if initial:
            root.rename(target)
    finally:
        if stage.exists():
            shutil.rmtree(stage)
        if initial and root.exists():
            shutil.rmtree(root)
    return revision


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=Path(__file__).resolve().parents[1] / "Resources")
    parser.add_argument("--root", type=Path, required=True)
    args = parser.parse_args()
    if not args.root.is_absolute() or args.root.name != "sprite-studio-web":
        parser.error("--root must be the absolute private sprite-studio-web deployment directory")
    print(publish(args.source, args.root))


if __name__ == "__main__":
    main()
