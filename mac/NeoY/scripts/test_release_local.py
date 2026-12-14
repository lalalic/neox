"""Dry unit tests for draft-only local release upload; no external calls."""
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('neo_release_local', Path(__file__).with_name('release-local.py'))
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)

class LocalReleaseStageTests(unittest.TestCase):
    def test_keychain_team_requires_single_developer_id_certificate(self):
        valid = '  1) ABC "Developer ID Application: Owner (ABCDE12345)"\n  2) DEF "Apple Development: Owner (ABCDE12345)"'
        with patch.object(release, 'run', return_value=valid):
            self.assertEqual(release.local_developer_id_team(), 'ABCDE12345')
        with patch.object(release, 'run', return_value='0 valid identities found'):
            with self.assertRaisesRegex(ValueError, 'Developer ID'):
                release.local_developer_id_team()

    def test_stage_uploads_matching_unnotarized_draft_only(self):
        with tempfile.TemporaryDirectory(prefix='neo-stage-test-') as tmp:
            dmg = Path(tmp) / 'Neo-2.3.47-macos.dmg'
            dmg.write_bytes(b'local signed dmg test fixture')
            rev = 'a' * 40
            operations = []
            expected_sha = hashlib.sha256(dmg.read_bytes()).hexdigest()

            def invoke(*args, capture=False, cwd=None):
                operations.append(args)
                if args[:2] == ('git', 'rev-parse'):
                    return rev + '\n'
                if args[:2] == ('git', 'status'):
                    return ''
                if args[:2] == ('gh', 'api'):
                    self.assertEqual(args[2], 'repos/lalalic/neox/commits/' + rev)
                    return '{}'
                if args[:3] == ('gh', 'release', 'download'):
                    target = Path(args[args.index('--dir') + 1])
                    shutil.copy(dmg, target / dmg.name)
                    (target / 'SHA256SUMS').write_text(f'{expected_sha}  {dmg.name}\n')
                    (target / 'release.json').write_text(json.dumps({
                        **release.metadata(dmg), 'notarized': False
                    }, indent=2) + '\n')
                if args[:3] == ('gh', 'release', 'view'):
                    return json.dumps({'isDraft': True, 'targetCommitish': rev, 'url': 'https://github.com/lalalic/neox/releases/tag/neo-v2.3.47'})
                return ''

            fake_missing = subprocess.CompletedProcess([], 1, stderr='release not found')
            version = plistlib.dumps({'CFBundleShortVersionString': '2.3.47'})
            with patch.object(release, 'verify') as verify, \
                 patch.object(release, 'run', side_effect=invoke), \
                 patch.object(release.subprocess, 'check_output', return_value=version), \
                 patch.object(release.subprocess, 'run', return_value=fake_missing):
                release.stage(dmg, {'team_id': 'ABCDE12345'}, 'HEAD')
                verify.assert_called_once_with(dmg, 'ABCDE12345')
            self.assertTrue(any(args[:3] == ('gh', 'release', 'create') and '--draft' in args for args in operations))
            self.assertTrue(any(args[:3] == ('gh', 'release', 'upload') for args in operations))
            self.assertFalse(any(args[:3] == ('gh', 'release', 'edit') for args in operations))

    def test_published_release_is_never_overwritten(self):
        with tempfile.TemporaryDirectory(prefix='neo-stage-test-') as tmp:
            dmg = Path(tmp) / 'Neo-2.3.47-macos.dmg'
            dmg.write_bytes(b'fixture')
            calls = []
            def invoke(*args, capture=False, cwd=None):
                calls.append(args)
                if args[:2] == ('git', 'rev-parse'):
                    return 'a' * 40
                return ''
            published = subprocess.CompletedProcess([], 0, stdout=json.dumps({
                'isDraft': False, 'targetCommitish': 'a' * 40
            }))
            with patch.object(release, 'verify'), \
                 patch.object(release, 'run', side_effect=invoke), \
                 patch.object(release.subprocess, 'check_output', return_value=plistlib.dumps({'CFBundleShortVersionString': '2.3.47'})), \
                 patch.object(release.subprocess, 'run', return_value=published):
                with self.assertRaisesRegex(ValueError, 'published'):
                    release.stage(dmg, {'team_id': 'ABCDE12345'}, 'HEAD')
            self.assertFalse(any(args[:3] == ('gh', 'release', 'upload') for args in calls))

if __name__ == '__main__':
    unittest.main()
