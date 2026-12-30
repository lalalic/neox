"""Actual local FFmpeg media tests; no provider/network, no personal input."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import struct
import wave
import math
import subprocess
import sys
import tempfile
import unittest

ROOT=Path(__file__).resolve().parents[2]/"Resources"/"Scripts"
sys.path.insert(0,str(ROOT))
import neo_dh_media as media


class NormalizationTest(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.d=Path(self.tmp.name)
        self.video=self.d/"source.mp4"
        self.voice=self.d/"source.wav"
        self.run=self.d/"run"
        self.run.mkdir(mode=0o700)
        self.ff=shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
        if not Path(self.ff).is_file():
            self.skipTest("local ffmpeg required")
        self.cmd("-f","lavfi","-i","sine=frequency=441:sample_rate=44100","-t","3.16","-ac","2",self.voice)

    def cmd(self,*args):
        subprocess.run([self.ff,"-nostdin","-v","error",*map(str,args)],check=True,timeout=90)

    def shot(self,size="720x1280",fps=25,seconds=3.2):
        self.cmd("-f","lavfi","-i",f"testsrc2=size={size}:rate={fps}",
                 "-t",str(seconds),"-c:v","libx264","-pix_fmt","yuv420p","-preset","ultrafast","-crf","10",self.video)

    def test_vertical_no_truncation_shrink_and_idempotent(self):
        self.shot()
        before = (media.fingerprint(self.video),media.fingerprint(self.voice))
        v,a,r=media.normalize(self.video,self.voice,self.run)
        self.assertEqual((r["video"]["width"],r["video"]["height"],r["video"]["frames"]),(720,1280,80))
        self.assertAlmostEqual(r["video"]["duration_s"],3.2,places=2)
        self.assertEqual(r["voice"]["codec"],"mp3")
        self.assertEqual(r["voice"]["sample_rate"],16000)
        self.assertEqual(r["voice"]["channels"],1)
        self.assertLess(abs(r["voice"]["duration_s"]-3.16),.1)
        self.assertLess(r["video"]["bytes"],before[0]["bytes"])
        self.assertLess(r["voice"]["bytes"],before[1]["bytes"]/10)
        self.assertEqual(before,(media.fingerprint(self.video),media.fingerprint(self.voice)))
        self.assertEqual((v,a,r),media.normalize(self.video,self.voice,self.run))
        self.assertEqual(v.stat().st_mode&0o777,0o600)
        print("synthetic 720x1280@25: video",before[0]["bytes"],"->",r["video"]["bytes"],
              "voice",before[1]["bytes"],"->",r["voice"]["bytes"],"frames",r["video"]["frames"])
        with a.open("ab") as f: f.write(b"damage")
        with self.assertRaises(media.MediaError): media.checked_pair(self.run)

    def test_no_upscale_and_cfr30_to_25_full_duration(self):
        self.shot("320x240",30,2)
        _,_,r=media.normalize(self.video,self.voice,self.run)
        self.assertEqual((r["video"]["width"],r["video"]["height"],r["video"]["frames"]),(320,240,50))
        self.assertAlmostEqual(r["video"]["duration_s"],2.0,places=2)

    def test_square_pixel_display_and_iphone_rotation(self):
        self.shot("320x240",25,2)
        rotated=self.d/"rotate.mp4"
        self.cmd("-display_rotation","90","-i",self.video,"-c","copy",rotated)
        self.assertEqual(media.display_size(media.stream(media.metadata(rotated),"video")),(240.0,320.0))
        _,_,r=media.normalize(rotated,self.voice,self.run)
        self.assertEqual((r["video"]["width"],r["video"]["height"],r["video"]["frames"]),(240,320,50))

    def test_anamorphic_aspect_preserved(self):
        self.cmd("-f","lavfi","-i","testsrc2=size=320x240:rate=25","-t","2",
                 "-vf","setsar=4/3","-c:v","libx264","-pix_fmt","yuv420p",self.video)
        _,_,r=media.normalize(self.video,self.voice,self.run)
        self.assertAlmostEqual(r["video"]["width"]/r["video"]["height"],16/9,delta=.015)

    def test_still_image_has_explicit_five_second_visual(self):
        still=self.d/"source.png"
        self.cmd("-f","lavfi","-i","color=red:size=128x96","-frames:v","1","-update","1",still)
        _,_,r=media.normalize(still,self.voice,self.run)
        self.assertEqual((r["video"]["width"],r["video"]["height"],r["video"]["frames"]),(128,96,125))
        self.assertTrue(r["source"]["still_image"])

    def _streaming_fixture(self, frames=24_013):
        with wave.open(str(self.voice),"wb") as wav:
            wav.setnchannels(1); wav.setsampwidth(2); wav.setframerate(24_000)
            wav.writeframes(b"".join(struct.pack("<h",int(8000*math.sin(i*.04))) for i in range(frames)))
        raw = bytearray(self.voice.read_bytes())
        self.assertEqual(raw[36:40], b"data")
        struct.pack_into("<I", raw, 4, media.STREAMING_RIFF)
        struct.pack_into("<I", raw, 40, media.STREAMING_DATA)
        self.voice.write_bytes(raw)
        return bytes(raw)

    def test_real_streaming_pcm_sentinel_copy_and_mp3(self):
        raw = self._streaming_fixture()
        before = subprocess.run([self.ff,"-nostdin","-v","error","-xerror","-i",str(self.voice),
                                 "-map","0:a:0","-f","null","-"],capture_output=True,timeout=30)
        self.assertNotEqual(before.returncode,0,"streaming placeholder must reproduce strict-decoder failure")
        fixed, proof = media.prepare_voice_input(self.voice,self.d)
        repaired = fixed.read_bytes()
        expected = bytearray(raw)
        struct.pack_into("<I", expected, 4, len(raw)-8)
        struct.pack_into("<I", expected, 40, len(raw)-44)
        self.assertEqual(repaired, bytes(expected))
        self.assertEqual(raw, self.voice.read_bytes())
        self.assertEqual(proof["samples"],24_013)
        self.assertEqual(proof["pcm_sha256"],hashlib.sha256(raw[44:]).hexdigest())
        self.assertEqual(fixed.stat().st_mode&0o777,0o600)
        self.shot("96x64",25,1.2)
        _,_,r=media.normalize(self.video,self.voice,self.run)
        self.assertEqual(r["source"]["streaming_pcm_header_repair"]["samples"],24_013)
        self.assertAlmostEqual(r["source"]["voice_duration_s"],24_013/24_000,places=6)
        self.assertLess(abs(r["voice"]["duration_s"]-24_013/24_000),.10)
        self.assertEqual(raw, self.voice.read_bytes())
        self.assertFalse((self.run/"normalized"/"speech-fixed.wav").exists())

    def test_ordinary_truncated_riff_rejected_before_upload(self):
        raw = self.voice.read_bytes()
        self.voice.write_bytes(raw[:-4])
        with self.assertRaisesRegex(media.MediaError, "truncated"):
            media.prepare_voice_input(self.voice,self.d)
        self.shot("96x64",25,1)
        with self.assertRaises(media.MediaError):
            media.normalize(self.video,self.voice,self.run)
        self.assertFalse((self.run/"normalized").exists())

    def test_corrupt_ordinary_data_length_with_matching_riff_size_rejected(self):
        raw = bytearray(self._streaming_fixture())
        struct.pack_into("<I",raw,4,len(raw)-8)
        struct.pack_into("<I",raw,40,len(raw)-44+16)
        self.voice.write_bytes(raw)
        with self.assertRaisesRegex(media.MediaError,"Truncated ordinary RIFF chunk"):
            media.prepare_voice_input(self.voice,self.d)

    def test_streaming_sentinel_requires_strict_pcm_and_alignment(self):
        raw=self._streaming_fixture()
        self.voice.write_bytes(raw[:-1])
        with self.assertRaisesRegex(media.MediaError,"block-misaligned"):
            media.prepare_voice_input(self.voice,self.d)
        broken=bytearray(raw)
        struct.pack_into("<H",broken,32,3)
        self.voice.write_bytes(broken)
        with self.assertRaises(media.MediaError):
            media.prepare_voice_input(self.voice,self.d)
        broken=bytearray(raw)
        struct.pack_into("<I",broken,40,media.STREAMING_DATA+2)
        self.voice.write_bytes(broken)
        with self.assertRaisesRegex(media.MediaError,"Unsupported streaming"):
            media.prepare_voice_input(self.voice,self.d)

    def test_invalid_source_no_published_pair(self):
        self.video.write_bytes(b"not media")
        with self.assertRaises(media.MediaError):media.normalize(self.video,self.voice,self.run)
        self.assertFalse((self.run/"normalized").exists())


if __name__=="__main__": unittest.main()
