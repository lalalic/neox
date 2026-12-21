"""Private local service for approved Studio PNG → Google GNM geometry.

Launch separately from Neo.app. No browser session, external transport, path
input, or desktop mutation. The native gateway supplies only reverified PNG
bytes; the fitting subprocess exits after each job to reclaim model memory.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import secrets
import signal
import stat
import struct
import subprocess
import sys
from threading import Lock
import time

MAX_PNG = 5 * 1024 * 1024
MAX_MESH = 2 * 1024 * 1024
PNG = b"\x89PNG\r\n\x1a\n"
MAX_HOLDS = 6
TTL = 15 * 60
MAX_FIT_SECONDS = 80
ROUTES = frozenset(("/fit/start", "/fit/status", "/fit/mesh", "/fit/cancel", "/health"))
DIGEST = re.compile(r"[0-9a-f]{64}\Z")
ID = re.compile(r"[0-9a-f]{48}\Z")
RESP = re.compile(r"resp_dots_[0-9a-f]{48}\Z")
ARTIFACT = re.compile(r"spv_[0-9a-f]{48}\Z")
HERE = Path(__file__).resolve().parent


def private_dir(root):
    root.mkdir(mode=0o700, exist_ok=True)
    s = root.lstat()
    if not stat.S_ISDIR(s.st_mode) or s.st_uid != os.getuid() or s.st_mode & 0o077:
        raise ValueError("Directory must be private to its owner")


def verify_runtime(runtime):
    private_dir(runtime)
    venv = runtime / ".venv/bin/python"
    upstream = runtime / "upstream"
    weights = runtime / "weights"
    if not venv.is_file() or not weights.is_dir() or not upstream.joinpath("gnm").is_dir():
        raise ValueError("Provision the pinned GNM runtime before starting")
    revision = subprocess.check_output(["/usr/bin/git", "-C", str(upstream), "rev-parse", "HEAD"], text=True).strip()
    if revision != "786bc242b0c37c40009c585baf5de4a3ee1c4539":
        raise ValueError("Wrong GNM upstream revision")
    if subprocess.check_output(["/usr/bin/git", "-C", str(upstream), "status", "--porcelain", "--untracked-files=no"]):
        raise ValueError("Pinned GNM checkout has modified tracked files")


@dataclass
class Job:
    id: str
    digest: str
    selection: tuple
    deadline: float
    status: str = "running"
    mesh: bytes | None = None
    mesh_sha: str | None = None
    fit_seconds: float | None = None
    process: subprocess.Popen | None = None


class Fits:
    def __init__(self, runtime, fit_seconds=MAX_FIT_SECONDS):
        self.runtime = runtime
        self.fit_seconds = fit_seconds
        self.jobs = {}
        self.guard = Lock()
        self.worker = ThreadPoolExecutor(max_workers=1)

    def purge(self, now):
        for job_id, j in tuple(self.jobs.items()):
            if j.status != "running" and now >= j.deadline:
                del self.jobs[job_id]

    def start(self, selection, image):
        with self.guard:
            now = time.monotonic()
            self.purge(now)
            for j in self.jobs.values():
                if j.selection == selection and j.status in ("running", "ready"):
                    return 202, {"id": j.id, "sha256": j.digest}
            if any(j.status == "running" or j.process is not None for j in self.jobs.values()):
                return 429, {"status": "busy"}
            if len(self.jobs) >= MAX_HOLDS:
                oldest = min(self.jobs.values(), key=lambda j: j.deadline)
                del self.jobs[oldest.id]
            j = Job(secrets.token_hex(24), selection[-1], selection, now + TTL)
            self.jobs[j.id] = j
            self.worker.submit(self.run, j, image)
            return 202, {"id": j.id, "sha256": j.digest}

    def run(self, j, image):
        state, result, mesh_sha = "failed", None, None
        begin = time.monotonic()
        child = None
        try:
            tmp = self.runtime / "cache"
            private_dir(tmp)
            # Keep the environment narrow; no inherited Neo or browser token.
            env = {"PATH": "/usr/bin:/bin:/opt/homebrew/bin",
                   "HOME": str(tmp), "XDG_CACHE_HOME": str(tmp), "TMPDIR": str(tmp),
                   "PYTHONPATH": str(self.runtime / "upstream"), "PYTHONDONTWRITEBYTECODE": "1"}
            with self.guard:
                if j.status != "running":
                    return
                child = subprocess.Popen(
                    [str(self.runtime / ".venv/bin/python"), str(HERE / "worker.py"), "--fit",
                     str(self.runtime / "weights")],
                    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                    env=env, cwd=tmp)
                j.process = child
            try:
                wire, _ = child.communicate(image, timeout=self.fit_seconds)
            except subprocess.TimeoutExpired:
                child.kill()
                child.communicate()
                state = "timeout"
            else:
                if child.returncode == 3:
                    state = "no_face"
                elif child.returncode == 0 and 12 < len(wire) <= MAX_MESH:
                    magic, n, t = struct.unpack_from("<III", wire)
                    if (magic, n, t) == (0x314d4e47, 17821, 35324) and len(wire) == 12 + 48*n + 12*t:
                        state, result, mesh_sha = "ready", wire, hashlib.sha256(wire).hexdigest()
        except (OSError, ValueError):
            pass
        finally:
            with self.guard:
                if child and child.poll() is None:
                    child.kill()
                    child.wait()
                j.process = None
                if j.status == "running":
                    j.status, j.mesh, j.mesh_sha = state, result, mesh_sha
                    j.fit_seconds = round(time.monotonic() - begin, 2)

    def operation(self, op, key):
        with self.guard:
            self.purge(time.monotonic())
            j = self.jobs.get(key["jobId"])
            if j is None:
                return (200, {"status": "expired"}) if op == "/fit/status" else (404, {"status": "expired"})
            if j.digest != key["sha256"]:
                return 404, {"status": "not_found"}
            if op == "/fit/cancel":
                if j.process and j.process.poll() is None:
                    j.process.kill()
                j.status, j.mesh, j.mesh_sha = "cancelled", None, None
                return 200, {"status": "cancelled"}
            if j.status == "ready" and op == "/fit/mesh":
                return 200, j.mesh
            if op == "/fit/mesh":
                return 409, {"status": j.status}
            if j.status == "ready":
                return 200, {"status": "ready", "sha256": j.digest, "meshSHA256": j.mesh_sha,
                             "responseId": j.selection[0], "artifactId": j.selection[1],
                             "model": "Google GNM v4", "vertices": 17821, "triangles": 35324,
                             "fitSeconds": j.fit_seconds}
            return 200, {"status": j.status}

    def shutdown(self):
        with self.guard:
            for j in self.jobs.values():
                if j.process and j.process.poll() is None:
                    j.process.kill()
                j.status, j.mesh = "cancelled", None
        self.worker.shutdown(wait=True, cancel_futures=True)


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(8)

    def log_message(self, fmt, *args):
        pass

    def reply(self, status, data):
        content_type = "application/octet-stream" if isinstance(data, bytes) else "application/json"
        payload = data if isinstance(data, bytes) else json.dumps(data, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        self.wfile.write(payload)

    def do_POST(self):
        if (self.path not in ROUTES or self.headers.get("Host") != self.server.expected_host
            or not secrets.compare_digest(self.headers.get("X-Neo-Studio-Worker", "").encode(), self.server.key)
            or self.headers.get("Origin") or self.headers.get("Cookie")):
            return self.reply(404, {"status": "not_found"})
        start = self.path == "/fit/start"
        mime = "image/png" if start else "application/json"
        if self.headers.get("Content-Type") != mime or self.headers.get("Transfer-Encoding") \
                or len(self.headers.get_all("Content-Length", ())) != 1:
            return self.reply(400, {"status": "invalid"})
        try:
            n = int(self.headers["Content-Length"])
            if not 2 <= n <= (MAX_PNG if start else 1024):
                return self.reply(413, {"status": "invalid"})
            data = self.rfile.read(n)
        except (ValueError, OSError):
            return self.reply(400, {"status": "invalid"})
        if start:
            selection = tuple(self.headers.get("X-Neo-Approved-" + field, "")
                              for field in ("Response", "Artifact", "PNG"))
            if not all(regex.fullmatch(value) for regex, value in zip((RESP, ARTIFACT, DIGEST), selection)) \
                    or not data.startswith(PNG) or hashlib.sha256(data).hexdigest() != selection[-1]:
                return self.reply(400, {"status": "invalid"})
            return self.reply(*self.server.fits.start(selection, data))
        try:
            body = json.loads(data)
            if self.path == "/health" and body == {}:
                return self.reply(200, {"status": "ready", "version": 1})
            if not isinstance(body, dict) or set(body) != {"jobId", "sha256"} \
                    or not all(isinstance(v, str) for v in body.values()) \
                    or not ID.fullmatch(body["jobId"]) or not DIGEST.fullmatch(body["sha256"]):
                raise ValueError("invalid job")
        except (ValueError, UnicodeError):
            return self.reply(400, {"status": "invalid"})
        return self.reply(*self.server.fits.operation(self.path, body))


def serve(root, runtime):
    os.umask(0o077)
    private_dir(root)
    verify_runtime(runtime)
    ready = root / "endpoint.json"
    fits = Fits(runtime)
    with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
        server.fits = fits
        port = server.server_address[1]
        server.expected_host = f"127.0.0.1:{port}"
        server.key = secrets.token_hex(32).encode()
        current = {"version": 1, "port": port, "key": server.key.decode()}
        temp = root / (".endpoint-" + secrets.token_hex(8))
        def stop(_signum, _frame):
            raise KeyboardInterrupt
        signal.signal(signal.SIGTERM, stop)
        try:
            with temp.open("x", encoding="utf-8") as f:
                json.dump(current, f)
                f.flush()
                os.fsync(f.fileno())
            os.replace(temp, ready)
            server.serve_forever()
        except KeyboardInterrupt:
            pass
        finally:
            fits.shutdown()
            temp.unlink(missing_ok=True)
            # A later instance's readiness record may not be touched.
            try:
                if json.loads(ready.read_text()) == current:
                    ready.unlink()
            except (OSError, ValueError):
                pass


def fit(weights):
    from local_fit import FitUnavailable, LocalFitter
    try:
        wire, _ = LocalFitter(weights).fit(sys.stdin.buffer.read(MAX_PNG + 1))
        sys.stdout.buffer.write(wire)
    except FitUnavailable:
        return 3
    return 0


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", type=Path)
    p.add_argument("--runtime", type=Path)
    p.add_argument("--fit", type=Path)
    a = p.parse_args()
    if a.fit and a.fit.is_absolute() and not (a.root or a.runtime):
        return fit(a.fit)
    if a.root and a.root.is_absolute() and a.runtime and a.runtime.is_absolute():
        serve(a.root, a.runtime)
        return 0
    p.error("Provide absolute --root and --runtime paths")


if __name__ == "__main__":
    raise SystemExit(main())
