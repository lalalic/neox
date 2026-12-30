"""No network/provider, only private synthetic receipts and injected CLI responses."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2] / "Resources" / "Scripts"
sys.path.insert(0,str(ROOT))
spec = importlib.util.spec_from_file_location("dh_providers", ROOT / "neo-dh-providers.py")
providers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(providers)
TASK = "12345678-abcd-4000-8000-abcdef123456"
ENDPOINT = "https://fixture.cn-beijing.maas.bailian.aliyuncs.com/api/v1"


class ProvidersTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.d = Path(self.tmp.name)
        self.out = self.d / "result.mp4"
        for name in ("video.mp4", "voice.mp3", "prompt.txt"):
            (self.d / name).write_text("fixture")
        self.calls = []
        checker = patch.object(providers,"checked_pair",return_value=(self.d/"video.mp4",self.d/"voice.mp3",{}))
        checker.start()
        self.addCleanup(checker.stop)

    def tearDown(self):
        self.tmp.cleanup()

    def test_happywan_single_submit_exact_workspace_resume(self):
        r = self.d / "happywan-receipt.json"
        def cli(args, timeout):
            self.calls.append(args)
            if args[1:3] == ["video", "ref"]:
                return json.dumps({"task_id": TASK, "base_url": ENDPOINT, "config": "fixture"})
            self.assertIn(ENDPOINT, args)
            self.assertIn(TASK, args)
            if args[2:4] == ["task", "get"]:
                if len(self.calls) == 2:
                    raise providers.Failure("lost response")
                return json.dumps({"task_id": TASK, "task_status": "SUCCEEDED"})
            Path(args[args.index("--out") + 1]).write_bytes(b"synthetic")
            return "{}"
        with patch.object(providers, "call", side_effect=cli), patch.object(providers.time, "sleep", lambda _: None):
            providers.happywan(r, None, self.out, False, self.d, ["2", "16:9"])
            providers.happywan(r, json.loads(r.read_text()), self.out, True, self.d, [])
        self.assertEqual(sum(a[1:3] == ["video", "ref"] for a in self.calls), 1)
        self.assertEqual(self.out.read_bytes(), b"synthetic")

    def test_happywan_lost_submit_never_relaunches(self):
        r = self.d / "happywan-receipt.json"
        with patch.object(providers, "call", side_effect=providers.Failure("lost")) as cli:
            with self.assertRaises(providers.Failure):
                providers.happywan(r, None, self.out, False, self.d, ["2", "16:9"])
            with self.assertRaises(providers.Failure):
                providers.happywan(r, json.loads(r.read_text()), self.out, True, self.d, [])
            self.assertEqual(cli.call_count, 1)
        self.assertEqual(json.loads(r.read_text())["state"], "submitting")

    def test_workspace_redirect_never_sends_credentials(self):
        self.assertRaises(providers.Failure, providers.happywan_endpoint, "https://aliyuncs.com.evil.test/api/v1")
        self.assertRaises(providers.Failure, providers.happywan_endpoint, "https://api.aliyuncs.com/api/v1?secret=x")

    def test_kaggle_private_version_pinned_recovery(self):
        r = self.d / "kaggle-receipt.json"
        kernel = None
        def cli(args, timeout):
            nonlocal kernel
            self.calls.append(args)
            if args[1:3] == ["config", "view"]:
                return "- username: test-user"
            if args[1] == "--version":
                return "Kaggle API 2.2.6"
            if args[1:3] == ["datasets", "create"]:
                metadata = json.loads((Path(args[args.index("-p")+1])/"dataset-metadata.json").read_text())
                self.assertRegex(metadata["id"], r"^test-user/neo-dh-[a-f0-9]{18}-input$")
                return ""
            if args[1:3] == ["datasets", "status"]:
                return json.dumps({"status":"ready","current_version_number":1})
            if args[1:3] == ["kernels", "push"]:
                metadata = json.loads((Path(args[args.index("-p")+1])/"kernel-metadata.json").read_text())
                self.assertTrue(metadata["is_private"])
                kernel = metadata["id"]
                self.assertEqual(metadata["dataset_sources"], [kernel+"-input"])
                self.assertTrue((self.d/"kaggle-input"/"voice.mp3").is_file())
                self.assertFalse((self.d/"kaggle-input"/"voice.wav").exists())
                return "Kernel version 1 successfully pushed. Please check progress at https://www.kaggle.com/code/"+kernel
            self.assertEqual(args[3],kernel+"/1")
            if args[1:3] == ["kernels", "status"]:
                return kernel+'/1 has status "KernelWorkerStatus.COMPLETE"'
            if args[1:3] == ["kernels", "files"]:
                return json.dumps([{"name":"infinitetalk.mp4","size":9}])
            if args[1:3] == ["kernels","output"]:
                (Path(args[args.index("-p")+1])/"infinitetalk.mp4").write_bytes(b"synthetic")
                return ""
            self.fail(str(args))
        with patch.object(providers, "call", side_effect=cli), patch.object(providers.time, "sleep", lambda _: None):
            providers.kaggle(r,None,self.out,False,self.d,[])
            providers.kaggle(r,json.loads(r.read_text()),self.out,True,self.d,[])
        self.assertEqual(sum(a[1:3]==["kernels","push"] for a in self.calls),1)
        self.assertEqual(self.out.read_bytes(),b"synthetic")

    def test_kaggle_ambiguous_version_cannot_resume(self):
        with patch.object(providers, "call") as cli:
            with self.assertRaises(providers.Failure):
                providers.kaggle(self.d/"receipt.json",{"state":"submitting","kernel":"test-user/neo-dh-"+("a"*18)},self.out,True,self.d,[])
            cli.assert_not_called()


class SupervisorTest(unittest.TestCase):
    def test_nonzero_and_corrupt_result_receipt_and_duplicate(self):
        for code, command in [(1,"raise SystemExit(1)"),(1,"open('result.mp4','w').write('not a movie')")]:
            with tempfile.TemporaryDirectory() as root:
                d=Path(root)
                token="abcdabcd-1234-1234-1234-123456789012"
                args=[sys.executable,str(ROOT/"neo-dh-supervise.py"),token,"20",sys.executable,"-c",command]
                result=subprocess.run(args,cwd=d,capture_output=True)
                self.assertNotEqual(result.returncode,0)
                receipt=json.loads((d/f"attempt-{token}.json").read_text())
                self.assertEqual(receipt["state"],"failed")
                result=subprocess.run(args,cwd=d,capture_output=True)
                self.assertNotEqual(result.returncode,0)
                self.assertEqual(receipt,json.loads((d/f"attempt-{token}.json").read_text()))

    def test_cancel_before_spawn_is_not_launch(self):
        with tempfile.TemporaryDirectory() as root:
            d=Path(root); token="abcdabcd-1234-1234-1234-123456789012"
            (d/f"attempt-{token}.stop").touch()
            result=subprocess.run([sys.executable,str(ROOT/"neo-dh-supervise.py"),token,"20",sys.executable,"-c","open('launched','w').write('x')"],cwd=d,capture_output=True)
            self.assertNotEqual(result.returncode,0)
            self.assertFalse((d/"launched").exists())
            self.assertEqual(json.loads((d/f"attempt-{token}.json").read_text())["state"],"stopped")


if __name__=="__main__":
    unittest.main()
