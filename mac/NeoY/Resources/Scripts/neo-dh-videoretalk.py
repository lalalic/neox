#!/usr/bin/env python3
"""One paid VideoRetalk submission per Playground run; status/download are resumable."""
import argparse
import fcntl
import json
import math
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

RECEIPT = "videoretalk-receipt.json"
TASK = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\Z", re.I)
RESUMABLE = {"submitted", "PENDING", "RUNNING", "SUCCEEDED"}
TERMINAL = {"FAILED", "CANCELED", "UNKNOWN"}


class RunError(RuntimeError):
    pass


def save(path, value):
    fd, temp = tempfile.mkstemp(prefix=".retalk-", dir=path.parent)
    try:
        with os.fdopen(fd, "w") as f:
            json.dump(value, f, ensure_ascii=False)
            f.flush()
            os.fsync(f.fileno())
        os.replace(temp, path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def read(path):
    if (path.is_symlink() or not path.is_file() or path.stat().st_size > 4096
            or path.stat().st_uid != os.getuid() or path.stat().st_mode & 0o077):
        raise RunError("Invalid VideoRetalk receipt; do not resubmit")
    value = json.loads(path.read_text())
    if not isinstance(value, dict):
        raise RunError("Invalid VideoRetalk receipt; do not resubmit")
    return value


def invoke(args, timeout):
    """Do not log provider URLs, credentials, or returned private payloads."""
    try:
        p = subprocess.run(
            ["bl", *args, "--output", "json", "--quiet", "--biz-from", "neo-digital-human"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
        raw, code = p.stdout, p.returncode
        stderr = p.stderr or ""
    except subprocess.TimeoutExpired as e:
        raw, code, stderr = e.stdout or b"", 124, ""
    try:
        value = json.loads(raw)
    except (ValueError, TypeError):
        value = {}
    if not isinstance(value, dict):
        value = {}
    if code != 0:
        # Surface known provider error codes only, never its arbitrary message
        # (it could include a signed media URL or private path).
        for error in ("Arrearage", "InvalidApiKey", "DataInspectionFailed", "Throttling", "Request timed out"):
            if error in stderr or value.get("code") == error:
                value["safe_error"] = error
                break
    return code, value


def verify(path):
    if not path.is_file() or path.is_symlink() or path.stat().st_size <= 0:
        return False
    try:
        out = subprocess.check_output(
            ["ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe", "-show_streams", "-show_format", "-of", "json", str(path)],
            timeout=30)
        data = json.loads(out)
        kinds = {v.get("codec_type") for v in data["streams"]}
        duration = float(data["format"]["duration"])
        return ("mp4" in data["format"].get("format_name", "").split(",")
                and {"video", "audio"} <= kinds and math.isfinite(duration) and duration > 0)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError):
        return False


def media_info(path, kind):
    raw = subprocess.check_output(
        ["ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe",
         "-show_streams", "-show_format", "-of", "json", str(path)], timeout=30)
    data = json.loads(raw)
    stream = next((x for x in data["streams"] if x.get("codec_type") == kind), None)
    seconds = float(data["format"]["duration"])
    if stream is None or not math.isfinite(seconds) or seconds <= 0:
        raise RunError("Invalid prepared upload media")
    return stream, seconds


def prepare_upload(directory, staging):
    """Compress for transfer, never truncate, reframe or overwrite source media."""
    source, audio = directory / "video.mp4", directory / "voice.wav"
    video, mp3 = staging / "video.mp4", staging / "voice.mp3"
    old, old_seconds = media_info(source, "video")
    _, voice_seconds = media_info(audio, "audio")
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(source),
                    "-map", "0:v:0", "-an", "-pix_fmt", "yuv420p", "-c:v", "libx264",
                    "-preset", "fast", "-crf", "28", "-movflags", "+faststart", str(video)],
                   check=True, timeout=180)
    subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", str(audio),
                    "-map", "0:a:0", "-vn", "-ac", "1", "-ar", "16000",
                    "-c:a", "libmp3lame", "-b:a", "48k", str(mp3)], check=True, timeout=60)
    new, new_seconds = media_info(video, "video")
    new_audio, new_voice_seconds = media_info(mp3, "audio")
    if (any(old.get(k) != new.get(k) for k in ("width", "height", "nb_frames"))
            or abs(old_seconds - new_seconds) > .08
            or new_audio.get("codec_name") != "mp3" or abs(voice_seconds - new_voice_seconds) > .10):
        raise RunError("Upload compression changed media dimensions, frame count or speech duration; no generation submitted")
    # Some already-compressed videos are smaller than the CRF28 version.
    if video.stat().st_size >= source.stat().st_size:
        video = source
    print(f"Prepared upload: video {video.stat().st_size} bytes; MP3 {mp3.stat().st_size} bytes; original durations preserved", flush=True)
    return video, mp3


