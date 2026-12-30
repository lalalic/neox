import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Resources/Scripts"))
SPEC = importlib.util.spec_from_file_location("retalk", ROOT / "Resources/Scripts/neo-dh-videoretalk.py")
retalk = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(retalk)
TASK = "12345678-aaaa-bbbb-cccc-123456789abc"


class VideoRetalkTests(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.TemporaryDirectory()
        self.addCleanup(self.t.cleanup)
        self.d = Path(self.t.name)
        self.out = self.d / "result.mp4"
        self.calls = []

    def sources(self):
        for name in ("video.mp4", "voice.mp3"):
            (self.d / name).write_bytes(b"fixture")

    def process(self, **kw):
        with patch.object(retalk, "prepared_upload", return_value=(self.d / "video.mp4", self.d / "voice.mp3")):
            return retalk.process(self.d, self.out, poll_interval=0, wait_seconds=1, **kw)

    def test_submit_once_poll_retry_download_retry(self):
        self.sources()
        polls = downloads = 0

        def api(args, timeout):
            nonlocal polls, downloads
            self.calls.append(args)
            if args[0] == "file":
                return 0, {"url":"oss://fixture/" + Path(args[args.index("--file")+1]).name,"model":"videoretalk"}
            if args[1] == "retalk":
                self.assertEqual(args[args.index("--video")+1], "oss://fixture/video.mp4")
                self.assertEqual(args[args.index("--audio")+1], "oss://fixture/voice.mp3")
                self.assertEqual(retalk.read(self.d / retalk.RECEIPT)["state"], "submitting")
                self.assertIn("--async", args)
                return 0, {"task_id": TASK}
            self.assertIn(TASK, args)
            if args[1] == "task":
                polls += 1
                return (1, {}) if polls == 1 else (0, {"task_id": TASK, "task_status": "SUCCEEDED"})
            downloads += 1
            Path(args[args.index("--out") + 1]).write_bytes(b"fixture-video")
            return (1, {}) if downloads == 1 else (0, {})

        with patch.object(retalk, "invoke", side_effect=api), patch.object(retalk, "verify", return_value=True):
            self.process()
            self.process(resume_only=True)
        self.assertEqual(sum(a[1] == "retalk" for a in self.calls), 1)
        self.assertEqual(downloads, 2)
        self.assertEqual(self.out.read_bytes(), b"fixture-video")
        self.assertEqual(retalk.read(self.d / retalk.RECEIPT)["task_id"], TASK)

    def test_unknown_submit_refuses_retry_in_same_run(self):
        self.sources()
        with patch.object(retalk, "upload_media", side_effect=["oss://fixture/video","oss://fixture/audio"]), patch.object(retalk, "invoke", return_value=(124, {})) as api:
            with self.assertRaisesRegex(retalk.RunError, "no task ID"):
                self.process()
            with self.assertRaisesRegex(retalk.RunError, "No resumable task ID"):
                self.process()
        self.assertEqual(api.call_count, 1)
        self.assertEqual(retalk.read(self.d / retalk.RECEIPT)["state"], "uncertain")

    def test_upload_retry_does_not_cross_paid_boundary(self):
        self.sources()
        with patch.object(retalk.time, "sleep"), patch.object(retalk, "invoke", side_effect=[
            (124, {}), (0, {"url":"oss://fixture/video", "model":"videoretalk"}),
            (124, {}), (124, {}),
        ]) as api:
            with self.assertRaisesRegex(retalk.RunError, "Audio upload failed before paid submission"):
                self.process()
        self.assertEqual([c.args[0][0] for c in api.call_args_list], ["file"]*4)
        self.assertFalse((self.d / retalk.RECEIPT).exists())
        self.assertFalse(self.out.exists())

    def test_invalid_upload_receipt_is_not_a_paid_submission(self):
        self.sources()
        with patch.object(retalk.time, "sleep"), patch.object(retalk, "invoke",
                return_value=(0, {"url":"https://untrusted.invalid/file", "model":"videoretalk"})) as api:
            with self.assertRaisesRegex(retalk.RunError, "Video upload failed before paid submission"):
                self.process()
        self.assertEqual(api.call_count, 2)
        self.assertFalse((self.d / retalk.RECEIPT).exists())

    def test_resume_requires_saved_exact_task_and_never_uploads(self):
        with patch.object(retalk, "invoke") as api:
            with self.assertRaisesRegex(retalk.RunError, "No saved provider task ID"):
                self.process(resume_only=True)
        api.assert_not_called()
        retalk.save(self.d / retalk.RECEIPT, {"state": "RUNNING", "task_id": TASK})
        def api(args, timeout):
            self.calls.append(args)
            self.assertIn(TASK, args)
            if args[1] == "task":
                return 0, {"task_id": TASK, "task_status": "SUCCEEDED"}
            Path(args[args.index("--out") + 1]).write_bytes(b"fixture-video")
            return 0, {}
        with patch.object(retalk, "invoke", side_effect=api), patch.object(retalk, "verify", return_value=True):
            self.process(resume_only=True)
        self.assertEqual([a[1] for a in self.calls], ["task", "download"])

    def test_terminal_status_and_mismatched_task_not_downloaded(self):
        for status in ("FAILED", "CANCELED", "UNKNOWN"):
            retalk.save(self.d / retalk.RECEIPT, {"state": "RUNNING", "task_id": TASK})
            with patch.object(retalk, "invoke", return_value=(0, {"task_id": TASK, "task_status": status})) as api:
                with self.assertRaisesRegex(retalk.RunError, "ended: " + status):
                    self.process(resume_only=True)
                self.assertEqual(api.call_count, 1)
            self.assertFalse(self.out.exists())
        retalk.save(self.d / retalk.RECEIPT, {"state": "RUNNING", "task_id": TASK})
        with patch.object(retalk, "invoke", return_value=(0, {"task_id": "other", "task_status": "SUCCEEDED"})) as api:
            with patch.object(retalk.time, "monotonic", side_effect=[0, 0, 2, 3]):
                with self.assertRaisesRegex(retalk.RunError, "receipt retained"):
                    self.process(resume_only=True)
            self.assertEqual(api.call_count, 1)
        self.assertFalse(self.out.exists())

    def test_upload_timeout_scales_to_transfer_size(self):
        media = self.d / "voice.mp3"
        with media.open("wb") as f:
            f.truncate(2_490_000)
        with patch.object(retalk, "invoke", return_value=(0, {"model":"videoretalk","url":"oss://fixture/voice.mp3"})) as cli:
            self.assertEqual(retalk.upload_media(media,"Audio"),"oss://fixture/voice.mp3")
            args, timeout = cli.call_args.args
            self.assertEqual(args[args.index("--timeout")+1],"279")
            self.assertEqual(timeout,299)

    def test_provider_failure_message_without_secrets(self):
        p = subprocess.CompletedProcess(["bl"], 5, "", "Request timed out https://signed.example/private")
        with patch.object(retalk.subprocess, "run", return_value=p):
            self.assertEqual(retalk.invoke(["video", "retalk"], 10), (5, {"safe_error": "Request timed out"}))

    def test_result_validation_real_media(self):
        ffmpeg = "/opt/homebrew/bin/ffmpeg"
        if not Path(ffmpeg).is_file():
            self.skipTest("ffmpeg unavailable")
        subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                        "color=red:size=64x64:rate=25", "-f", "lavfi", "-i",
                        "sine=frequency=440:sample_rate=16000", "-t", "0.2", "-c:v", "libx264",
                        "-c:a", "aac", str(self.out)], check=True)
        self.assertTrue(retalk.verify(self.out))
        self.out.write_bytes(b"not media")
        self.assertFalse(retalk.verify(self.out))

    def test_real_runner_entry_with_isolated_cli_and_same_task_recovery(self):
        ffmpeg = "/opt/homebrew/bin/ffmpeg"
        if not Path(ffmpeg).is_file():
            self.skipTest("ffmpeg unavailable")
        # A real local fixture, with no paid model invocation or private media.
        fixture = self.d / "fixture.mp4"
        speech = self.d / "fixture.wav"
        subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                        "color=blue:size=64x64:rate=25", "-f", "lavfi", "-i",
                        "sine=frequency=440:sample_rate=16000", "-t", "0.2", "-c:v", "libx264",
                        "-c:a", "aac", str(fixture)], check=True)
        subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-i", str(fixture),
                        "-vn", "-ac", "1", str(speech)], check=True)
        fake = self.d / "bin"
        fake.mkdir()
        cli = fake / "bl"
        cli.write_text(r"""#!/usr/bin/env python3
import json, os, shutil, sys
args=sys.argv[1:]
with open(os.environ['FIXTURE_CALLS'],'a') as f:
 f.write(args[1]+'\n')
if args[0]=='file':
 print(json.dumps({'url':'oss://fixture/'+os.path.basename(args[args.index('--file')+1]), 'model':'videoretalk'}))
elif args[1]=='retalk':
 assert '--async' in args and '--timeout' in args
 assert args[args.index('--video')+1]=='oss://fixture/video.mp4'
 assert args[args.index('--audio')+1]=='oss://fixture/voice.mp3'
 print(json.dumps({'task_id':os.environ['FIXTURE_TASK']}))
elif args[1]=='task':
 assert args[args.index('--task-id')+1]==os.environ['FIXTURE_TASK']
 print(json.dumps({'task_id':os.environ['FIXTURE_TASK'],'task_status':'SUCCEEDED'}))
elif args[1]=='download':
 assert args[args.index('--task-id')+1]==os.environ['FIXTURE_TASK']
 shutil.copyfile(os.environ['FIXTURE_VIDEO'],args[args.index('--out')+1])
 print('{}')
else: sys.exit(99)
""")
        cli.chmod(0o700)
        run = self.d / "run"
        run.mkdir(mode=0o700)
        prompt = run / "prompt.txt"
        prompt.write_text("")
        out = run / "result.mp4"
        log = self.d / "calls"
        env = {**os.environ, "PATH": str(fake)+":/opt/homebrew/bin:/usr/bin:/bin",
               "FIXTURE_CALLS": str(log), "FIXTURE_TASK": TASK, "FIXTURE_VIDEO": str(fixture)}
        subprocess.run(["zsh", str(ROOT / "Resources/Scripts/neo-dh-run.sh"), "videoretalk-bailian",
                        str(fixture), str(speech), str(out), str(run), str(prompt), "0.5"],
                       env=env, check=True, timeout=30)
        self.assertTrue(retalk.verify(out))
        from neo_dh_media import checked_pair
        visual, narration, normalized = checked_pair(run)
        self.assertEqual(visual.name, "video.mp4")
        self.assertEqual(narration.name, "voice.mp3")
        self.assertEqual(normalized["video"]["frames"], 5)
        self.assertEqual(retalk.read(run / retalk.RECEIPT)["task_id"], TASK)
        out.unlink() # Synthetic fixture only.
        subprocess.run(["python3", str(ROOT / "Resources/Scripts/neo-dh-videoretalk.py"),
                        str(run), str(out), "--resume-only"], env=env, check=True, timeout=30)
        self.assertTrue(retalk.verify(out))
        self.assertEqual(log.read_text().splitlines(), ["upload", "upload", "retalk", "task", "download", "task", "download"])


if __name__ == "__main__":
    unittest.main()
