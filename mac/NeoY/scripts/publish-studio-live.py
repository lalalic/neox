#!/usr/bin/env python3
"""Verify pinned public dependencies; publish an owner-only immutable Live Lab release."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import stat
import subprocess
import tarfile
import tempfile

INPUTS = {
    "mediapipe.tgz": ("https://registry.npmjs.org/@mediapipe/tasks-vision/-/tasks-vision-0.10.14.tgz",
                      "3122ba7a70d414ffbb3a1bd194c370594a1bf1c90e467c375a5b8bd25be2c004", 10_000_000),
    "mediapipe.LICENSE": ("https://raw.githubusercontent.com/google-ai-edge/mediapipe/v0.10.14/LICENSE",
                          "8707eef0533987efc5b155d64761eeb6e20793f50b9bd1a68dad1cf4719d0ed8", 30_000),
    "three.tgz": ("https://registry.npmjs.org/three/-/three-0.160.1.tgz",
                  "d462f9bb4a53d0a75f5ebba49ec1c69847f166cd1bd6cbfdd98ce0b5b7988609", 10_000_000),
    "face-landmarker.task": ("https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task",
                              "64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff", 5_000_000),
}
APP_FILES = ("index.html", "studio.css", "app.mjs", "avatar.mjs", "tracking.mjs")


def ready(path, kind):
    info = path.lstat()
    return kind(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o077


def inputs(folder, fetch):
    for name, (url, digest, size) in INPUTS.items():
        dest = folder / name
        if fetch:
            subprocess.run(["/usr/bin/curl", "--fail", "--silent", "--show-error", "--proto", "=https",
                            "--max-time", "30", "--max-filesize", str(size), url, "-o", str(dest)], check=True)
        st = dest.lstat()
        if not stat.S_ISREG(st.st_mode) or not 0 < st.st_size <= size:
            raise ValueError(f"Unexpected dependency size: {name}")
        with dest.open("rb") as stream:
            h = hashlib.sha256()
            for data in iter(lambda: stream.read(1024 * 1024), b""):
                h.update(data)
            if h.hexdigest() != digest:
                raise ValueError(f"Unexpected dependency digest: {name}")


def unpack(package, members):
    with tarfile.open(package, "r:gz") as archive:
        for dest, (member, limit) in members.items():
            item = archive.getmember(member)
            if not item.isfile() or not 0 < item.size <= limit:
                raise ValueError(f"Unexpected member: {member}")
            with archive.extractfile(item) as src:
                yield dest, src.read()


def assets(source, deps):
    for name in APP_FILES:
        data = (source / name).read_bytes()
        if not 0 < len(data) <= 160_000:
            raise ValueError(f"Unexpected source size: {name}")
        yield name, data
    yield "face.task", (deps / "face-landmarker.task").read_bytes()
    yield "MediaPipe.LICENSE", (deps / "mediapipe.LICENSE").read_bytes()
    yield from unpack(deps / "three.tgz", {"three.mjs": ("package/build/three.module.min.js", 900_000),
                                          "Three.LICENSE": ("package/LICENSE", 30_000)})
    vision = {"vision.mjs": ("package/vision_bundle.mjs", 300_000)}
    for variant in ("vision_wasm_internal", "vision_wasm_nosimd_internal"):
        for ext, cap in ((".js", 500_000), (".wasm", 16_000_000)):
            name = variant + ext
            vision[name] = ("package/wasm/" + name, cap)
    yield from unpack(deps / "mediapipe.tgz", vision)


def publish(source, target, deps):
    os.umask(0o077)
    initial = not os.path.lexists(target)
    root = Path(tempfile.mkdtemp(prefix=".studio-live-", dir=target.parent)) if initial else target
    if not ready(root, stat.S_ISDIR):
        raise ValueError("Expected owner-only Studio release root")
    stage = Path(tempfile.mkdtemp(prefix=".candidate-", dir=root))
    pending = None
    try:
        hashes = {}
        for name, payload in assets(source, deps):
            (stage / name).write_bytes(payload)
            hashes[name] = hashlib.sha256(payload).hexdigest()
        version = hashlib.sha256("\n".join(f"{name}:{hashes[name]}" for name in sorted(hashes)).encode()).hexdigest()
        final = root / version
        if os.path.lexists(final):
            if not ready(final, stat.S_ISDIR) or any(
                not ready(final / name, stat.S_ISREG) or
                hashlib.sha256((final / name).read_bytes()).hexdigest() != digest
                for name, digest in hashes.items()
            ):
                raise ValueError("Existing release does not match content")
        else:
            stage.rename(final)
        fd, pending = tempfile.mkstemp(prefix=".current-", dir=root)
        with os.fdopen(fd, "w") as out:
            out.write(version + "\n")
            out.flush()
            os.fsync(out.fileno())
        os.replace(pending, root / "current")
        if initial:
            root.rename(target)
        return version
    finally:
        if pending is not None:
            Path(pending).unlink(missing_ok=True)
        if stage.exists():
            shutil.rmtree(stage)
        if initial and root.exists():
            shutil.rmtree(root)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--root", type=lambda p: Path(p).expanduser(), required=True)
    p.add_argument("--deps", type=Path, help="Existing verified public dependencies (offline)")
    p.add_argument("--source", type=Path, default=Path(__file__).resolve().parents[1] / "StudioLive")
    args = p.parse_args()
    if not args.root.is_absolute() or args.root.name != "sprite-studio-live-web":
        p.error("--root must point to a private sprite-studio-live-web directory")
    if args.deps:
        inputs(args.deps, fetch=False)
        print(publish(args.source, args.root, args.deps))
    else:
        with tempfile.TemporaryDirectory(prefix="studio-live-deps-") as cache:
            folder = Path(cache)
            inputs(folder, fetch=True)
            print(publish(args.source, args.root, folder))


if __name__ == "__main__":
    main()
