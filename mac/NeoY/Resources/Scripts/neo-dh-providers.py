#!/usr/bin/env python3
"""Provider-specific receipts for one HappyWan or private Kaggle generation.

An ambiguous submission is never retried. Subsequent calls can only observe
and download a recorded exact accepted task. No provider cleanup deletes user
objects, and no credential-bearing responses are printed or persisted.
"""
import fcntl
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit
import uuid
from neo_dh_media import checked_pair, MediaError


class Failure(RuntimeError):
    pass


def save(path, fields):
    fd, name = tempfile.mkstemp(prefix=".provider-", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as stream:
            json.dump(fields, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(name, path)
    finally:
        if os.path.exists(name):
            os.unlink(name)


def call(args, timeout=180):
    try:
        p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           text=True, timeout=timeout)
        if p.returncode:
            raise Failure("Provider call failed; check connection, auth and quota")
        return p.stdout
    except (OSError, subprocess.SubprocessError):
        raise Failure("Provider call interrupted or timed out") from None


def decode(text):
    try:
        return json.loads(text)
    except (ValueError, TypeError):
        raise Failure("Invalid provider receipt") from None


def digest_path(path):
    return path.is_file() and not path.is_symlink() and 0 < path.stat().st_size <= 256 * 1024 * 1024


def happywan_endpoint(value):
    if not isinstance(value, str):
        raise Failure("Missing HappyWan workspace endpoint")
    u = urlsplit(value)
    # Only the provider-selected Alibaba endpoint, never an arbitrary URL.
    if (u.scheme != "https" or not u.hostname or not u.hostname.endswith(".aliyuncs.com")
            or u.username or u.password or u.port or u.query or u.fragment
            or u.path.rstrip("/") != "/api/v1"):
        raise Failure("Unsupported HappyWan workspace endpoint; no resubmission")
    return value


def happywan(path, r, output, resume, directory, args):
    def bl(params, timeout=130):
        return decode(call(["bl", *params, "--output", "json", "--quiet",
                            "--biz-from", "neo-digital-human"], timeout))
    if r is None:
        if resume:
            raise Failure("No saved HappyWan receipt")
        seconds, ratio = args
        video, audio, _ = checked_pair(directory)
        save(path, {"state": "submitting"})
        accepted = bl(["video", "ref", "--model", "happywan", "--prompt",
                       (directory / "prompt.txt").read_text(), "--ref-video", str(video),
                       "--video-voice", str(audio), "--resolution", "720P", "--ratio", ratio,
                       "--duration", seconds, "--watermark", "false", "--async", "--timeout", "900"], 930)
        task = accepted.get("task_id")
        if not isinstance(task, str) or not re.fullmatch(r"[a-fA-F0-9-]{36}", task):
            raise Failure("HappyWan returned no exact task ID; do not submit again")
        endpoint = happywan_endpoint(accepted.get("base_url"))
        config = accepted.get("config")
        if config is not None and (not isinstance(config, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,80}", config)):
            raise Failure("Unsupported provider config; do not resubmit")
        r = {"state": "submitted", "task_id": task, "base_url": endpoint, "config": config}
        save(path, r)
        print("HappyWan task accepted; receipt saved", flush=True)
    if not isinstance(r.get("task_id"), str) or r.get("state") not in ("submitted", "PENDING", "RUNNING", "SUCCEEDED"):
        raise Failure("No exact resumable HappyWan task; inspect provider history")
    if not re.fullmatch(r"[a-fA-F0-9-]{36}", r["task_id"]):
        raise Failure("Invalid task identity")
    extra = ["--base-url", happywan_endpoint(r.get("base_url"))]
    if r.get("config") is not None:
        if not re.fullmatch(r"[a-zA-Z0-9_-]{1,80}", r["config"]):
            raise Failure("Invalid config receipt")
        extra += ["--config", r["config"]]
    task = r["task_id"]
    deadline = time.monotonic() + 2700
    while time.monotonic() < deadline:
        try:
            value = bl(["video", "task", "get", "--task-id", task, *extra, "--timeout", "45"], 60)
        except Failure:
            time.sleep(10)
            continue
        state = value.get("task_status") if value.get("task_id") == task else None
        if state in ("submitted", "PENDING", "RUNNING", "SUCCEEDED", "FAILED", "CANCELED", "UNKNOWN"):
            r["state"] = state
            save(path, r)
            print("HappyWan status:", state, flush=True)
        if state in ("FAILED", "CANCELED", "UNKNOWN"):
            raise Failure("HappyWan task ended: " + state)
        if state == "SUCCEEDED":
            if output.is_file() and not output.is_symlink():
                return  # shared supervisor re-verifies exact local result
            with tempfile.TemporaryDirectory(dir=directory, prefix=".happywan-") as tmp:
                candidate = Path(tmp) / "result.mp4"
                try:
                    bl(["video", "download", "--task-id", task, *extra, "--out", str(candidate), "--timeout", "180"], 210)
                    if digest_path(candidate):
                        os.link(candidate, output)
                        return
                except Failure:
                    pass
        time.sleep(10)
    raise Failure("HappyWan task retained; resume to query/download only")


def kaggle(path, r, output, resume, directory, args):
    def kg(*params, timeout=180):
        return call(["kaggle", *params], timeout)
    if r is None:
        if resume:
            raise Failure("No saved Kaggle receipt")
        cfg = kg("config", "view", timeout=20)
        names = re.findall(r"^\s*-?\s*username\s*:\s*([a-z0-9][a-z0-9_-]{0,63})\s*$", cfg, re.M)
        if len(names) != 1:
            raise Failure("Kaggle CLI is not signed in")
        ver = re.search(r"([0-9]+)\.([0-9]+)\.([0-9]+)", kg("--version", timeout=20))
        if not ver or tuple(map(int, ver.groups())) < (2, 2, 6):
            raise Failure("Kaggle CLI 2.2.6 or newer required")
        slug = "neo-dh-" + uuid.uuid4().hex[:18]
        ds = names[0] + "/" + slug + "-input"
        kernel = names[0] + "/" + slug
        video, audio, _ = checked_pair(directory)
        data = directory / "kaggle-input"
        notebook = directory / "kaggle-job"
        data.mkdir(mode=0o700)
        notebook.mkdir(mode=0o700)
        shutil.copy2(video, data / "ref_video.mp4")
        shutil.copy2(audio, data / "voice.mp3")
        save(data / "dataset-metadata.json", {"title": slug + "-input", "id": ds, "licenses": [{"name": "other"}]})
        # Unique private IDs and durable intent precede all uploads.
        r = {"state": "creating", "dataset": ds, "kernel": kernel}
        save(path, r)
        kg("datasets", "create", "-p", str(data), timeout=900)
        deadline = time.monotonic() + 600
        while time.monotonic() < deadline:
            try:
                data_status = decode(kg("datasets", "status", ds, "--format", "json", timeout=40))
                if data_status.get("status") == "ready" and data_status.get("current_version_number") == 1:
                    break
            except Failure:
                pass
            time.sleep(10)
        else:
            raise Failure("Private input dataset version 1 was not confirmed ready")
        shutil.copy2(Path(__file__).with_name("neo-dh-infinitetalk-kernel.py"), notebook / "run.py")
        save(notebook / "kernel-metadata.json", {"id": kernel, "title": slug, "code_file": "run.py", "language": "python",
             "kernel_type": "script", "is_private": True, "enable_gpu": True, "enable_internet": True,
             "enable_tpu": False, "machine_shape": "NvidiaTeslaT4", "dataset_sources": [ds],
             "competition_sources": [], "kernel_sources": [], "model_sources": []})
        r["state"] = "submitting"
        save(path, r)
        pushed = kg("kernels", "push", "-p", str(notebook), "--timeout", "43200", "--accelerator", "NvidiaTeslaT4", timeout=900)
        remote_url = "https://www.kaggle.com/code/" + kernel
        if not any(line.startswith("Kernel version 1 successfully pushed.") and line.split()[-1].rstrip("/") == remote_url for line in pushed.splitlines()):
            raise Failure("Kaggle kernel version 1 was not confirmed; do not resubmit")
        r.update(state="submitted", version=1)
        save(path, r)
        print("Private Kaggle version 1 accepted; receipt retained", flush=True)
    kernel = r.get("kernel")
    if (not isinstance(kernel, str) or not re.fullmatch(r"[a-z0-9][a-z0-9_-]{0,63}/neo-dh-[a-f0-9]{18}", kernel)
            or r.get("version") != 1 or r.get("state") not in ("submitted", "queued", "running", "complete", "cancel_requested", "new_script")):
        raise Failure("No pinned resumable Kaggle version; do not resubmit")
    pin = kernel + "/1"
    prefix = f'{pin} has status "'
    deadline = time.monotonic() + 49_000
    while time.monotonic() < deadline:
        try:
            status = kg("kernels", "status", pin, timeout=45)
            states = [line[len(prefix):-1].split(".")[-1].lower() for line in status.splitlines()
                      if line.startswith(prefix) and line.endswith('"')]
            state = states[0] if len(states) == 1 else None
        except Failure:
            state = None
        if state in ("complete", "error", "cancel_acknowledged", "queued", "running", "cancel_requested", "new_script"):
            r["state"] = state
            save(path, r)
            print("Kaggle pinned status:", state, flush=True)
        if state in ("error", "cancel_acknowledged"):
            raise Failure("Kaggle notebook ended: " + state)
        if state == "complete":
            if output.is_file() and not output.is_symlink():
                return
            try:
                listing = decode(kg("kernels", "files", pin, "--page-size", "200", "--format", "json"))
                rows = [x for x in listing if re.fullmatch(r"infinitetalk[^/]*\.mp4", x.get("name", ""))]
                if len(rows) != 1 or not (0 < int(rows[0].get("size", 0)) <= 256 * 1024 * 1024):
                    raise Failure("Kaggle did not return exactly one bounded video")
                name, size = rows[0]["name"], int(rows[0]["size"])
                with tempfile.TemporaryDirectory(dir=directory, prefix=".kaggle-") as tmp:
                    kg("kernels", "output", pin, "-p", tmp, "--file-pattern", "^" + re.escape(name) + "$", timeout=600)
                    candidate = Path(tmp) / name
                    if digest_path(candidate) and candidate.stat().st_size == size:
                        os.link(candidate, output)
                        return
            except (Failure, ValueError, TypeError):
                pass
        time.sleep(45)
    raise Failure("Kaggle wait expired; exact private notebook retained. Resume or stop in Kaggle UI.")


def main():
    method, d, out, *params = sys.argv[1:]
    os.umask(0o077)
    directory = Path(d).resolve(strict=True)
    output = Path(out)
    if output != directory / "result.mp4":
        raise Failure("Invalid private result path")
    resume = params == ["--resume-only"]
    path = directory / (method + "-receipt.json")
    with open(directory / (method + ".lock"), "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        receipt = None
        if path.exists() or path.is_symlink():
            if path.is_symlink() or path.stat().st_mode & 0o077 or path.stat().st_size > 4096:
                raise Failure("Invalid stored provider receipt")
            receipt = decode(path.read_text())
        if method == "happywan":
            happywan(path, receipt, output, resume, directory, params)
        elif method == "kaggle":
            kaggle(path, receipt, output, resume, directory, params)
        else:
            raise Failure("Unknown provider")


if __name__ == "__main__":
    try:
        main()
    except (Failure, MediaError, ValueError, OSError, subprocess.SubprocessError, KeyError, TypeError) as e:
        print(str(e) if isinstance(e, Failure) else "Provider processing stopped; check retained receipt", flush=True)
        sys.exit(1)
