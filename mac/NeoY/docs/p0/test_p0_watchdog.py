"""Isolated rollback test. Never call launchctl or touch /Applications."""
import os
from http.server import BaseHTTPRequestHandler, HTTPServer
from threading import Thread
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[2] / "Resources/Scripts/upgrade-watchdog.sh"

class WatchdogTests(unittest.TestCase):
    def test_unhealthy_candidate_rolls_back_to_prior_bundle(self):
        with tempfile.TemporaryDirectory(prefix="neo-watchdog-") as tmp:
            root = Path(tmp)
            target = root / "NeoY.app"
            old = root / "NeoY.previous.app"
            for base, label in ((target, "broken"), (old, "previous")):
                exe = base / "Contents/MacOS/NeoY"
                exe.parent.mkdir(parents=True)
                exe.write_text(label)
                exe.chmod(0o755)
            trigger = root / "trigger"
            trigger.touch()
            env = dict(os.environ, NEO_HOME=str(root / ".neo"), NEOY_TEST_MODE="1", NEOY_DEST=str(target),
                NEOY_BACKUP=str(old), NEOY_TRIGGER_FILE=str(trigger),
                NEOY_UPGRADE_LOG=str(root / "upgrade.log"),
                NEOY_STARTUP_TIMEOUT="1", NEOY_ROLLBACK_TIMEOUT="1",
                NEOY_HEALTH_URL="http://127.0.0.1:1/no-listener",
                NEOY_EXPECTED_HASH="intentionally-invalid")
            result = subprocess.run(["/bin/zsh", str(SCRIPT)], env=env,
                                    capture_output=True, text=True, timeout=12)
            self.assertEqual(result.returncode, 3, result.stderr)
            self.assertEqual((target / "Contents/MacOS/NeoY").read_text(), "previous")
            self.assertFalse(old.exists())
            self.assertIn("rolling back", (root / "upgrade.log").read_text())

    def test_first_layout_failure_does_not_launch_incompatible_backup(self):
        with tempfile.TemporaryDirectory(prefix="neo-layout-watchdog-") as tmp:
            root = Path(tmp)
            target, old = root / "Neo.app", root / "Neo.pre-layout.app"
            for base, label in ((target, "candidate"), (old, "old-layout")):
                exe = base / "Contents/MacOS/NeoY"
                exe.parent.mkdir(parents=True)
                exe.write_text(label)
                exe.chmod(0o755)
            neo = root / ".neo"
            (neo / "state").mkdir(parents=True)
            (neo / "layout-v1").write_text("1\n")
            trigger = root / "trigger"
            trigger.touch()
            env = dict(os.environ, NEO_HOME=str(neo), NEOY_TEST_MODE="1",
                NEOY_FIRST_LAYOUT_CUTOVER="1", NEOY_DEST=str(target),
                NEOY_BACKUP=str(old), NEOY_TRIGGER_FILE=str(trigger),
                NEOY_UPGRADE_LOG=str(root / "upgrade.log"),
                NEOY_STARTUP_TIMEOUT="1", NEOY_ROLLBACK_TIMEOUT="1",
                NEOY_HEALTH_URL="http://127.0.0.1:1/no-listener",
                NEOY_EXPECTED_HASH="intentionally-invalid")
            result = subprocess.run(["/bin/zsh", str(SCRIPT)], env=env,
                capture_output=True, text=True, timeout=12)
            self.assertEqual(result.returncode, 4, result.stderr)
            self.assertEqual((target / "Contents/MacOS/NeoY").read_text(), "candidate")
            self.assertEqual((old / "Contents/MacOS/NeoY").read_text(), "old-layout")
            self.assertFalse((neo / "state/layout-app-ready").exists())
            self.assertIn("coordinated recovery", (root / "upgrade.log").read_text())

    def test_first_layout_success_publishes_readiness_receipt(self):
        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'{"mcp_endpoint":"/mcp"}')
            def log_message(self, *_):
                pass

        with tempfile.TemporaryDirectory(prefix="neo-layout-healthy-") as tmp:
            root = Path(tmp)
            target = root / "Neo.app"
            exe = target / "Contents/MacOS/NeoY"
            exe.parent.mkdir(parents=True)
            exe.write_text("candidate")
            exe.chmod(0o755)
            neo = root / ".neo"
            (neo / "state").mkdir(parents=True)
            (neo / "layout-v1").write_text("1\n")
            trigger = root / "trigger"
            trigger.touch()
            server = HTTPServer(("127.0.0.1", 0), Handler)
            thread = Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                env = dict(os.environ, NEO_HOME=str(neo), NEOY_TEST_MODE="1",
                    NEOY_FIRST_LAYOUT_CUTOVER="1", NEOY_DEST=str(target),
                    NEOY_BACKUP=str(root / "previous.app"), NEOY_TRIGGER_FILE=str(trigger),
                    NEOY_UPGRADE_LOG=str(root / "upgrade.log"),
                    NEOY_STARTUP_TIMEOUT="2",
                    NEOY_HEALTH_URL=f"http://127.0.0.1:{server.server_port}/",
                    NEOY_EXPECTED_HASH="", NEOY_REQUIRE_CORE_HEALTH="0")
                result = subprocess.run(["/bin/zsh", str(SCRIPT)], env=env,
                    capture_output=True, text=True, timeout=12)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((neo / "state/layout-app-ready").read_text(), "1\n")
                self.assertEqual((neo / "state/layout-app-ready").stat().st_mode & 0o777, 0o600)
            finally:
                server.shutdown()
                server.server_close()
                thread.join()

if __name__ == "__main__": unittest.main()
