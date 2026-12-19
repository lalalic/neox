#!/usr/bin/env python3
"""App wrapper for Neo's one shared apple-delivery Skill and release engine."""
import json
import os
import subprocess
import sys
from pathlib import Path


def main():
    project = Path(__file__).resolve().parent.parent
    proc = subprocess.run(['neo', 'skill', 'list', '--project', str(project)],capture_output=True,text=True)
    if proc.returncode:
        raise SystemExit('Cannot discover Neo skills: '+proc.stderr.strip())
    try:
        skills = json.loads(proc.stdout)
        skill = next(s for s in skills if s['name'] == 'apple-delivery')
        engine = Path(skill['path']).parent/'apple_delivery.py'
    except (ValueError, KeyError, StopIteration, TypeError) as exc:
        raise SystemExit('Shared apple-delivery Skill is not installed: '+str(exc))
    if not engine.is_file():
        raise SystemExit('Shared apple-delivery engine unavailable: '+str(engine))
    args = sys.argv[1:]
    # The shared installer regenerates Xcode projects, which would discard
    # CocoaPods integration. Build the single RN project and re-integrate Pods
    # *after* XcodeGen, then let the installer use the workspace unchanged.
    if 'install' in args and '--app' not in args and '--dry-run' not in args:
        commands = [
            ['node', 'write-expo-plist.cjs'],
            ['xcodegen', 'generate', '--spec', 'project.yml'],
            ['pod', 'install'],
        ]
        for command in commands:
            subprocess.run(command, cwd=(project / 'mobile' if command[0] == 'node' else project), check=True)
        if '--generator' not in args:
            args += ['--generator', 'none']
        if '--workspace' not in args and '--xcode-project' not in args:
            args += ['--workspace', 'Neox.xcworkspace']
    os.execv(sys.executable,[sys.executable,str(engine),'--project',str(project)]+args)


if __name__=='__main__':
    main()
