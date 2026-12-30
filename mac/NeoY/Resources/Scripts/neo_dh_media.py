#!/usr/bin/env python3
"""One owner-private input contract for all Digital Human Playground runners.

Only canonical H.264/25fps and mono MP3 are transferred. Renderer adapters
may decode PCM after transfer if required. Original source files remain intact.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import signal
import stat
import struct
import subprocess
import tempfile
from fractions import Fraction

PROFILE = "playground-h264-720p25-mp3-mono16k48-v1"
IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp"}
TOOLS = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + os.environ.get("PATH", "")


class MediaError(RuntimeError):
    pass


def binary(name):
    result = shutil.which(name, path=TOOLS)
    if not result:
        raise MediaError("Missing required local tool: " + name)
    return result


def run(args, timeout):
    try:
        return subprocess.run([binary(args[0]), *map(str, args[1:])], stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True, timeout=timeout).stdout
    except (OSError, subprocess.SubprocessError):
        # Don't disclose original absolute paths/embedded metadata from stderr.
        raise MediaError(args[0] + " could not normalize or validate local input") from None


def metadata(path):
    try:
        return json.loads(run(["ffprobe", "-v", "error", "-protocol_whitelist", "file,pipe",
                               "-show_streams", "-show_format", "-of", "json", path], 45))
    except (ValueError, TypeError):
        raise MediaError("Invalid media metadata") from None


def rational(value):
    try:
        return Fraction(str(value).replace(":", "/"))
    except (ValueError, ZeroDivisionError):
        return Fraction(0)


def stream(data, kind):
    value = next((x for x in data.get("streams", []) if x.get("codec_type") == kind and not x.get("disposition", {}).get("attached_pic", 0)), None)
    if not value:
        raise MediaError("Required " + kind + " stream missing")
    return value


def seconds(data, kind):
    st = stream(data, kind)
    for raw in (st.get("duration"), data.get("format", {}).get("duration")):
        try:
            v = float(raw)
            if math.isfinite(v) and v > 0:
                return v
        except (TypeError, ValueError):
            pass
    raise MediaError("Media duration is unavailable")


def fingerprint(path):
    if not path.is_file() or path.is_symlink():
        raise MediaError("Input must be a regular local file")
    digest = hashlib.sha256()
    size = 0
    with path.open("rb") as source:
        while True:
            block = source.read(1024 * 1024)
            if not block:
                break
            size += len(block)
            digest.update(block)
    if size <= 0:
        raise MediaError("Empty media input")
    return {"bytes": size, "sha256": digest.hexdigest()}


def display_size(video):
    try:
        w, h = int(video["width"]), int(video["height"])
    except (KeyError, TypeError, ValueError):
        raise MediaError("Invalid video geometry") from None
    sar = rational(video.get("sample_aspect_ratio", "1:1")) or Fraction(1)
    if w < 2 or h < 2 or sar <= 0 or sar > 8:
        raise MediaError("Unsupported video geometry")
    angles = [x["rotation"] for x in video.get("side_data_list", []) if "rotation" in x]
    if not angles and "rotate" in video.get("tags", {}):
        angles = [video["tags"]["rotate"]]
    try:
        rotation = float(angles[0]) if angles else 0
        if not math.isfinite(rotation) or abs(rotation / 90 - round(rotation / 90)) > .001:
            raise MediaError("Non-right-angle video rotation is unsupported")
        swap = round(rotation / 90) % 2 != 0
    except (ValueError, TypeError):
        raise MediaError("Unsupported video rotation") from None
    dw, dh = float(w * sar), float(h)
    return (dh, dw) if swap else (dw, dh)


def target_size(video):
    w, h = display_size(video)
    max_w, max_h = (1280, 720) if w >= h else (720, 1280)
    ratio = min(1, max_w / w, max_h / h)
    # Round to even dimensions for yuv420p, never upscale a smaller source.
    tw, th = (int(w * ratio + 1e-7) // 2 * 2, int(h * ratio + 1e-7) // 2 * 2)
    if min(tw, th) < 2 or abs((tw / th) / (w / h) - 1) > max(.01, 2 / min(tw, th)):
        raise MediaError("Cannot preserve display aspect at supported dimensions")
    return tw, th


def frame_count(st):
    try:
        n = int(st.get("nb_frames"))
        return n if n > 0 else None
    except (TypeError, ValueError):
        return None


def canonical_video(data, size, expected_seconds, expected_count=None):
    v = stream(data, "video")
    if (v.get("codec_name") != "h264" or v.get("pix_fmt") != "yuv420p"
            or (v.get("width"), v.get("height")) != size
            or rational(v.get("avg_frame_rate")) != 25
            or rational(v.get("sample_aspect_ratio") or "1:1") not in (0, 1)
            or display_size(v) != tuple(map(float, size))
            or any(x.get("codec_type") == "audio" for x in data["streams"])):
        raise MediaError("Normalized video is not the canonical geometry/codec")
    d = seconds(data, "video")
    if abs(expected_seconds - d) > .081:
        raise MediaError("Normalization altered video duration")
    n = frame_count(v)
    if n is None or abs(n - d * 25) > 1.1:
        raise MediaError("Video frame count does not match its timeline")
    if expected_count is not None and n != expected_count:
        raise MediaError("Already-25fps reference lost or gained frames")
    return {"codec": "h264", "width": size[0], "height": size[1], "fps": 25, "frames": n, "duration_s": d}


def canonical_voice(data, expected_seconds):
    a = stream(data, "audio")
    duration = seconds(data, "audio")
    try:
        bitrate = int(a.get("bit_rate", 0))
    except (TypeError, ValueError):
        bitrate = 0
    if (a.get("codec_name") != "mp3" or a.get("sample_rate") != "16000" or a.get("channels") != 1
            or not 44_000 <= bitrate <= 52_000 or abs(expected_seconds - duration) > .10):
        raise MediaError("Normalization altered narration or audio profile")
    return {"codec": "mp3", "sample_rate": 16000, "channels": 1, "duration_s": duration, "target_bitrate": 48000}


def record(path, fields):
    fingerprint_data = fingerprint(path)
    return {**fields, **fingerprint_data}


def private_regular(path, max_bytes):
    attributes = path.lstat()
    if (not stat.S_ISREG(attributes.st_mode) or attributes.st_uid != os.getuid()
            or attributes.st_mode & 0o077 or attributes.st_size <= 0
            or (max_bytes is not None and attributes.st_size > max_bytes)):
        raise MediaError("Invalid private normalization artifact")


def checked_pair(directory):
    """Return only verified existing canonical files from the exact run."""
    directory = Path(directory).resolve(strict=True)
    normalized = directory / "normalized"
    attrs = normalized.lstat()
    if not stat.S_ISDIR(attrs.st_mode) or attrs.st_uid != os.getuid() or attrs.st_mode & 0o077:
        raise MediaError("Invalid normalization directory")
    receipt = normalized / "receipt.json"
    private_regular(receipt, 8192)
    try:
        info = json.loads(receipt.read_text())
        if info.get("profile") != PROFILE:
            raise MediaError("Normalization profile mismatch")
        paths = [normalized / "video.mp4", normalized / "voice.mp3"]
        for path, key in zip(paths, ["video", "voice"]):
            private_regular(path, None)
            actual = fingerprint(path)
            if any(info[key][k] != v for k, v in actual.items()):
                raise MediaError("Normalized input digest mismatch")
        return (*paths, info)
    except (ValueError, KeyError, TypeError):
        raise MediaError("Invalid normalization receipt") from None


# Some streaming PCM writers finalize neither RIFF length nor data length:
# their exact placeholder pair is 0x7fffffbf / 0x7fffff9b. This is not a
# general truncated-WAV repair. Only the known minimal, unambiguous 44-byte
# PCM16 envelope is recognized; all samples must be present and block aligned.
STREAMING_RIFF = 0x7fffffbf
STREAMING_DATA = 0x7fffff9b


def prepare_voice_input(original, scratch):
    size = original.stat().st_size
    with original.open("rb") as source:
        header = source.read(44)
        if header[:4] != b"RIFF" or header[8:12] != b"WAVE":
            return original, None
        if len(header) < 12:
            raise MediaError("Invalid RIFF/WAVE header")
        declared = struct.unpack_from("<I", header, 4)[0]
        if declared != STREAMING_RIFF:
            # Check ordinary RIFF length and every bounded chunk. Never pardon
            # incomplete packets/truncation just because FFmpeg can decode part.
            end = declared + 8
            if end != size or end < 12:
                raise MediaError("Ordinary RIFF/WAV has an inconsistent or truncated length")
            offset = 12
            while offset < end:
                if end - offset < 8:
                    raise MediaError("Truncated ordinary RIFF chunk")
                source.seek(offset)
                chunk = source.read(8)
                if len(chunk) != 8:
                    raise MediaError("Truncated ordinary RIFF chunk")
                length = struct.unpack_from("<I", chunk, 4)[0]
                offset += 8 + length + (length & 1)
                if offset > end:
                    raise MediaError("Truncated ordinary RIFF chunk")
            return original, None

        if (len(header) != 44 or header[12:20] != b"fmt " + struct.pack("<I", 16)
                or header[36:44] != b"data" + struct.pack("<I", STREAMING_DATA)):
            raise MediaError("Unsupported streaming WAV header; no samples guessed")
        pcm, channels, sample_rate, byte_rate, align, bits = struct.unpack_from("<HHIIHH", header, 20)
        payload = size - 44
        if (pcm != 1 or bits != 16 or not 1 <= channels <= 8 or not 8000 <= sample_rate <= 192000
                or align != channels * 2 or byte_rate != sample_rate * align
                or not 0 < payload < STREAMING_DATA or payload % align != 0):
            raise MediaError("Invalid or block-misaligned streaming PCM; no samples guessed")

        repaired = Path(scratch) / "speech-fixed.wav"
        fixed = bytearray(header)
        struct.pack_into("<I", fixed, 4, size - 8)
        struct.pack_into("<I", fixed, 40, payload)
        count = 0
        digest = hashlib.sha256()
        with repaired.open("xb") as output:
            os.fchmod(output.fileno(), 0o600)
            output.write(fixed)
            while True:
                block = source.read(1024 * 1024)
                if not block:
                    break
                count += len(block)
                digest.update(block)
                output.write(block)
            output.flush()
            os.fsync(output.fileno())
        if count != payload or repaired.stat().st_size != size:
            raise MediaError("Streaming PCM changed during private repair")
        # Confirm the private copy differs solely in the two size words.
        copied = hashlib.sha256()
        with repaired.open("rb") as f:
            if f.read(44) != bytes(fixed):
                raise MediaError("Private WAV header validation failed")
            while True:
                block = f.read(1024 * 1024)
                if not block:
                    break
                copied.update(block)
        if copied.digest() != digest.digest():
            raise MediaError("Private WAV sample validation failed")
        return repaired, {"samples": payload // align, "sample_rate": sample_rate,
                          "channels": channels, "pcm_bytes": payload,
                          "pcm_sha256": digest.hexdigest(), "header_only": True}


def normalize(video, voice, directory):
    video = Path(video).resolve(strict=True)
    voice = Path(voice).resolve(strict=True)
    directory = Path(directory).resolve(strict=True)
    target = directory / "normalized"
    originals = {"video": fingerprint(video), "voice": fingerprint(voice)}
    if target.exists() or target.is_symlink():
        v, a, receipt = checked_pair(directory)
        if receipt.get("originals") != originals:
            raise MediaError("This run's normalized inputs belong to different source files")
        return v, a, receipt

    vid = metadata(video)
    source = stream(vid, "video")
    tw, th = target_size(source)
    still = video.suffix.lower() in IMAGE_EXTENSIONS
    dur = 5.0 if still else seconds(vid, "video")  # still images have no timeline
    source_fps = rational(source.get("avg_frame_rate"))
    exact_source_frames = frame_count(source) if not still and source_fps == 25 and rational(source.get("r_frame_rate")) == 25 else None

    with tempfile.TemporaryDirectory(prefix=".normalize-", dir=directory) as temp:
        voice_input, repair = prepare_voice_input(voice, temp)
        snd = metadata(voice_input)
        speech_dur = seconds(snd, "audio")
        if repair is not None:
            expected_pcm = repair["samples"] / repair["sample_rate"]
            if abs(speech_dur - expected_pcm) > 1 / repair["sample_rate"]:
                raise MediaError("Repaired PCM duration does not match the exact sample count")
            speech_dur = expected_pcm
            print(f"Recognized streaming WAV header; private header-only repair preserved "
                  f"{repair['samples']} PCM frames at {repair['sample_rate']} Hz", flush=True)
        if not (0 < speech_dur <= 120.000001):
            raise MediaError("Narration must be no longer than 120 seconds")
        dest = Path(temp) / "ready"
        dest.mkdir(mode=0o700)
        visual = dest / "video.mp4"
        audio = dest / "voice.mp3"
        common = ["ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "file,pipe"]
        inp = common + (["-loop", "1", "-framerate", "25"] if still else []) + ["-i", video, "-map", f"0:{source['index']}", "-an", "-map_metadata", "-1", "-map_chapters", "-1"]
        # FFmpeg auto-orients iPhone recordings before scaling. Normalization uses
        # the display geometry computed from SAR and rotation, and then square pixels.
        filters = f"fps=25:round=near,scale={tw}:{th},setsar=1"
        run(inp + ["-vf", filters, * (["-t", "5"] if still else []), "-c:v", "libx264", "-pix_fmt", "yuv420p",
                   "-preset", "fast", "-crf", "28", "-movflags", "+faststart", visual], 600)
        # If already canonical, a remux may be *smaller* and avoids degrading
        # a well-compressed source. Never bypass dimensions, timebase or audio removal.
        if (not still and source.get("codec_name") == "h264" and source.get("pix_fmt") == "yuv420p"
                and (source.get("width"), source.get("height")) == (tw, th) and source_fps == 25
                and display_size(source) == (float(tw), float(th)) and exact_source_frames):
            copy = dest / "copy.mp4"
            try:
                run(inp + ["-c:v", "copy", "-movflags", "+faststart", copy], 120)
                canonical_video(metadata(copy), (tw, th), dur, exact_source_frames)
                if copy.stat().st_size <= visual.stat().st_size:
                    os.replace(copy, visual)
            except MediaError:
                pass
            if copy.exists():
                copy.unlink()

        run(common + ["-i", voice_input, "-map", f"0:{stream(snd, 'audio')['index']}", "-vn", "-map_metadata", "-1", "-map_chapters", "-1",
                      "-ar", "16000", "-ac", "1", "-c:a", "libmp3lame", "-b:a", "48k", audio], 120)

        # Validate actual output; a successful ffmpeg exit alone is not enough.
        v = canonical_video(metadata(visual), (tw, th), dur, exact_source_frames)
        a = canonical_voice(metadata(audio), speech_dur)
        run(common + ["-i", visual, "-map", "0:v:0", "-f", "null", "-"], 600)
        run(common + ["-i", audio, "-map", "0:a:0", "-f", "null", "-"], 120)
        if fingerprint(video) != originals["video"] or fingerprint(voice) != originals["voice"]:
            raise MediaError("Original input changed while preparing; no upload was made")
        receipt = {
            "profile": PROFILE, "originals": originals,
            "source": {"video_duration_s": dur, "voice_duration_s": speech_dur,
                       "video_display_size": display_size(source), "video_fps": str(source_fps), "still_image": still},
            "video": record(visual, v), "voice": record(audio, a),
        }
        if repair is not None:
            receipt["source"]["streaming_pcm_header_repair"] = repair
        for path in [visual, audio]:
            path.chmod(0o600)
        with (dest / "receipt.json").open("x", encoding="utf-8") as f:
            json.dump(receipt, f, ensure_ascii=False, indent=2)
            f.flush()
            os.fsync(f.fileno())
        (dest / "receipt.json").chmod(0o600)
        dest.rename(target)
    return checked_pair(directory)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("video", type=Path)
    p.add_argument("voice", type=Path)
    p.add_argument("directory", type=Path)
    a = p.parse_args()
    os.umask(0o077)
    def interrupted(*_):
        raise MediaError("Normalization stopped before upload")
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(sig, interrupted)
    try:
        _, _, receipt = normalize(a.video, a.voice, a.directory)
        v, au = receipt["video"], receipt["voice"]
        print(f"Normalized H.264 {v['width']}x{v['height']} {v['frames']} frames @25fps, "
              f"{v['duration_s']:.3f}s, {v['bytes']} bytes; mono MP3 {au['duration_s']:.3f}s, {au['bytes']} bytes; "
              "originals unchanged", flush=True)
    except (MediaError, OSError, ValueError, subprocess.SubprocessError) as e:
        print(str(e) if isinstance(e, MediaError) else "Private normalization failed; no upload made", flush=True)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
