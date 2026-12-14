#!/usr/bin/env python3
"""Notarize a locally built, Developer ID signed Neo DMG; optionally publish it.
Uses the repository's existing Apple delivery configuration. No GitHub build
or remote signing is needed. Never publishes an unverified or unstapled DMG.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import uuid

ROOT = Path(__file__).resolve().parents[3]
BUNDLE = "com.neox.neoy"

def run(*args, capture=False, cwd=ROOT):
    return subprocess.run([str(x) for x in args], cwd=cwd, check=True,
                          text=True, stdout=subprocess.PIPE if capture else None).stdout

def digest(file):
    h = hashlib.sha256()
    with file.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()

def identity(file):
    match = re.fullmatch(r"Neo-(\d+\.\d+\.\d+)-macos\.dmg", file.name)
    if not match:
        raise ValueError("Expected Neo-X.Y.Z-macos.dmg")
    return match.group(1)

def metadata(file):
    return dict(product="Neo", version=identity(file), bundleId=BUNDLE,
                platform="macos", architectures=["arm64", "x86_64"],
                file=file.name, sha256=digest(file), notarized=True)

def verify(file, team, notarized=False):
    if notarized:
        run("xcrun", "stapler", "validate", file)
    with tempfile.TemporaryDirectory(prefix="neo-release-verify-") as mount:
        run("hdiutil", "attach", file, "-mountpoint", mount, "-readonly", "-nobrowse", "-quiet")
        try:
            app = Path(mount) / "Neo.app"
            plist = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            if plist["CFBundleIdentifier"] != BUNDLE or plist["CFBundleShortVersionString"] != identity(file):
                raise ValueError("Unexpected app identity/version")
            run("codesign", "--verify", "--deep", "--strict", app)
            info = subprocess.run(["codesign", "-dv", "--verbose=4", str(app)],
                                  check=True, capture_output=True, text=True).stderr
            if "TeamIdentifier=" + team not in info.splitlines() or "Authority=Developer ID Application:" not in info:
                raise ValueError("Unexpected Developer ID signer")
            res = app / "Contents/Resources"
            binaries = [app / "Contents/MacOS/NeoY", res / "NeoHarness/bin/neo"]
            binaries += [res / name for name in ("neoy-core-rust", "neoy-file-server", "neo-cluster-rust")]
            for binary in binaries:
                run("codesign", "--verify", "--strict", binary)
                run("lipo", binary, "-verify_arch", "arm64", "x86_64")
                build = run("xcrun", "vtool", "-arch", "x86_64", "-show-build", binary, capture=True)
                if not re.search(r"^\s*minos 11\.0\s*$", build, re.M):
                    raise ValueError(f"Expected macOS 11.0 Intel compatibility: {binary.name}")
            if notarized:
                run("spctl", "-a", "-t", "exec", "-vv", app)
        finally:
            run("hdiutil", "detach", mount, "-quiet")

def local_developer_id_team():
    """Read the single valid Developer ID Application identity from Keychain.

    The iOS apple-delivery.json intentionally has no macOS Team ID; do not
    guess a team from unrelated app IDs or require private secrets in Git.
    """
    identities = run("security", "find-identity", "-v", "-p", "codesigning", capture=True)
    matches = re.findall(r'"Developer ID Application: [^"\n]+ \(([A-Z0-9]{10})\)"', identities)
    if len(matches) != 1:
        raise ValueError("Expected exactly one valid local Developer ID Application identity")
    return matches[0]

def apple_auth(config):
    key = Path(os.environ.get("ASC_PRIVATE_KEYS_DIR", "~/.private_keys")).expanduser() / ("AuthKey_" + config["key_id"] + ".p8")
    if not key.is_file() or key.is_symlink() or key.stat().st_mode & 0o077 or key.stat().st_uid != os.getuid():
        raise ValueError("Configured local Apple delivery credential missing or not private")
    return ["--key", str(key), "--key-id", config["key_id"], "--issuer", config["issuer_id"]]

def notarize(file, config):
    verify(file, config["team_id"])
    receipt = file.parent / (file.name + ".notary.json")
    sha = digest(file)
    auth = apple_auth(config)
    if receipt.exists():
        record = json.loads(receipt.read_text())
        if record["sha256"] != sha:
            raise ValueError("Notarization receipt is for a different DMG")
        submission = str(uuid.UUID(record["id"]))
    else:
        record = json.loads(run("xcrun", "notarytool", "submit", file, *auth, "--output-format", "json", capture=True))
        submission = str(uuid.UUID(record["id"]))
        receipt.write_text(json.dumps(dict(id=submission, sha256=sha)) + "\n")
    result = json.loads(run("xcrun", "notarytool", "wait", submission, *auth, "--timeout", "5m", "--output-format", "json", capture=True))
    if result.get("status") != "Accepted":
        raise ValueError("Apple notarization is not Accepted; inspect submission " + submission)
    run("xcrun", "stapler", "staple", file)
    verify(file, config["team_id"], notarized=True)

def stage(file, config, revision):
    """Upload a locally compiled Developer ID signed DMG to a private draft.

    The GitHub Action owns notarization, stapling, final digests and publishing.
    A staged, unnotarized artifact is NEVER exposed as a published release.
    """
    verify(file, config["team_id"])
    rev = run("git", "rev-parse", revision + "^{commit}", capture=True).strip()
    version = identity(file)
    plist = subprocess.check_output(["git", "show", rev + ":mac/NeoY/Resources/Info.plist"], cwd=ROOT)
    if plistlib.loads(plist)["CFBundleShortVersionString"] != version:
        raise ValueError("Release revision version mismatch")
    if run("git", "status", "--porcelain", capture=True).strip():
        raise ValueError("Release repository is dirty")
    # Require the source revision to already exist on GitHub before creating a
    # release tag pointing to it. Never fabricate a tag from unpushed work.
    run("gh", "api", "repos/lalalic/neox/commits/" + rev, capture=True)
    tag = "neo-v" + version
    meta = metadata(file)
    meta["notarized"] = False
    with tempfile.TemporaryDirectory(prefix="neo-release-stage-") as tmpdir:
        tmp = Path(tmpdir)
        sums = tmp / "SHA256SUMS"
        manifest = tmp / "release.json"
        sums.write_text(f'{meta["sha256"]}  {file.name}\n')
        manifest.write_text(json.dumps(meta, indent=2) + "\n")
        check = subprocess.run(["gh", "release", "view", tag,
                                "--json", "isDraft,targetCommitish"],
                               cwd=ROOT, capture_output=True, text=True)
        if check.returncode:
            if "release not found" not in check.stderr.lower():
                raise RuntimeError("Cannot inspect GitHub release")
            run("gh", "release", "create", tag, "--draft", "--target", rev,
                "--title", "Neo " + version,
                "--notes", "Locally compiled and Developer ID signed; awaiting Apple notarization.")
        else:
            draft = json.loads(check.stdout)
            if not draft["isDraft"] or draft["targetCommitish"] != rev:
                raise ValueError("Existing release is published or has a different target")
        run("gh", "release", "upload", tag, file, sums, manifest, "--clobber")
        readback = tmp / "download"
        readback.mkdir()
        run("gh", "release", "download", tag, "--dir", readback,
            "--pattern", file.name, "--pattern", "SHA256SUMS",
            "--pattern", "release.json")
        if (digest(readback / file.name) != meta["sha256"] or
                (readback / "SHA256SUMS").read_bytes() != sums.read_bytes() or
                (readback / "release.json").read_bytes() != manifest.read_bytes()):
            raise ValueError("Draft upload differs from locally signed artifact")
        state = json.loads(run("gh", "release", "view", tag,
                               "--json", "isDraft,targetCommitish,url", capture=True))
        if not state["isDraft"] or state["targetCommitish"] != rev:
            raise ValueError("Draft source changed or became public before notarization")
        print("Staged signed DMG:", state["url"])
        print("Notarize/publish with: gh workflow run neo-macos-notarize-local.yml -f tag=" + tag)

def publish(file, config, revision):
    verify(file, config["team_id"], notarized=True)
    rev = run("git", "rev-parse", revision + "^{commit}", capture=True).strip()
    version = identity(file)
    plist = subprocess.check_output(["git", "show", rev + ":mac/NeoY/Resources/Info.plist"], cwd=ROOT)
    if plistlib.loads(plist)["CFBundleShortVersionString"] != version:
        raise ValueError("Release revision version mismatch")
    if run("git", "status", "--porcelain", capture=True).strip():
        raise ValueError("Release repository is dirty")
    tag = "neo-v" + version
    meta = metadata(file)
    with tempfile.TemporaryDirectory(prefix="neo-release-upload-") as tmp:
        tmp = Path(tmp)
        sums = tmp / "SHA256SUMS"
        manifest = tmp / "release.json"
        sums.write_text(f'{meta["sha256"]}  {file.name}\n')
        manifest.write_text(json.dumps(meta, indent=2) + "\n")
        check = subprocess.run(["gh", "release", "view", tag, "--json", "isDraft,targetCommitish"], cwd=ROOT, capture_output=True, text=True)
        if check.returncode:
            # Only a positively identified absence permits a new draft.
            if "release not found" not in check.stderr.lower():
                raise RuntimeError("Cannot inspect GitHub release")
            run("gh", "release", "create", tag, "--draft", "--target", rev, "--title", "Neo " + version, "--notes", "Locally built, signed and Apple notarized.")
        else:
            draft = json.loads(check.stdout)
            if not draft["isDraft"] or draft["targetCommitish"] != rev:
                raise ValueError("Existing release is published or has a different target")
        run("gh", "release", "upload", tag, file, sums, manifest, "--clobber")
        readback = tmp / "download"
        readback.mkdir()
        run("gh", "release", "download", tag, "--dir", readback, "--pattern", file.name, "--pattern", "SHA256SUMS", "--pattern", "release.json")
        if digest(readback / file.name) != meta["sha256"] or (readback / "SHA256SUMS").read_bytes() != sums.read_bytes() or (readback / "release.json").read_bytes() != manifest.read_bytes():
            raise ValueError("Uploaded artifact differs; draft retained")
        run("xcrun", "stapler", "validate", readback / file.name)
        run("gh", "release", "edit", tag, "--draft=false", "--title", "Neo " + version,
            "--notes", "Locally compiled macOS 11+ Universal Neo.app. Developer ID signed and Apple notarized locally. Download SHA256SUMS and verify the DMG.")
        state = json.loads(run("gh", "release", "view", tag, "--json", "isDraft,url", capture=True))
        if state["isDraft"]:
            raise ValueError("Release is still a draft")
        print("Published:", state["url"])

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=["verify", "notarize", "stage", "publish"])
    parser.add_argument("--dmg", type=Path, required=True)
    parser.add_argument("--revision", default="HEAD", help="Exact release source commit for publication")
    args = parser.parse_args()
    file = args.dmg.resolve(strict=True)
    config = json.loads((ROOT / "apple-delivery.json").read_text())
    config["team_id"] = local_developer_id_team()
    if args.operation == "verify":
        verify(file, config["team_id"], notarized=True)
    elif args.operation == "notarize":
        notarize(file, config)
    elif args.operation == "stage":
        stage(file, config, args.revision)
    else:
        publish(file, config, args.revision)

if __name__ == "__main__":
    main()
