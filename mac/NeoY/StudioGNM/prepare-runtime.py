"""Explicit arm64 macOS setup. Runtime never downloads a model."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
from urllib.request import urlopen

HERE = Path(__file__).resolve().parent
REVISION = "786bc242b0c37c40009c585baf5de4a3ee1c4539"


def run(*cmd, **kwargs):
    subprocess.run(cmd, check=True, **kwargs)


def prepare(destination):
    if platform.system() != "Darwin" or platform.machine() != "arm64" or sys.version_info[:2] != (3, 12):
        raise ValueError("Use arm64 macOS Python 3.12")
    uv = shutil.which("uv")
    if uv is None:
        raise ValueError("uv is required to install the pinned arm64 lock file")
    if not destination.is_absolute() or destination.exists() or destination.is_symlink():
        raise ValueError("Choose an absolute, new owner-private runtime directory")
    if shutil.disk_usage(destination.parent).free < 5 * 1024**3:
        raise ValueError("The prepared runtime needs at least 5 GiB of available working storage")
    os.umask(0o077)
    destination.mkdir(mode=0o700)
    upstream = destination/"upstream"
    venv = destination/".venv"
    weights = destination/"weights"
    try:
        run("/usr/bin/git", "init", "-q", str(upstream))
        run("/usr/bin/git", "-C", str(upstream), "fetch", "--depth=1", "https://github.com/google/GNM.git", REVISION)
        run("/usr/bin/git", "-C", str(upstream), "checkout", "--detach", "FETCH_HEAD")
        run(sys.executable, "-m", "venv", str(venv))
        run(uv, "pip", "sync", "--only-binary", ":all:", "--no-cache", "--python",
            str(venv/"bin/python"), str(HERE/"requirements-macos-arm64.lock"))
        for entry in json.loads((HERE/"checkpoints.json").read_text()):
            target = weights/entry["relative"]
            target.parent.mkdir(parents=True, exist_ok=True)
            url = f"https://huggingface.co/{entry['officialRepo']}/resolve/{entry['revision']}/{target.name}"
            digest, written = hashlib.sha256(), 0
            with urlopen(url, timeout=60) as incoming, target.open("xb") as out:
                while block := incoming.read(256 * 1024):
                    written += len(block)
                    if written > entry["size"]:
                        raise ValueError("The upstream checkpoint is larger than expected")
                    digest.update(block)
                    out.write(block)
            if written != entry["size"] or digest.hexdigest() != entry["sha256"]:
                raise ValueError("The upstream checkpoint does not match its pinned digest")
        print("Pinned GNM runtime prepared")
    except BaseException:
        # Only remove the exact install directory created by this command.
        shutil.rmtree(destination)
        raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--destination", type=Path, required=True)
    prepare(parser.parse_args().destination)
