"""v0.1.3 Build 1 — NotchBridge for Windows 빌드·manifest 규칙.

- --windows-only·--all: Windows 도구가 없으면 아무것도 빌드하지 않고 69로 멈춘다(dist/ 불변, 작업 폴더 없음).
- 인수 없음의 기존 의미(mac+android)와 사용법 출력 유지.
- manifest: 플랫폼별 서명 상태(macos·windows), 서명 인증서는 지문만(이름·이메일 없음), Windows 실행 확인 여부를 거짓으로 기록.
"""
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

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import write_manifest  # noqa: E402

RELEASE_MAKE = SCRIPTS.parent / "make_app.sh"


class WindowsPipelineTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="win-release-"))
        self.dist = self.tmp / "dist"
        (self.dist / "old").mkdir(parents=True)
        (self.dist / "NotchManager_v0.1.2_B4.zip").write_bytes(b"published-b4")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_release(self, *args):
        env = dict(os.environ, NOTCH_DIST=str(self.dist), NOTCH_EXPECTED_VERSION="9.9.9", NOTCH_EXPECTED_BUILD="7",
                   NOTCH_WINDOWS_TOOLCHAIN_MISSING="1")
        before = set(Path("/tmp").glob("notch-release.*"))
        result = subprocess.run(["zsh", str(RELEASE_MAKE), *args], capture_output=True, text=True, env=env, timeout=60)
        return result, set(Path("/tmp").glob("notch-release.*")) - before

    def snapshot(self):
        return sorted((str(p.relative_to(self.dist)), p.read_bytes()) for p in self.dist.rglob("*") if p.is_file())

    def test_missing_windows_toolchain_stops_before_any_build(self):
        before = self.snapshot()
        for args in ([], ["--windows-only"], ["--windows-personal"], ["--all"], ["--stage-only"]):
            result, created = self.run_release(*args)
            self.assertEqual(result.returncode, 69, result.stderr)
            self.assertIn("WINDOWS_TOOLCHAIN_MISSING", result.stderr)
            self.assertIn("dist/는 바뀌지 않았습니다", result.stderr)
            self.assertIn("--mac-only", result.stderr, "points to the mac-only fallback")
            self.assertEqual(created, set(), "no work directory, no macOS build started")
        self.assertEqual(self.snapshot(), before)

    def test_usage_and_default_mode(self):
        result = subprocess.run(["zsh", str(RELEASE_MAKE), "--bogus"], capture_output=True, text=True, timeout=30)
        self.assertEqual(result.returncode, 64)
        for option in ("--windows-personal", "--android-build", "--mac-only", "--windows-only"):
            self.assertIn(option, result.stderr)
        text = RELEASE_MAKE.read_text()
        self.assertIn("MODE=all", text)
        self.assertIn('if [[ "$MODE" == android || "$ANDROID_BUILD" == true ]]', text,
                      "the APK is rebuilt only on request — otherwise the previous published APK is copied unchanged")
        self.assertIn("--apk-status unchanged", text)
        self.assertIn("--apk-status rebuilt", text)

    def test_windows_is_part_of_the_default_build_and_recorded_unverified(self):
        text = RELEASE_MAKE.read_text()
        self.assertNotIn("NOTCH_WINDOWS_VERIFIED", text, "user decision 2026-11-13: Windows is included by default")
        self.assertNotIn("PUBLISH_BLOCKED", text, "same build is archived to old/, not refused")
        self.assertIn('if [[ "$MODE" == all || "$MODE" == windows ]]; then', text)
        self.assertIn("runtime_verified_on_windows: false", text)
        self.assertLess(text.index('"$ROOT/scripts/publish_versioned.py" "${PUBLISH_ARGS[@]}"'), text.index('verify_release.py" "$DIST/$RELEASE_ID"'))

    def test_personal_installer_is_kept_out_of_git_and_added_to_the_version_folder(self):
        text = RELEASE_MAKE.read_text()
        block = text[text.index('if [[ "$MODE" == personal ]]; then'):text.index("# ── Android Companion")]
        self.assertIn("require_ignored_dist", block, "1회용 등록 비밀 — git 제외 폴더 확인")
        self.assertIn("--add-personal", block)
        self.assertIn("RELEASE_MISSING", block, "needs the version folder first")
        self.assertIn("exit 0", block)
        default = text[text.index("# ── dist/<id>/에 넣기"):]
        self.assertIn("require_ignored_dist", default)
        self.assertIn('--personal "$WORK/windows/personal"', default)


class WindowsManifestTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="win-manifest-"))
        repo = self.root / "repo"
        (repo / "Notch_Management").mkdir(parents=True)
        (repo / "Notch_Management" / "a.swift").write_text("let a = 1\n")
        env = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t", "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}
        for args in (["init", "-q"], ["add", "."], ["commit", "-qm", "init"]):
            subprocess.run(["git", "-C", str(repo), *args], check=True, env=env)
        self.repo = repo
        self.app = self.root / "NotchManager.app"
        (self.app / "Contents/MacOS").mkdir(parents=True)
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleShortVersionString": "0.1.3", "CFBundleVersion": "1"}))
        self.package = self.root / "NotchManager_v0.1.3_B1.zip"
        self.package.write_bytes(b"zip")

    def tearDown(self):
        shutil.rmtree(self.root, ignore_errors=True)

    def test_macos_section_records_signing_and_helper(self):
        data = write_manifest.build_manifest(self.package, self.repo, self.app)
        mac = data["platforms"]["macos"]
        self.assertEqual(mac["signing_status"], "unsigned")
        self.assertIsNone(mac["remote_helper"], "no helper in this bundle")
        helper = self.app / "Contents/MacOS/notchbridge-remote"
        helper.write_bytes(b"helper-binary")
        data = write_manifest.build_manifest(self.package, self.repo, self.app)
        self.assertEqual(data["platforms"]["macos"]["remote_helper"]["sha256"], hashlib.sha256(b"helper-binary").hexdigest())
        self.assertEqual(data["protocols"], {"localsend": "2.2", "remote_signal": 1})
        self.assertNotIn("@", json.dumps(data["platforms"]), "certificate names (e-mail) are not recorded")

    def test_cargo_sources_make_the_tree_dirty(self):
        (self.repo / "NotchBridge_Shared").mkdir()
        (self.repo / "NotchBridge_Shared" / "lib.rs").write_text("fn x() {}\n")
        data = write_manifest.build_manifest(self.package, self.repo, self.app)
        self.assertTrue(data["working_tree_dirty"])
        self.assertRegex(data["source_snapshot_sha256"], r"^[0-9a-f]{64}$")

    def windows_info(self, **overrides):
        pkg = self.root / "NotchBridge_Windows_v0.1.3_B1_x64.zip"
        pkg.write_bytes(b"windows-zip")
        info = {"package_name": pkg.name, "sha256": hashlib.sha256(b"windows-zip").hexdigest(), "signing_status": "unsigned",
                "signing_cert_sha256": None, "target": "x86_64-pc-windows-gnu", "installer": "not_built"}
        info.update(overrides)
        path = self.root / "windows-info.json"
        path.write_text(json.dumps(info))
        return pkg, path

    def installer_info(self, **overrides):
        exe = self.root / "NotchBridge_Windows_v0.1.3_B1.exe"
        exe.write_bytes(b"nsis-installer")
        info = {"package_name": exe.name, "package_kind": "installer", "sha256": hashlib.sha256(b"nsis-installer").hexdigest(),
                "signing_status": "self-signed", "signing_cert_sha256": "A" * 64, "trusted_by_default": False,
                "provisioned": False, "provisioning_schema_version": 1}
        info.update(overrides)
        path = self.root / "windows-info.json"
        path.write_text(json.dumps(info))
        return exe, path

    def test_windows_section_is_honest(self):
        pkg, info = self.windows_info()
        section = write_manifest.windows_section(pkg, info)
        self.assertEqual(section["signing_status"], "unsigned")
        self.assertFalse(section["runtime_verified_on_windows"])
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            write_manifest.windows_section(*self.windows_info(sha256="0" * 64))
        with self.assertRaisesRegex(ValueError, "certificate"):
            write_manifest.windows_section(*self.windows_info(signing_status="signed"))
        with self.assertRaisesRegex(ValueError, "unsigned, self-signed or signed"):
            write_manifest.windows_section(*self.windows_info(signing_status="trusted-publisher"))

    def test_windows_installer_is_checked_against_the_file(self):
        setup = self.root / "NotchBridge_Windows_v0.1.3_B1_x64_Setup.exe"
        setup.write_bytes(b"nsis-setup")
        entry = {"name": setup.name, "sha256": hashlib.sha256(b"nsis-setup").hexdigest(), "signing_status": "unsigned"}
        section = write_manifest.windows_section(*self.windows_info(installer=entry))
        self.assertEqual(section["installer"]["size"], len(b"nsis-setup"))
        self.assertEqual(section["installer"]["signing_status"], "unsigned")
        with self.assertRaisesRegex(ValueError, "installer missing or SHA-256"):
            write_manifest.windows_section(*self.windows_info(installer={**entry, "sha256": "0" * 64}))
        with self.assertRaisesRegex(ValueError, "installer needs its certificate"):
            write_manifest.windows_section(*self.windows_info(installer={**entry, "signing_status": "signed"}))
        with self.assertRaisesRegex(ValueError, "object or not_built"):
            write_manifest.windows_section(*self.windows_info(installer="built"))
        self.assertEqual(write_manifest.windows_section(*self.windows_info())["installer"], "not_built")

    def test_single_installer_self_signed_is_recorded_honestly(self):
        section = write_manifest.windows_section(*self.installer_info())
        self.assertEqual(section["signing_status"], "self-signed")
        self.assertFalse(section["trusted_by_default"])
        self.assertFalse(section["runtime_verified_on_windows"])
        self.assertNotIn("installer", section, "the package itself is the installer")
        with self.assertRaisesRegex(ValueError, "certificate"):
            write_manifest.windows_section(*self.installer_info(signing_cert_sha256=None))
        with self.assertRaisesRegex(ValueError, "trusted by Windows by default"):
            write_manifest.windows_section(*self.installer_info(trusted_by_default=True))
        with self.assertRaisesRegex(ValueError, "provisioned"):
            write_manifest.windows_section(*self.installer_info(provisioned=True))
        with self.assertRaisesRegex(ValueError, "unsigned, self-signed or signed"):
            write_manifest.windows_section(*self.installer_info(signing_status="trusted-publisher"))


if __name__ == "__main__":
    unittest.main()
