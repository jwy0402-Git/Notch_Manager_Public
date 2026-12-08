#!/usr/bin/env python3
"""Release pipeline failure-injection tests.

Run: python3 -m unittest discover -s Notch_Management/scripts/tests -v
Every test works on a temporary dist/ with mock packages — the real dist/ is never touched.
"""
import errno
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import publish_release  # noqa: E402
import write_manifest  # noqa: E402


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def snapshot(dist):
    """Relative path → SHA-256 of every file under dist (directories included as markers)."""
    dist = Path(dist)
    if not dist.exists():
        return {}
    state = {}
    for path in sorted(dist.rglob("*")):
        key = str(path.relative_to(dist))
        state[key] = sha(path) if path.is_file() else "<dir>"
    return state


class Sandbox:
    def __init__(self):
        self.root = Path(tempfile.mkdtemp(prefix="release-test-"))
        self.dist = self.root / "dist"
        self.stage = self.root / "stage"
        self.stage.mkdir()

    def package(self, version="0.1.0", build=1, payload=b"app"):
        """Stage a mock package and its manifest the way make_app.sh does."""
        identity = f"v{version}_B{build}"
        folder = self.stage / identity
        folder.mkdir(exist_ok=True)
        package = folder / f"NotchManager_{identity}.zip"
        package.write_bytes(payload + identity.encode())
        manifest = folder / "release.json"
        manifest.write_text(json.dumps({
            "schema_version": 1, "application": "NotchManager", "version": version, "build": build,
            "release_identity": identity, "package_name": package.name,
            "sha256": sha(package), "package_size": package.stat().st_size,
        }))
        return package, manifest

    def publish(self, version="0.1.0", build=1, payload=b"app"):
        package, manifest = self.package(version, build, payload)
        publish_release.publish(package, manifest, self.dist)
        return package

    def cleanup(self):
        shutil.rmtree(self.root, ignore_errors=True)


