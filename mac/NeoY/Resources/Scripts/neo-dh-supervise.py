#!/usr/bin/env python3
"""Durable local Playground attempt receipt; never resubmit when reattached."""
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time


def write(path, fields):
    fd, name = tempfile.mkstemp(prefix=".attempt-", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as stream:
            json.dump(fields, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def supervise(token, timeout, command):
    if not re.fullmatch(r"[a-f0-9-]{36}", token) or not (1 <= timeout <= 52_200):
        raise ValueError("invalid attempt")
    os.umask(0o077)
    receipt = Path(f"attempt-{token}.json")
    stop = Path(f"attempt-{token}.stop")
    with open(".local-run.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if receipt.exists():
            raise RuntimeError("This attempt already has a receipt. Do not run again.")
        write(receipt, {"token": token, "state": "running", "updated": time.time()})
        ending = None
        child = None
        code = 1
        interrupted = False

        def handler(*_):
            nonlocal interrupted
            interrupted = True

        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, handler)
        try:
            if stop.exists():
                ending = "stopped"
                return 130
            # Separate group includes local grandchildren; cancel gracefully so
            # provider adapters can clean leases before force termination.
            child = subprocess.Popen(command, stdin=subprocess.DEVNULL, start_new_session=True)
            deadline = time.monotonic() + timeout
            pulse = time.monotonic()
            while child.poll() is None:
                if time.monotonic() - pulse >= 5:
                    write(receipt, {"token": token, "state": "running", "updated": time.time()})
                    pulse = time.monotonic()
                if stop.exists() or interrupted or time.monotonic() >= deadline:
                    ending = "stopped" if stop.exists() or interrupted else "timeout"
                    write(receipt, {"token": token, "state": "stopping", "updated": time.time()})
                    os.killpg(child.pid, signal.SIGINT)
                    try:
                        child.wait(timeout=90)
                    except subprocess.TimeoutExpired:
                        os.killpg(child.pid, signal.SIGTERM)
                        try:
                            child.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            os.killpg(child.pid, signal.SIGKILL)
                            child.wait()
                    return 130 if ending == "stopped" else 124
                time.sleep(.25)
            code = child.returncode
            if code == 0:
                # A provider's successful status is not a deliverable. Decode
                # the entire local video/audio and reject corrupted frames.
                result = Path("result.mp4")
                if not result.is_file() or result.is_symlink() or result.stat().st_size == 0:
                    code = 66
                else:
                    write(receipt, {"token": token, "state": "verifying", "updated": time.time()})
                    verified = subprocess.run([
                        "ffmpeg", "-v", "error", "-xerror", "-nostdin",
                        "-protocol_whitelist", "file,pipe", "-i", str(result), "-map", "0:v:0",
                        "-map", "0:a:0", "-f", "null", "-"
                    ], timeout=180)
                    code = verified.returncode
                    if code != 0:
                        result.rename(Path(f"invalid-{token}.mp4"))
            return code
        except (OSError, subprocess.SubprocessError):
            code = 1
            return code
        finally:
            if child is not None and child.poll() is None:
                try:
                    os.killpg(child.pid, signal.SIGTERM)
                    child.wait(timeout=10)
                except (ProcessLookupError, subprocess.SubprocessError):
                    pass
            if ending is None:
                ending = "done" if code == 0 else "failed"
            write(receipt, {"token": token, "state": ending, "code": code, "updated": time.time()})


if __name__ == "__main__":
    sys.exit(supervise(sys.argv[1], float(sys.argv[2]), sys.argv[3:]))
