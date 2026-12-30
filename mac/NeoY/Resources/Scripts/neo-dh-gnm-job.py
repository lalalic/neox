"""Own a single Worknode GNM subprocess and publish an atomic exit receipt."""
import os
import re
import fcntl
import signal
import subprocess
import sys
import time
from pathlib import Path

runtime, video, voice = sys.argv[1:4]
maya = sys.argv[4:] == ["maya"]
owner_engine = sys.argv[5] if len(sys.argv) == 6 and sys.argv[4] == "personal" else None
os.umask(0o077)
environment = dict(os.environ)
environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + environment.get("PATH", "")
environment["PYTHONPATH"] = runtime + "/audio-deps:" + runtime + "/upstream"
command = [runtime + "/venv/bin/python", "engine.py", "--video", video, "--voice", voice,
           "--output", "result.mp4", "--weights", runtime + "/weights", "--report", "result.json", "--normalized"]
if owner_engine:
    if not re.fullmatch(r"personal-[a-z0-9-]{1,48}",owner_engine):
        raise ValueError("Invalid owner engine")
    entry = Path(runtime) / "owner-engines" / owner_engine / "run.py"
    if not entry.is_file():
        raise ValueError("Owner engine not installed")
    # Owner engines receive actual file names. Preserve PCM compatibility
    # by decoding only after the compressed MP3 reaches the private node.
    pcm = "owner-voice.wav" if Path(voice).suffix.lower() == ".mp3" else None
    command = [runtime + "/venv/bin/python", str(entry), runtime, video, pcm or voice]
elif maya:
    command += ["--maya-cues", "cues.json", "--maya-core", runtime + "/maya-core"]
code = 1
try:
    lock = open(Path(runtime) / "job.lock", "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        Path("run.log").write_text("Worknode GNM already running; try after it finishes.")
        raise RuntimeError("Worknode GNM already running")
    if Path("cancel").exists():
        code = 130
    else:
        with open("run.log", "wb") as log:
            if owner_engine and pcm:
                subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", voice, "-vn",
                                "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", pcm],
                               env=environment, check=True, timeout=120, stdout=log, stderr=subprocess.STDOUT)
            child = subprocess.Popen(command, env=environment, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
            deadline = time.monotonic() + 900
            while child.poll() is None:
                if Path("cancel").exists() or time.monotonic() > deadline:
                    os.killpg(child.pid, signal.SIGTERM)
                    try:
                        child.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        os.killpg(child.pid, signal.SIGKILL)
                        child.wait()
                    break
                time.sleep(1)
            code = child.returncode or 0
finally:
    Path("status.tmp").write_text(str(code))
    os.replace("status.tmp", "status")