class PublishTests(unittest.TestCase):
    def setUp(self):
        self.box = Sandbox()

    def tearDown(self):
        self.box.cleanup()

    def assertUnchanged(self, before):
        self.assertEqual(snapshot(self.box.dist), before)
        self.assertFalse((self.box.dist / publish_release.JOURNAL).exists())

    # 1. Empty Dist / 3. New Publish
    def test_first_publish_into_empty_dist(self):
        package = self.box.publish()
        current = self.box.dist / package.name
        self.assertEqual(sha(current), sha(package))
        manifest = json.loads((self.box.dist / "release.json").read_text())
        self.assertEqual(manifest["sha256"], sha(current))
        self.assertEqual(manifest["release_identity"], "v0.1.0_B1")
        self.assertTrue((self.box.dist / "old").is_dir())
        self.assertFalse((self.box.dist / publish_release.JOURNAL).exists())

    # 2. Existing Latest Package → archived with its manifest
    def test_previous_package_and_manifest_are_archived(self):
        first = self.box.publish("0.1.0", 1)
        first_manifest = (self.box.dist / "release.json").read_text()
        second = self.box.publish("0.1.0", 2)
        old = self.box.dist / "old"
        self.assertEqual(sha(old / first.name), sha(first))
        self.assertEqual((old / "NotchManager_v0.1.0_B1.release.json").read_text(), first_manifest)
        self.assertTrue((self.box.dist / second.name).exists())
        self.assertFalse((self.box.dist / first.name).exists())
        self.assertEqual(json.loads((self.box.dist / "release.json").read_text())["build"], 2)

    # 4. Duplicate Identity (identical content)
    def test_duplicate_identity_is_rejected(self):
        self.box.publish()
        before = snapshot(self.box.dist)
        package, manifest = self.box.package()
        with self.assertRaisesRegex(FileExistsError, "identical package"):
            publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    # 5. Same Name Different Hash
    def test_same_identity_with_different_content_is_rejected(self):
        self.box.publish(payload=b"first")
        before = snapshot(self.box.dist)
        package, manifest = self.box.package(payload=b"rebuilt")
        with self.assertRaisesRegex(FileExistsError, "different content"):
            publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    # v0.1.2_B3 동일 빌드 수리 후보 — 같은 Version·Build로 다시 빌드한 패키지는 게시본을 대체하지 못한다.
    def test_same_build_repair_candidate_cannot_replace_published_release(self):
        published = self.box.publish("0.1.2", 3, payload=b"published-b3")
        published_sha = sha(published)
        before = snapshot(self.box.dist)
        candidate, manifest = self.box.package("0.1.2", 3, payload=b"repair-candidate")
        self.assertNotEqual(sha(candidate), published_sha)
        with self.assertRaisesRegex(FileExistsError, "different content under the same identity"):
            publish_release.publish(candidate, manifest, self.box.dist)
        self.assertUnchanged(before)
        self.assertEqual(sha(self.box.dist / published.name), published_sha)
        self.assertFalse((self.box.dist / "old" / published.name).exists())

    def test_identity_already_archived_is_rejected(self):
        self.box.publish("0.1.0", 1)
        self.box.publish("0.1.0", 2)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 1)
        with self.assertRaises(FileExistsError):
            publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    # 6. Archive Name Collision
    def test_archive_collision_is_rejected(self):
        first = self.box.publish("0.1.0", 1)
        (self.box.dist / "old" / first.name).write_bytes(b"stale archive")
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        with self.assertRaisesRegex(FileExistsError, "archive collision"):
            publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    # 7. Package Generation Failure (package missing)
    def test_missing_package_does_not_touch_dist(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        package.unlink()
        with self.assertRaises(FileNotFoundError):
            publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    # 8. Invalid Bundle Version (manifest level)
    def test_invalid_version_or_build_is_rejected(self):
        for version, build in [("1.0", 1), ("0.1.0", 0), ("0.1.0", "1")]:
            package, manifest = self.box.package()
            data = json.loads(manifest.read_text())
            data["version"], data["build"] = version, build
            data["release_identity"] = f"v{version}_B{build}"
            manifest.write_text(json.dumps(data))
            with self.assertRaises(ValueError, msg=f"{version}/{build}"):
                publish_release.publish(package, manifest, self.box.dist)
        self.assertEqual(snapshot(self.box.dist), {})

    # 9. Manifest Generation Failure (malformed / inconsistent manifest)
    def test_malformed_manifest_is_rejected(self):
        package, manifest = self.box.package()
        manifest.write_text("{not json")
        with self.assertRaises(json.JSONDecodeError):
            publish_release.publish(package, manifest, self.box.dist)
        data = {"version": "0.1.0", "build": 1, "release_identity": "v0.1.0_B2",
                "package_name": package.name, "sha256": sha(package)}
        manifest.write_text(json.dumps(data))
        with self.assertRaisesRegex(ValueError, "identity"):
            publish_release.publish(package, manifest, self.box.dist)
        self.assertEqual(snapshot(self.box.dist), {})

    # 10. SHA-256 Mismatch
    def test_sha_mismatch_is_rejected(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        package.write_bytes(b"tampered after manifest")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    # 11. Publish Failure (copy fails mid-way)
    def test_copy_failure_rolls_back(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        with mock.patch.object(publish_release.shutil, "copyfile", side_effect=OSError("copy failed")):
            with self.assertRaises(OSError):
                publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    # 12. Post-publish Verification Failure
    def test_post_publish_hash_failure_restores_previous_release(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        real = publish_release.digest
        published = self.box.dist / package.name

        def corrupt_final_check(path):
            return "0" * 64 if Path(path) == published else real(path)

        with mock.patch.object(publish_release, "digest", side_effect=corrupt_final_check):
            with self.assertRaisesRegex(ValueError, "published package hash mismatch"):
                publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    def test_manifest_swap_failure_restores_previous_manifest(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        real_rename = os.rename

        def fail_manifest_swap(src, dst):
            if Path(src).name == "release.json.incoming":
                raise OSError("manifest replace failed")
            return real_rename(src, dst)

        with mock.patch.object(publish_release.os, "rename", side_effect=fail_manifest_swap):
            with self.assertRaisesRegex(OSError, "manifest replace failed"):
                publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    # 13. Permission Failure
    def test_permission_failure_while_archiving_rolls_back(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        real_rename = os.rename

        def deny_archive(src, dst):
            if Path(dst).parent.name == "old":
                raise PermissionError(errno.EACCES, "permission denied")
            return real_rename(src, dst)

        with mock.patch.object(publish_release.os, "rename", side_effect=deny_archive):
            with self.assertRaises(PermissionError):
                publish_release.publish(package, manifest, self.box.dist)
        self.assertUnchanged(before)

    def test_read_only_dist_fails_without_partial_state(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        self.box.dist.chmod(0o555)
        try:
            with self.assertRaises(PermissionError):
                publish_release.publish(package, manifest, self.box.dist)
        finally:
            self.box.dist.chmod(0o755)
        self.assertUnchanged(before)

    # 14. Interrupted Publish Recovery (process killed, no in-process rollback)
    def test_interrupted_publication_requires_recovery_then_restores(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        real_rename = os.rename

        def killed_after_archive(src, dst):
            real_rename(src, dst)
            if Path(dst).parent.name == "old":
                raise SystemExit("killed")

        with mock.patch.object(publish_release, "rollback"), \
             mock.patch.object(publish_release.os, "rename", side_effect=killed_after_archive):
            with self.assertRaises(SystemExit):
                publish_release.publish(package, manifest, self.box.dist)
        # 부분 상태: 이전 패키지는 old/로 옮겨졌고 현재 패키지가 없다 — 저널이 남아 있어야 한다
        self.assertTrue((self.box.dist / publish_release.JOURNAL).exists())
        self.assertFalse(list(self.box.dist.glob("NotchManager_v*.zip")))
        with self.assertRaisesRegex(FileExistsError, "--recover"):
            publish_release.publish(package, manifest, self.box.dist)
        self.assertTrue(publish_release.recover(self.box.dist))
        self.assertUnchanged(before)
        publish_release.publish(package, manifest, self.box.dist)
        self.assertTrue((self.box.dist / package.name).exists())

    def test_recover_without_journal_is_noop(self):
        self.box.publish()
        before = snapshot(self.box.dist)
        self.assertFalse(publish_release.recover(self.box.dist))
        self.assertUnchanged(before)

    # 15. Repeat Execution
    def test_repeated_releases_accumulate_archives(self):
        for build in (1, 2, 3):
            self.box.publish("0.1.0", build)
        self.box.publish("0.1.1", 1)
        old = sorted(p.name for p in (self.box.dist / "old").glob("*.zip"))
        self.assertEqual(old, ["NotchManager_v0.1.0_B1.zip", "NotchManager_v0.1.0_B2.zip",
                               "NotchManager_v0.1.0_B3.zip"])
        self.assertEqual(len(list((self.box.dist / "old").glob("*.release.json"))), 3)
        self.assertTrue((self.box.dist / "NotchManager_v0.1.1_B1.zip").exists())

    # 16. Existing old/ Preservation
    def test_unrelated_archives_survive_success_and_failure(self):
        old = self.box.dist / "old"
        old.mkdir(parents=True)
        (old / "NotchManager_v0.0.9_B7.zip").write_bytes(b"legacy")
        (old / "notes.txt").write_text("keep me")
        self.box.publish("0.1.0", 1)
        package, manifest = self.box.package("0.1.0", 2)
        with mock.patch.object(publish_release.shutil, "copyfile", side_effect=OSError("boom")):
            with self.assertRaises(OSError):
                publish_release.publish(package, manifest, self.box.dist)
        self.assertEqual((old / "NotchManager_v0.0.9_B7.zip").read_bytes(), b"legacy")
        self.assertEqual((old / "notes.txt").read_text(), "keep me")

    # 17. Disk Space Failure
    def test_disk_full_rolls_back(self):
        self.box.publish("0.1.0", 1)
        before = snapshot(self.box.dist)
        package, manifest = self.box.package("0.1.0", 2)
        enospc = OSError(errno.ENOSPC, "No space left on device")
        with mock.patch.object(publish_release.shutil, "copyfile", side_effect=enospc):
            with self.assertRaises(OSError) as raised:
                publish_release.publish(package, manifest, self.box.dist)
        self.assertEqual(raised.exception.errno, errno.ENOSPC)
        self.assertUnchanged(before)


class ManifestTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="manifest-test-"))
        repo = self.root / "repo"
        (repo / "Notch_Management").mkdir(parents=True)
        (repo / "Notch_Management" / "a.swift").write_text("let a = 1\n")
        env = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
               "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}
        for args in (["init", "-q"], ["add", "."], ["commit", "-qm", "init"]):
            subprocess.run(["git", "-C", str(repo), *args], check=True, env=env)
        self.repo = repo

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def make_app(self, version="0.1.0", build="1"):
        app = self.root / "NotchManager.app"
        (app / "Contents").mkdir(parents=True, exist_ok=True)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps(
            {"CFBundleShortVersionString": version, "CFBundleVersion": build}))
        return app

    def make_package(self, name="NotchManager_v0.1.0_B1.zip"):
        package = self.root / name
        package.write_bytes(b"zip")
        return package

    def test_identity_comes_from_bundle(self):
        data = write_manifest.build_manifest(self.make_package(), self.repo, self.make_app())
        self.assertEqual((data["version"], data["build"], data["release_identity"]), ("0.1.0", 1, "v0.1.0_B1"))
        self.assertFalse(data["working_tree_dirty"])
        self.assertIsNone(data["source_snapshot_sha256"])

    def test_unsigned_bundle_is_not_reported_as_signed(self):
        data = write_manifest.build_manifest(self.make_package(), self.repo, self.make_app())
        self.assertEqual(data["signing_status"], "unsigned")

    def test_invalid_versions_are_rejected(self):
        for version, build in [("1.0", "1"), ("0.1.0", "1a"), ("0.1.0", "0")]:
            with self.assertRaises(ValueError, msg=f"{version}/{build}"):
                write_manifest.build_manifest(self.make_package(), self.repo, self.make_app(version, build))

    def test_package_name_must_match_bundle_identity(self):
        with self.assertRaisesRegex(ValueError, "package name"):
            write_manifest.build_manifest(self.make_package("NotchManager_v0.1.0_B2.zip"),
                                          self.repo, self.make_app())

    def test_dirty_source_is_traceable(self):
        clean = write_manifest.build_manifest(self.make_package(), self.repo, self.make_app())
        (self.repo / "Notch_Management" / "new.swift").write_text("let b = 2\n")
        dirty = write_manifest.build_manifest(self.make_package(), self.repo, self.make_app())
        self.assertTrue(dirty["working_tree_dirty"])
        self.assertRegex(dirty["source_snapshot_sha256"], r"^[0-9a-f]{64}$")
        (self.repo / "Notch_Management" / "new.swift").write_text("let b = 3\n")
        changed = write_manifest.build_manifest(self.make_package(), self.repo, self.make_app())
        self.assertNotEqual(dirty["source_snapshot_sha256"], changed["source_snapshot_sha256"])
        self.assertEqual(clean["git_commit"], dirty["git_commit"])


if __name__ == "__main__":
    unittest.main()
