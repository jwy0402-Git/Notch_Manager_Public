"""릴리스 작업 폴더(.release-work) — 데스크톱에 버전별 폴더를 만들지 않고 한곳에 두며, 게시가 끝나면 지운다.

- path: `<root>/<v버전_B빌드>/<종류>`를 만든다(종류 이름 검사, 시각 접미사 선택).
- keep-candidate: staging 폴더의 패키지·manifest·Windows 산출물만 `candidate-N`으로 복사하고 최근 N개만 남긴다.
- prune --published: 게시한 빌드와 그 이전 빌드 폴더만 지운다. 이후 빌드·모르는 이름·심볼릭 링크·root 밖은 건드리지 않는다.
- make_app.sh는 게시·검증이 모두 성공한 뒤에만 prune을 부른다.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import release_workspace as rw  # noqa: E402


class ReleaseWorkspaceTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="release-work-"))
        self.root = self.tmp / ".release-work"

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_identity_order(self):
        self.assertLess(rw.identity_key("v0.1.2_B4"), rw.identity_key("v0.1.3_B1"))
        self.assertLess(rw.identity_key("v0.1.3_B1"), rw.identity_key("v0.1.3_B2"))
        self.assertLess(rw.identity_key("v0.1.9_B9"), rw.identity_key("v0.1.10_B1"))
        for bad in ("0.1.3_B1", "v0.1_B1", "v0.1.3", "v0.1.3_B", "notes", "v0.1.3_B1x"):
            self.assertIsNone(rw.identity_key(bad), bad)

    def test_path_creates_inside_root_and_rejects_bad_names(self):
        p = rw.work_path(self.root, "v0.1.3_B1", "start", stamp=False)
        self.assertEqual(p, self.root / "v0.1.3_B1" / "start")
        self.assertTrue(p.is_dir())
        stamped = rw.work_path(self.root, "v0.1.3_B1", "preinstall", stamp=True)
        self.assertRegex(stamped.name, r"^preinstall_\d{8}_\d{6}$")
        for kind in ("../x", "a/b", "", ".hidden", "Start"):
            with self.assertRaises(ValueError):
                rw.work_path(self.root, "v0.1.3_B1", kind, stamp=False)
        with self.assertRaises(ValueError):
            rw.work_path(self.root, "../v0.1.3_B1", "start", stamp=False)

    def make_staging(self):
        staging = self.tmp / "notch-release.X"
        (staging / "windows" / "cargo-target").mkdir(parents=True)
        (staging / "NotchManager.app").mkdir()
        (staging / "NotchManager_v0.1.3_B1.zip").write_bytes(b"mac-zip")
        (staging / "release.json").write_text("{}")
        (staging / "windows" / "NotchBridge_Windows_v0.1.3_B1.exe").write_bytes(b"setup")
        (staging / "windows" / "personal").mkdir()
        (staging / "windows" / "personal" / "NotchBridge_Windows_v0.1.3_B1.exe").write_bytes(b"has-one-time-secret")
        (staging / "windows" / "windows-info.json").write_text("{}")
        (staging / "windows" / "cargo-target" / "big.rlib").write_bytes(b"x" * 10)
        return staging

    def test_keep_candidate_copies_packages_only_and_keeps_latest(self):
        staging = self.make_staging()
        first = rw.keep_candidate(self.root, "v0.1.3_B1", staging, keep=2)
        self.assertEqual(first.name, "candidate-1")
        names = sorted(p.relative_to(first).as_posix() for p in first.rglob("*") if p.is_file())
        self.assertEqual(names, ["NotchManager_v0.1.3_B1.zip", "release.json",
                                 "windows/NotchBridge_Windows_v0.1.3_B1.exe", "windows/windows-info.json"],
                         "personal (provisioned) installer is never copied")
        self.assertTrue(staging.exists(), "staging is not moved")
        rw.keep_candidate(self.root, "v0.1.3_B1", staging, keep=2)
        third = rw.keep_candidate(self.root, "v0.1.3_B1", staging, keep=2)
        self.assertEqual(third.name, "candidate-3")
        self.assertEqual(sorted(p.name for p in (self.root / "v0.1.3_B1").iterdir()), ["candidate-2", "candidate-3"])
        with self.assertRaises(ValueError):
            rw.keep_candidate(self.root, "v0.1.3_B1", self.tmp / "missing", keep=2)

    def test_keep_candidate_keeps_release_named_and_legacy_apk(self):
        """v0.1.3_B3부터 APK 이름은 NotchBridge_Android_v<버전>_B<빌드>.apk — 후보에서 빠지면 안 된다(예전 이름도 그대로)."""
        staging = self.make_staging()
        (staging / "android").mkdir()
        (staging / "android" / "NotchBridge_Android_v0.1.3_B3.apk").write_bytes(b"apk")
        (staging / "android" / "apk-info.json").write_text("{}")
        (staging / "android" / "NotchBridge_Android_dev_0.1.3_vc4.apk").write_bytes(b"dev")
        names = sorted(p.relative_to(c).as_posix() for c in [rw.keep_candidate(self.root, "v0.1.3_B3", staging, keep=2)]
                       for p in c.rglob("*") if p.is_file())
        self.assertIn("android/NotchBridge_Android_v0.1.3_B3.apk", names)
        self.assertIn("android/apk-info.json", names)
        self.assertNotIn("android/NotchBridge_Android_dev_0.1.3_vc4.apk", names, "development build is not a release candidate")
        (staging / "android" / "NotchBridge_v0.1.2_B3.apk").write_bytes(b"legacy")
        legacy = rw.keep_candidate(self.root, "v0.1.3_B3", staging, keep=2)
        self.assertTrue((legacy / "android" / "NotchBridge_v0.1.2_B3.apk").is_file())

    def test_prune_removes_published_and_older_only(self):
        for ident in ("v0.1.2_B3", "v0.1.2_B4", "v0.1.3_B1", "v0.1.3_B2"):
            rw.work_path(self.root, ident, "start", stamp=False)
        rw.work_path(self.root, "v0.1.2_B4", "preinstall_20261101_000000", stamp=False)
        pre = rw.work_path(self.root, "v0.1.3_B1", "preinstall_20261113_095508", stamp=False)
        (pre / "archive.sqlite").write_bytes(b"db")
        (self.root / "notes").mkdir()
        outside = self.tmp / "outside"
        outside.mkdir()
        (outside / "keep.txt").write_text("x")
        os.symlink(outside, self.root / "v0.1.1_B1")
        removed = rw.prune(self.root, "v0.1.3_B1", dry_run=True)
        self.assertEqual(sorted(p.name for p in removed), ["start", "v0.1.2_B3", "v0.1.2_B4"], "published build: only non-preinstall folders")
        self.assertTrue((self.root / "v0.1.2_B3").exists(), "dry run deletes nothing")
        rw.prune(self.root, "v0.1.3_B1")
        self.assertEqual(sorted(p.name for p in self.root.iterdir()), ["notes", "v0.1.1_B1", "v0.1.3_B1", "v0.1.3_B2"])
        self.assertEqual([p.name for p in (self.root / "v0.1.3_B1").iterdir()], ["preinstall_20261113_095508"],
                         "the installed app's pre-install DB backup survives the post-publish prune")
        self.assertTrue((pre / "archive.sqlite").exists())
        self.assertTrue((outside / "keep.txt").exists(), "symlink target untouched")
        with self.assertRaises(ValueError):
            rw.prune(self.root, "latest")
        self.assertEqual(rw.prune(self.tmp / "absent", "v0.1.3_B1"), [], "no root, nothing to do")

    def test_cli_and_pipeline_hook(self):
        env = dict(os.environ, NOTCH_RELEASE_WORK=str(self.root))
        out = subprocess.run([sys.executable, str(SCRIPTS / "release_workspace.py"), "path", "v0.1.3_B1", "wip"],
                             capture_output=True, text=True, env=env, check=True).stdout.strip()
        self.assertEqual(Path(out), self.root / "v0.1.3_B1" / "wip")
        listing = subprocess.run([sys.executable, str(SCRIPTS / "release_workspace.py"), "list"],
                                 capture_output=True, text=True, env=env, check=True).stdout
        self.assertIn("v0.1.3_B1", listing)
        make_app = (SCRIPTS.parent / "make_app.sh").read_text()
        hook = 'release_workspace.py" prune --published "$RELEASE_ID"'
        self.assertIn(hook, make_app)
        self.assertLess(make_app.index('verify_release.py" "$DIST/$RELEASE_ID"'), make_app.index(hook),
                        "prune only after publish and verification succeeded")
        ignore = (SCRIPTS.parents[1] / ".gitignore").read_text()
        self.assertIn("/.release-work/", ignore)


if __name__ == "__main__":
    unittest.main()
