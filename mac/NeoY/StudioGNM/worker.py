"""Private local service: approved Studio Q-style PNG -> textured 3D sprite (GLB).

Launch separately from Neo.app. The native gateway supplies only reverified
PNG bytes of the owner-approved Step 2 concept. This broker sends that one PNG
to Hyper3D Rodin (Gen-2.5 image-to-3D), downloads the textured GLB, and
repacks it into a compact sprite asset: the original geometry plus a single
base-colour JPEG texture. With ``--live3d`` it then runs the local neo-live3d
engine, so the delivered GLB also has a skeleton, expressions and named clips.
If that step fails the static model is still delivered and marked as such.
No browser session, path input or desktop mutation.

The Rodin API key is read per job from ``<root>/rodin.key`` (owner-only, 0600),
never from the browser or the gateway.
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
import tempfile
from threading import Event, Lock
import time
import urllib.error
import urllib.parse
import urllib.request

MAX_PNG = 5 * 1024 * 1024
MAX_SOURCE_GLB = 96 * 1024 * 1024
MAX_MESH = 24 * 1024 * 1024
PNG = b"\x89PNG\r\n\x1a\n"
MAX_HOLDS = 4
TTL = 30 * 60
MAX_JOB_SECONDS = 8 * 60
ROUTES = frozenset(("/fit/start", "/fit/status", "/fit/mesh", "/fit/cancel", "/health"))
DIGEST = re.compile(r"[0-9a-f]{64}\Z")
ID = re.compile(r"[0-9a-f]{48}\Z")
RESP = re.compile(r"resp_dots_[0-9a-f]{48}\Z")
ARTIFACT = re.compile(r"spv_[0-9a-f]{48}\Z")

MODEL = "Hyper3D Rodin Gen-2.5"
RODIN = "https://api.hyper3d.com/api/v2"
RODIN_FIELDS = (
    ("tier", "Gen-2.5-Low"),
    ("geometry_file_format", "glb"),
    ("material", "PBR"),
    ("mesh_mode", "Raw"),
    ("quality_override", "40000"),
    ("prompt", "One cute chibi character, full body, exactly as in the image: big head, short body, "
               "standing upright facing forward in a relaxed A-pose, both arms held clearly away from "
               "the torso with open gaps under the armpits, legs slightly apart with a clear gap. "
               "Closed mouth. Keep the exact face, colors, outfit and hairstyle; clean smooth "
               "surfaces; no base, pedestal, ground or props."),
)
FILE_HOST = re.compile(r"(?:[a-z0-9-]+\.)*hyper3d\.com\Z")
TEXTURE_EDGE = 1024
POLL_SECONDS = 4
LIVE3D_SECONDS = 240


def private_dir(root):
    root.mkdir(mode=0o700, exist_ok=True)
    s = root.lstat()
    if not stat.S_ISDIR(s.st_mode) or s.st_uid != os.getuid() or s.st_mode & 0o077:
        raise ValueError("Directory must be private to its owner")


def rodin_key(root):
    """Owner-only key file; re-read for every job so rotation needs no restart."""
    path = root / "rodin.key"
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 \
                or not 8 <= info.st_size <= 512:
            raise ValueError("rodin.key must be an owner-only file")
        key = os.read(fd, 513).decode().strip()
    finally:
        os.close(fd)
    if not re.fullmatch(r"[A-Za-z0-9._-]{8,256}", key):
        raise ValueError("rodin.key is malformed")
    return key


# ---------------------------------------------------------------- Rodin API

class Unavailable(Exception):
    """Provider refused or failed; the job ends without a model."""


def _call(url, key, body=None, content_type="application/json", timeout=60):
    req = urllib.request.Request(url, data=body, method="POST" if body is not None else "GET",
                                 headers={"Authorization": "Bearer " + key, "Content-Type": content_type,
                                          "Accept": "application/json", "User-Agent": "neo-sprite-studio"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as res:
            raw = res.read(1024 * 1024 + 1)
    except urllib.error.HTTPError as e:
        raw = e.read(64 * 1024)
    if len(raw) > 1024 * 1024:
        raise Unavailable("oversized provider reply")
    try:
        return json.loads(raw)
    except ValueError as e:
        raise Unavailable("provider reply is not JSON") from e


def submit(key, png):
    boundary = "neo" + secrets.token_hex(16)
    parts = []
    for name, value in RODIN_FIELDS:
        parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="{name}"\r\n\r\n{value}\r\n'.encode())
    parts.append(f'--{boundary}\r\nContent-Disposition: form-data; name="images"; filename="concept.png"\r\n'
                 f'Content-Type: image/png\r\n\r\n'.encode() + png + b"\r\n")
    parts.append(f"--{boundary}--\r\n".encode())
    reply = _call(RODIN + "/rodin", key, b"".join(parts), "multipart/form-data; boundary=" + boundary, 90)
    task, sub = reply.get("uuid"), (reply.get("jobs") or {}).get("subscription_key")
    if not isinstance(task, str) or not isinstance(sub, str):
        raise Unavailable(str(reply.get("error") or "submit rejected")[:80])
    return task, sub


def progress(key, subscription):
    reply = _call(RODIN + "/status", key, json.dumps({"subscription_key": subscription}).encode(), timeout=30)
    states = [j.get("status") for j in reply.get("jobs") or [] if isinstance(j, dict)]
    if not states:
        raise Unavailable("no provider job state")
    return states


def download(key, task):
    reply = _call(RODIN + "/download", key, json.dumps({"task_uuid": task}).encode(), timeout=30)
    for item in reply.get("list") or []:
        url = item.get("url") if isinstance(item, dict) else None
        name = item.get("name") if isinstance(item, dict) else None
        if isinstance(url, str) and isinstance(name, str) and name.lower().endswith(".glb"):
            parsed = urllib.parse.urlparse(url)
            if parsed.scheme != "https" or not FILE_HOST.fullmatch(parsed.hostname or ""):
                raise Unavailable("unexpected model host")
            req = urllib.request.Request(url, headers={"User-Agent": "neo-sprite-studio"})
            with urllib.request.urlopen(req, timeout=120) as res:
                data = res.read(MAX_SOURCE_GLB + 1)
            if len(data) > MAX_SOURCE_GLB:
                raise Unavailable("provider model too large")
            return data
    raise Unavailable("provider returned no GLB")


# ---------------------------------------------------------------- GLB repack

def read_glb(data):
    if len(data) < 28 or data[:4] != b"glTF":
        raise ValueError("not a GLB")
    version, total = struct.unpack_from("<II", data, 4)
    if version != 2 or total != len(data):
        raise ValueError("bad GLB header")
    jlen, jtype = struct.unpack_from("<II", data, 12)
    if jtype != 0x4E4F534A or 20 + jlen > len(data):
        raise ValueError("bad JSON chunk")
    doc = json.loads(data[20:20 + jlen])
    off = 20 + jlen
    blob = b""
    if off + 8 <= len(data):
        blen, btype = struct.unpack_from("<II", data, off)
        if btype != 0x004E4942 or off + 8 + blen > len(data):
            raise ValueError("bad BIN chunk")
        blob = data[off + 8:off + 8 + blen]
    return doc, blob


def _view(doc, blob, index):
    v = doc["bufferViews"][index]
    if v.get("buffer", 0) != 0:
        raise ValueError("external buffers unsupported")
    start, length = v.get("byteOffset", 0), v["byteLength"]
    if start < 0 or length < 0 or start + length > len(blob):
        raise ValueError("buffer view out of range")
    return v, blob[start:start + length]


def to_jpeg(image, scratch):
    """Re-encode one embedded texture as a bounded JPEG with macOS sips."""
    src = Path(scratch) / "texture.src"
    out = Path(scratch) / "texture.jpg"
    src.write_bytes(image)
    subprocess.run(["/usr/bin/sips", "-s", "format", "jpeg", "-s", "formatOptions", "86",
                    "-Z", str(TEXTURE_EDGE), str(src), "--out", str(out)],
                   check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
    jpeg = out.read_bytes()
    if not jpeg.startswith(b"\xff\xd8\xff"):
        raise ValueError("texture conversion failed")
    return jpeg


def repack(data, scratch):
    """Keep triangle geometry (POSITION/NORMAL/TEXCOORD_0/indices) and the base
    colour texture only. Returns (glb, vertices, triangles)."""
    doc, blob = read_glb(data)
    if doc.get("extensionsRequired"):
        raise ValueError("required glTF extensions unsupported")
    out_views, out_accessors, chunks = [], [], []
    size = 0

    def add(payload, target=None):
        nonlocal size
        pad = (-size) % 4
        if pad:
            chunks.append(b"\0" * pad)
            size += pad
        view = {"buffer": 0, "byteOffset": size, "byteLength": len(payload)}
        if target:
            view["target"] = target
        chunks.append(payload)
        size += len(payload)
        out_views.append(view)
        return len(out_views) - 1

    sizes = {"SCALAR": 1, "VEC2": 2, "VEC3": 3}
    widths = {5126: 4, 5125: 4, 5123: 2, 5121: 1}

    def accessor(index, kinds, components, target):
        a = doc["accessors"][index]
        if a.get("sparse") or a.get("type") not in kinds or a.get("componentType") not in components:
            raise ValueError("unsupported accessor")
        v, raw = _view(doc, blob, a["bufferView"])
        width = sizes[a["type"]] * widths[a["componentType"]]
        stride = v.get("byteStride") or width
        start, count = a.get("byteOffset", 0), a["count"]
        if count <= 0 or start + stride * (count - 1) + width > len(raw):
            raise ValueError("accessor out of range")
        packed = raw[start:start + width * count] if stride == width else \
            b"".join(raw[start + i * stride:start + i * stride + width] for i in range(count))
        entry = {k: a[k] for k in ("componentType", "count", "type", "min", "max", "normalized") if k in a}
        entry["bufferView"] = add(packed, target)
        out_accessors.append(entry)
        return len(out_accessors) - 1, count

    texture_image = None
    primitives, vertices, triangles = [], 0, 0
    for node in doc.get("nodes", []):
        if "mesh" not in node:
            continue
        identity = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
        if any(k in node for k in ("rotation", "scale", "translation", "children", "skin")) \
                or node.get("matrix", identity) != identity:
            raise ValueError("transformed nodes unsupported")
        for p in doc["meshes"][node["mesh"]]["primitives"]:
            if p.get("mode", 4) != 4 or "indices" not in p:
                raise ValueError("only indexed triangles supported")
            at = p["attributes"]
            pos, n = accessor(at["POSITION"], {"VEC3"}, {5126}, 34962)
            attrs = {"POSITION": pos}
            if "NORMAL" in at:
                attrs["NORMAL"], m = accessor(at["NORMAL"], {"VEC3"}, {5126}, 34962)
                if m != n:
                    raise ValueError("attribute count mismatch")
            if "TEXCOORD_0" in at:
                attrs["TEXCOORD_0"], m = accessor(at["TEXCOORD_0"], {"VEC2"}, {5126}, 34962)
                if m != n:
                    raise ValueError("attribute count mismatch")
            idx, k = accessor(p["indices"], {"SCALAR"}, {5125, 5123}, 34963)
            if k % 3:
                raise ValueError("indices are not triangles")
            prim = {"attributes": attrs, "indices": idx, "material": 0}
            mat = doc.get("materials", [])[p["material"]] if "material" in p else {}
            tex = ((mat.get("pbrMetallicRoughness") or {}).get("baseColorTexture") or {}).get("index")
            if tex is not None and texture_image is None and "TEXCOORD_0" in attrs:
                image = doc["images"][doc["textures"][tex]["source"]]
                if "bufferView" not in image:
                    raise ValueError("external image unsupported")
                texture_image = _view(doc, blob, image["bufferView"])[1]
            primitives.append(prim)
            vertices += n
            triangles += k // 3
    if not primitives or vertices > 400_000 or triangles > 600_000:
        raise ValueError("mesh outside sprite budget")
    material = {"name": "sprite", "doubleSided": True,
                "pbrMetallicRoughness": {"metallicFactor": 0.0, "roughnessFactor": 0.75}}
    out = {"asset": {"version": "2.0", "generator": "neo-sprite-studio"}, "scene": 0,
           "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0, "name": "sprite"}],
           "meshes": [{"primitives": primitives}], "materials": [material],
           "accessors": out_accessors, "bufferViews": out_views}
    if texture_image is not None:
        jpeg_view = add(to_jpeg(texture_image, scratch))
        out["images"] = [{"bufferView": jpeg_view, "mimeType": "image/jpeg"}]
        out["samplers"] = [{"magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497}]
        out["textures"] = [{"source": 0, "sampler": 0}]
        material["pbrMetallicRoughness"]["baseColorTexture"] = {"index": 0}
    body = b"".join(chunks)
    body += b"\0" * ((-len(body)) % 4)
    out["buffers"] = [{"byteLength": len(body)}]
    js = json.dumps(out, separators=(",", ":")).encode()
    js += b" " * ((-len(js)) % 4)
    glb = b"glTF" + struct.pack("<II", 2, 12 + 8 + len(js) + 8 + len(body)) \
        + struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(body), 0x004E4942) + body
    if len(glb) > MAX_MESH:
        raise ValueError("repacked sprite too large")
    return glb, vertices, triangles


# ---------------------------------------------------------------- living character

def animate(engine, glb, scratch, stop):
    """Static sprite GLB -> (living GLB, vertices, triangles, notes)."""
    source, out = Path(scratch) / "static.glb", Path(scratch) / "living"
    source.write_bytes(glb)
    with open(Path(scratch) / "live3d.json", "w+b") as reply:
        job = subprocess.Popen([sys.executable, "-B", str(engine), "build", str(source), "--out", str(out),
                                "--no-preview"], stdin=subprocess.DEVNULL, stdout=reply, stderr=subprocess.DEVNULL,
                               start_new_session=True)
        end = time.monotonic() + LIVE3D_SECONDS
        try:
            while job.poll() is None:
                if stop.wait(0.25) or time.monotonic() > end:
                    raise Unavailable("animation stopped")
        finally:
            if job.poll() is None:      # Blender runs below the engine process
                os.killpg(job.pid, signal.SIGKILL)
                job.wait()
        reply.seek(0)
        answer = json.loads(reply.read(64 * 1024))
    if job.returncode or answer.get("ok") is not True:
        raise Unavailable("animation failed: " + str(answer.get("error"))[:120])
    living = (out / "avatar.glb").read_bytes()
    doc, _ = read_glb(living)
    parts = [p for m in doc["meshes"] for p in m["primitives"]]
    vertices = sum(doc["accessors"][p["attributes"]["POSITION"]]["count"] for p in parts)
    triangles = sum(doc["accessors"][p["indices"]]["count"] for p in parts) // 3
    if len(living) > MAX_MESH or len(doc["meshes"]) != 1 or not 0 < vertices <= 400_000 or not 0 < triangles <= 600_000:
        raise Unavailable("living model outside sprite budget")
    return living, vertices, triangles, [str(n)[:120] for n in answer.get("notes", [])][:4]


# ---------------------------------------------------------------- jobs

@dataclass
class Job:
    id: str
    digest: str
    selection: tuple
    deadline: float
    status: str = "running"
    stage: str = "queued"
    mesh: bytes | None = None
    mesh_sha: str | None = None
    vertices: int = 0
    triangles: int = 0
    seconds: float | None = None
    living: bool = False
    notes: tuple = ()
    stop: Event | None = None


class Fits:
    def __init__(self, root, job_seconds=MAX_JOB_SECONDS, live3d=None):
        self.root = root
        self.live3d = live3d
        self.job_seconds = job_seconds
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
            if any(j.status == "running" for j in self.jobs.values()):
                return 429, {"status": "busy"}
            if len(self.jobs) >= MAX_HOLDS:
                oldest = min(self.jobs.values(), key=lambda j: j.deadline)
                del self.jobs[oldest.id]
            j = Job(secrets.token_hex(24), selection[-1], selection, now + TTL, stop=Event())
            self.jobs[j.id] = j
            self.worker.submit(self.run, j, image)
            return 202, {"id": j.id, "sha256": j.digest}

    def _stage(self, j, stage):
        with self.guard:
            if j.status == "running":
                j.stage = stage

    def run(self, j, image):
        state, result, sha, counts = "failed", None, None, (0, 0)
        living, notes = False, ()
        begin = time.monotonic()
        try:
            key = rodin_key(self.root)
            task, sub = submit(key, image)
            self._stage(j, "generating")
            while True:
                if j.stop.wait(POLL_SECONDS):
                    return
                if time.monotonic() - begin > self.job_seconds:
                    state = "timeout"
                    raise Unavailable("provider timeout")
                states = progress(key, sub)
                if any(s == "Failed" for s in states):
                    raise Unavailable("provider generation failed")
                if all(s == "Done" for s in states):
                    break
            self._stage(j, "downloading")
            source = download(key, task)
            if j.stop.is_set():
                return
            self._stage(j, "packing")
            cache = self.root / "cache"
            private_dir(cache)
            with tempfile.TemporaryDirectory(dir=cache) as scratch:
                glb, v, t = repack(source, scratch)
                if self.live3d and not j.stop.is_set():
                    self._stage(j, "animating")
                    try:
                        glb, v, t, notes = animate(self.live3d, glb, scratch, j.stop)
                        living = True
                    except (Unavailable, OSError, ValueError, KeyError, IndexError, TypeError) as e:
                        print(f"living step skipped: {type(e).__name__}: {str(e)[:160]}", flush=True)
                if j.stop.is_set():
                    return
            state, result, sha, counts = "ready", glb, hashlib.sha256(glb).hexdigest(), (v, t)
        except (Unavailable, OSError, ValueError, KeyError, IndexError, TypeError,
                subprocess.SubprocessError) as e:
            print(f"studio 3d job failed: {type(e).__name__}: {str(e)[:160]}", flush=True)
        finally:
            with self.guard:
                if j.status == "running":
                    j.status, j.mesh, j.mesh_sha = state, result, sha
                    j.vertices, j.triangles = counts
                    j.living, j.notes = living, tuple(notes)
                    j.seconds = round(time.monotonic() - begin, 1)

    def operation(self, op, key):
        with self.guard:
            self.purge(time.monotonic())
            j = self.jobs.get(key["jobId"])
            if j is None:
                return (200, {"status": "expired"}) if op == "/fit/status" else (404, {"status": "expired"})
            if j.digest != key["sha256"]:
                return 404, {"status": "not_found"}
            if op == "/fit/cancel":
                j.stop.set()
                j.status, j.mesh, j.mesh_sha = "cancelled", None, None
                return 200, {"status": "cancelled"}
            if j.status == "ready" and op == "/fit/mesh":
                return 200, j.mesh
            if op == "/fit/mesh":
                return 409, {"status": j.status}
            if j.status == "ready":
                return 200, {"status": "ready", "sha256": j.digest, "meshSHA256": j.mesh_sha,
                             "responseId": j.selection[0], "artifactId": j.selection[1],
                             "model": MODEL, "format": "glb", "bytes": len(j.mesh),
                             "vertices": j.vertices, "triangles": j.triangles, "seconds": j.seconds,
                             "living": j.living, "notes": list(j.notes)}
            if j.status == "running":
                return 200, {"status": "running", "stage": j.stage}
            return 200, {"status": j.status}

    def shutdown(self):
        with self.guard:
            for j in self.jobs.values():
                j.stop.set()
                j.status, j.mesh = "cancelled", None
        self.worker.shutdown(wait=False, cancel_futures=True)


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(8)

    def log_message(self, fmt, *args):
        pass

    def reply(self, status, data):
        binary = isinstance(data, bytes)
        payload = data if binary else json.dumps(data, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "model/gltf-binary" if binary else "application/json")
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
                return self.reply(200, {"status": "ready", "version": 2, "model": MODEL})
            if not isinstance(body, dict) or set(body) != {"jobId", "sha256"} \
                    or not all(isinstance(v, str) for v in body.values()) \
                    or not ID.fullmatch(body["jobId"]) or not DIGEST.fullmatch(body["sha256"]):
                raise ValueError("invalid job")
        except (ValueError, UnicodeError):
            return self.reply(400, {"status": "invalid"})
        return self.reply(*self.server.fits.operation(self.path, body))


def serve(root, live3d=None):
    os.umask(0o077)
    private_dir(root)
    rodin_key(root)  # fail fast when the operator has not provisioned the key
    ready = root / "endpoint.json"
    fits = Fits(root, live3d=live3d)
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


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--root", type=Path, required=True)
    p.add_argument("--repack", nargs=2, type=Path, metavar=("SOURCE_GLB", "OUTPUT_GLB"),
                   help="offline check: repack a provider GLB and exit")
    p.add_argument("--live3d", type=Path, help="absolute path of neo-live3d/live3d.py; omit for static models")
    a = p.parse_args()
    if not a.root.is_absolute():
        p.error("Provide an absolute --root path")
    if a.repack:
        with tempfile.TemporaryDirectory() as scratch:
            glb, v, t = repack(a.repack[0].read_bytes(), scratch)
        a.repack[1].write_bytes(glb)
        print(json.dumps({"bytes": len(glb), "vertices": v, "triangles": t,
                          "sha256": hashlib.sha256(glb).hexdigest()}))
        return 0
    if a.live3d and not (a.live3d.is_absolute() and a.live3d.is_file()):
        p.error("--live3d must be the absolute path of live3d.py")
    serve(a.root, a.live3d)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