def upload_media(path, label):
    # DashScope's temporary upload endpoint is independent of model billing.
    # Do not cross the paid submit boundary until both uploads are acknowledged.
    # Retries create no generation tasks. No provider URL is logged.
    for attempt in range(2):
        print(f"Uploading {label} to temporary model storage ({attempt + 1}/2)", flush=True)
        code, data = invoke(["file", "upload", "--file", str(path),
                             "--model", "videoretalk", "--timeout", "90"], 105)
        url = data.get("url")
        if (code == 0 and data.get("model") == "videoretalk"
                and isinstance(url, str) and len(url) <= 2048
                and re.fullmatch(r"oss://[A-Za-z0-9._/-]+", url)):
            print(f"{label} upload confirmed; no generation submitted yet", flush=True)
            return url
        if data.get("safe_error") in {"Arrearage", "InvalidApiKey", "DataInspectionFailed"}:
            raise RunError(f"{label} upload rejected ({data['safe_error']}); no generation submitted")
        if attempt == 0:
            time.sleep(2)
    raise RunError(f"{label} upload failed before paid submission; no generation submitted")



def process(directory, output, resume_only=False, poll_interval=15, wait_seconds=1800):
    receipt_file = directory / RECEIPT
    lockfile = directory / ".videoretalk.lock"
    if output != directory / "result.mp4":
        raise RunError("Output must be the run's result.mp4")
    if lockfile.is_symlink():
        raise RunError("Invalid VideoRetalk lock")
    fd = os.open(lockfile, os.O_CREAT | os.O_NOFOLLOW | os.O_WRONLY, 0o600)
    with os.fdopen(fd, "w") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RunError("This VideoRetalk run is already being watched")
        if receipt_file.exists() or receipt_file.is_symlink():
            receipt = read(receipt_file)
            task_id = receipt.get("task_id")
            if not isinstance(task_id, str) or not TASK.fullmatch(task_id) or receipt.get("state") not in RESUMABLE:
                raise RunError("No resumable task ID. Check Bailian task history before starting a new paid run.")
            print("Resuming exact existing provider task; no new generation", flush=True)
        else:
            if resume_only:
                raise RunError("No saved provider task ID; refusing to create a new paid run")
            if output.exists() or output.is_symlink():
                raise RunError("Refusing to overwrite an existing result")
            for name in ("video.mp4", "voice.wav"):
                p = directory / name
                if not p.is_file() or p.is_symlink() or p.stat().st_size <= 0:
                    raise RunError("Missing prepared source media")
            # Isolate slow uploads from the non-idempotent model creation.
            with tempfile.TemporaryDirectory(prefix=".retalk-uploads-", dir=directory) as tmp:
                video, audio = prepare_upload(directory, Path(tmp))
                video_url = upload_media(video, "Video")
                audio_url = upload_media(audio, "Audio")
            # Persist before the paid request. A lost receipt or interrupted
            # submission is ambiguous, so this run must never submit again.
            receipt = {"state": "submitting", "created_at": time.time()}
            save(receipt_file, receipt)
            code, accepted = invoke(
                ["video", "retalk", "--video", video_url,
                 "--audio", audio_url, "--video-extension", "true",
                 "--async", "--timeout", "90"], 105)
            task_id = accepted.get("task_id")
            if not isinstance(task_id, str) or not TASK.fullmatch(task_id):
                detail = accepted.get("safe_error")
                save(receipt_file, {**receipt, "state": "uncertain", "exit_code": code, "provider_error": detail})
                suffix = " (" + detail + ")" if isinstance(detail, str) else ""
                raise RunError("VideoRetalk returned no task ID" + suffix + ". Check Bailian task history; do not automatically resubmit.")
            receipt = {**receipt, "state": "submitted", "task_id": task_id}
            save(receipt_file, receipt)
            print("Provider task accepted; receipt saved", flush=True)
        if output.exists():
            if verify(output):
                return
            raise RunError("Existing result is invalid; refusing to overwrite")
        deadline = time.monotonic() + wait_seconds
        while time.monotonic() < deadline:
            code, data = invoke(["video", "task", "get", "--task-id", task_id, "--timeout", "45"], 60)
            status = data.get("task_status") if code == 0 and data.get("task_id") == task_id else None
            if not isinstance(status, str):
                status = None
            if status in RESUMABLE or status in TERMINAL:
                receipt["state"] = status
                save(receipt_file, receipt)
                print("Provider task status:", status, flush=True)
            else:
                print("Temporary task-query error; will query same ID again", flush=True)
            if status in TERMINAL:
                raise RunError("Provider task ended: " + status)
            if status == "SUCCEEDED":
                # Retry downloading only. Publish an actual verified video
                # atomically; a failed partial remains inside the temp dir.
                with tempfile.TemporaryDirectory(prefix=".retalk-download-", dir=directory) as tmp:
                    candidate = Path(tmp) / "result.mp4"
                    code, _ = invoke(["video", "download", "--task-id", task_id, "--out", str(candidate),
                                      "--timeout", "180"], 210)
                    if code == 0 and verify(candidate):
                        os.link(candidate, output)
                        print("Verified video/audio result downloaded", flush=True)
                        return
                print("Temporary download error; will retry same task", flush=True)
            time.sleep(min(poll_interval, max(0, deadline - time.monotonic())))
        raise RunError("Provider task receipt retained. Use resume to query/download the same task; do not submit again.")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("directory", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--resume-only", action="store_true")
    a = p.parse_args()
    os.umask(0o077)
    try:
        process(a.directory.resolve(strict=True), a.output.parent.resolve(strict=True) / a.output.name, a.resume_only)
    except (RunError, OSError, ValueError, subprocess.SubprocessError) as e:
        # Only our bounded messages are surfaced; tool output stays private.
        print(str(e) if isinstance(e, RunError) else "VideoRetalk local processing failed; check the saved task receipt", flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
