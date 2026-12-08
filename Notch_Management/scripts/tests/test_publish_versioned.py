"""버전별 결과물(dist/<id>/플랫폼별 폴더) · 이전 것 old/ 자동 이동 · 개인용 사전 설정 도구 (2026-11-13 사용자 결정).

- dist/<id>/NotchManager_macOS · Android_NotchBridge · Windows_NotchBridge(+personal/), release_manifest.json, checksums.sha256.
- 원자적: 임시 폴더 → checksums 확인 → rename. 같은 식별자는 기존 폴더를 old/<id>_<시각>으로 옮긴 뒤 새로 만든다(삭제·덮어쓰기 없음).
- 확정 뒤 다른 버전 폴더·예전 releases/ 게시본·루트의 예전 게시 파일을 old/로 옮긴다.
- Android는 다시 빌드했는지 사실대로 기록. 이전 APK는 최신 버전 폴더 → 루트 순서로 찾고 releases/ 재빌드본은 쓰지 않는다.
- personal/(1회용 등록 비밀)은 checksums·manifest 해시에 넣지 않고 0700/0600으로 둔다.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tempfile
import time
import unittest
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPTS))
import publish_versioned as pv  # noqa: E402
import verify_release  # noqa: E402
import windows_provisioning as wp  # noqa: E402

ID = "v0.1.3_B1"


def sha(b):
    return hashlib.sha256(b).hexdigest()


class VersionedLayoutTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="pv-"))
        self.dist = self.tmp / "dist"
        (self.dist / "old").mkdir(parents=True)
        (self.dist / "old" / "NotchManager_v0.1.2_B3.zip").write_bytes(b"b3")
        (self.dist / "NotchManager_v0.1.2_B4.zip").write_bytes(b"b4")
        (self.dist / "NotchBridge_v0.1.2_B3.apk").write_bytes(b"apk-b3-original")
        (self.dist / "release.json").write_text(json.dumps({"release_identity": "v0.1.2_B4"}))
        (self.dist / "reports").mkdir()
        (self.dist / "reports" / "checksums.sha256").write_text("x")
        rel = self.dist / "releases" / ID / "sub"
        rel.mkdir(parents=True)
        (self.dist / "releases" / ID / "NotchBridge_v0.1.2_B3.apk").write_bytes(b"apk-rebuilt")
        self.stage = self.tmp / "stage"
        self.stage.mkdir()
        self.zip = self.stage / f"NotchManager_{ID}.zip"
        self.zip.write_bytes(b"mac-zip")
        self.manifest = self.stage / "release.json"
        self.manifest.write_text(json.dumps({"release_identity": ID, "package_name": self.zip.name, "sha256": sha(b"mac-zip")}))
        self.exe = self.stage / f"NotchBridge_Windows_{ID}.exe"
        self.exe.write_bytes(b"installer")
        self.info = self.stage / "windows-info.json"
        self.info.write_text(json.dumps({"package_name": self.exe.name, "sha256": sha(b"installer"), "signing_status": "unsigned",
                                         "provisioned": False}))
        self.personal = self.stage / "personal"
        self.personal.mkdir()
        (self.personal / self.exe.name).write_bytes(b"installer-with-one-time-secret")
        (self.personal / "personal-info.json").write_text(json.dumps({"enrollment_id": "ab" * 16, "expires_at": 9, "target_alias": "Mac"}))

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_layout_archive_and_honest_android(self):
        apk = pv.find_previous_apk(self.dist)
        self.assertEqual(apk, self.dist / "NotchBridge_v0.1.2_B3.apk", "root original, never the releases/ rebuild")
        target, moves = pv.publish(self.dist, ID, self.zip, self.manifest, apk=apk, apk_status="unchanged",
                                   windows=(self.exe, self.info), personal=self.personal)
        self.assertEqual(target, self.dist / ID)
        files = sorted(p.relative_to(target).as_posix() for p in target.rglob("*") if p.is_file())
        self.assertIn(f"NotchManager_macOS/{self.zip.name}", files)
        self.assertIn("Android_NotchBridge/NotchBridge_v0.1.2_B3.apk", files)
        self.assertIn(f"Windows_NotchBridge/{self.exe.name}", files)
        self.assertIn(f"Windows_NotchBridge/personal/{self.exe.name}", files)
        self.assertEqual((target / "Android_NotchBridge" / "NotchBridge_v0.1.2_B3.apk").read_bytes(), b"apk-b3-original")
        sums = (target / "checksums.sha256").read_text()
        self.assertNotIn("personal", sums, "personal installer is not part of the release checksums")
        personal_dir = target / "Windows_NotchBridge" / "personal"
        self.assertEqual(stat.S_IMODE(personal_dir.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((personal_dir / self.exe.name).stat().st_mode), 0o600)
        record = json.loads((target / "release_manifest.json").read_text())
        self.assertEqual(record["publish"]["android"]["status"], "unchanged (previously published build, copied as is)")
        self.assertFalse(record["publish"]["windows"]["runtime_verified_on_windows"])
        self.assertEqual(record["publish"]["personal"]["enrollment_id"], "ab" * 16)
        self.assertNotIn("one-time-secret", json.dumps(record))
        # 이전 것은 old/로: 루트의 예전 게시 파일 → old/v0.1.2_B4/, releases/ 게시본 → old/<id>_releases-layout/
        old = self.dist / "old"
        self.assertEqual(sorted(p.name for p in (old / "v0.1.2_B4").iterdir()),
                         ["NotchBridge_v0.1.2_B3.apk", "NotchManager_v0.1.2_B4.zip", "release.json", "reports"])
        self.assertTrue((old / f"{ID}_releases-layout" / "NotchBridge_v0.1.2_B3.apk").exists())
        self.assertFalse((self.dist / "releases").exists())
        self.assertTrue((old / "NotchManager_v0.1.2_B3.zip").exists(), "existing old/ files stay")
        self.assertEqual(sorted(p.name for p in self.dist.iterdir()), ["old", ID])
        self.assertEqual(pv.verify(target)[1], [])
        _, checks = verify_release.verify(target)
        names = {n: ok for n, ok, _ in checks}
        self.assertTrue(names["checksums.sha256"] and names[self.zip.name] and names[self.exe.name], checks)

    def test_same_identity_rebuild_moves_previous_to_old_and_next_version_archives(self):
        pv.publish(self.dist, ID, self.zip, self.manifest, apk=pv.find_previous_apk(self.dist))
        first = (self.dist / ID / "release_manifest.json").read_text()
        self.zip.write_bytes(b"mac-zip-2")
        self.manifest.write_text(json.dumps({"release_identity": ID, "package_name": self.zip.name, "sha256": sha(b"mac-zip-2")}))
        self.assertEqual(pv.find_previous_apk(self.dist), self.dist / ID / "Android_NotchBridge" / "NotchBridge_v0.1.2_B3.apk")
        target, moves = pv.publish(self.dist, ID, self.zip, self.manifest, apk=pv.find_previous_apk(self.dist))
        archived = [p for p in (self.dist / "old").iterdir() if p.name.startswith(f"{ID}_2")]
        self.assertEqual(len(archived), 1, "previous same-build folder kept in old/ with a timestamp")
        self.assertEqual((archived[0] / "release_manifest.json").read_text(), first)
        self.assertEqual((target / "NotchManager_macOS" / self.zip.name).read_bytes(), b"mac-zip-2")
        # 다음 버전이 나오면 v0.1.3_B1 폴더가 통째로 old/로
        nxt = "v0.1.3_B2"
        z2 = self.stage / f"NotchManager_{nxt}.zip"
        z2.write_bytes(b"b2")
        m2 = self.stage / "r2.json"
        m2.write_text(json.dumps({"release_identity": nxt, "package_name": z2.name, "sha256": sha(b"b2")}))
        pv.publish(self.dist, nxt, z2, m2, apk=pv.find_previous_apk(self.dist))
        self.assertTrue((self.dist / "old" / ID / "NotchManager_macOS").is_dir())
        self.assertEqual(sorted(p.name for p in self.dist.iterdir()), ["old", nxt])
        self.assertEqual((self.dist / nxt / "Android_NotchBridge" / "NotchBridge_v0.1.2_B3.apk").read_bytes(), b"apk-b3-original")

    def test_failures_leave_dist_untouched_and_personal_never_as_package(self):
        before = sorted(str(p.relative_to(self.dist)) for p in self.dist.rglob("*"))
        self.manifest.write_text(json.dumps({"release_identity": ID, "sha256": "0" * 64}))
        with self.assertRaisesRegex(ValueError, "manifest"):
            pv.publish(self.dist, ID, self.zip, self.manifest)
        self.manifest.write_text(json.dumps({"release_identity": ID, "package_name": self.zip.name, "sha256": sha(b"mac-zip")}))
        self.info.write_text(json.dumps({"package_name": self.exe.name, "sha256": sha(b"installer"), "provisioned": True}))
        with self.assertRaisesRegex(ValueError, "personal"):
            pv.publish(self.dist, ID, self.zip, self.manifest, windows=(self.exe, self.info))
        with self.assertRaises(ValueError):
            pv.publish(self.dist, ID, self.zip, self.manifest, apk=self.dist / "NotchBridge_v0.1.2_B3.apk", apk_status="maybe")
        self.assertEqual(sorted(str(p.relative_to(self.dist)) for p in self.dist.rglob("*")), before, "nothing moved on failure")

    def manifest_for(self, identity, payload):
        z = self.stage / f"NotchManager_{identity}.zip"
        z.write_bytes(payload)
        m = self.stage / f"{identity}.json"
        m.write_text(json.dumps({"release_identity": identity, "package_name": z.name, "sha256": sha(payload)}))
        return z, m

    def test_release_named_apk_rebuilt_then_carried_and_mixed_in_old(self):
        """2026-11-16 사용자 결정: 다시 빌드한 APK는 릴리스 식별자 이름(NotchBridge_Android_v<버전>_B<빌드>.apk).
        예전 이름 게시본은 이전 APK로 계속 찾히고, old/에는 두 이름이 섞여 남는다."""
        pv.publish(self.dist, "v0.1.3_B2", *self.manifest_for("v0.1.3_B2", b"b2"), apk=pv.find_previous_apk(self.dist))
        legacy = self.dist / "v0.1.3_B2" / "Android_NotchBridge" / "NotchBridge_v0.1.2_B3.apk"
        self.assertEqual(pv.find_previous_apk(self.dist), legacy, "legacy name in the latest version folder")
        # v0.1.3_B3: 다시 빌드 — 이름은 릴리스 식별자(내부 versionCode 4와 별개)
        new_apk = self.stage / "NotchBridge_Android_v0.1.3_B3.apk"
        new_apk.write_bytes(b"apk-vc4")
        z3, m3 = self.manifest_for("v0.1.3_B3", b"b3")
        target, _ = pv.publish(self.dist, "v0.1.3_B3", z3, m3, apk=new_apk, apk_status="rebuilt")
        record = json.loads((target / "release_manifest.json").read_text())
        self.assertEqual(record["publish"]["android"]["package_name"], new_apk.name, "manifest records the published file name")
        self.assertEqual(record["publish"]["android"]["status"], "rebuilt in this build")
        self.assertIn(f"Android_NotchBridge/{new_apk.name}", (target / "checksums.sha256").read_text())
        with mock.patch.object(verify_release, "verify_apk", return_value=(True, "signature valid (v2)")):
            _, checks = verify_release.verify(target)
        self.assertTrue(all(ok for _, ok, _ in checks), checks)
        self.assertIn(new_apk.name, [n for n, _, _ in checks])
        # v0.1.3_B4: 다시 빌드하지 않음 — 새 이름 APK를 이름·해시 그대로
        self.assertEqual(pv.find_previous_apk(self.dist), target / "Android_NotchBridge" / new_apk.name)
        z4, m4 = self.manifest_for("v0.1.3_B4", b"b4")
        t4, _ = pv.publish(self.dist, "v0.1.3_B4", z4, m4, apk=pv.find_previous_apk(self.dist), apk_status="unchanged")
        self.assertEqual((t4 / "Android_NotchBridge" / new_apk.name).read_bytes(), b"apk-vc4")
        old = self.dist / "old"
        self.assertTrue((old / "v0.1.3_B2" / "Android_NotchBridge" / "NotchBridge_v0.1.2_B3.apk").is_file())
        self.assertTrue((old / "v0.1.3_B3" / "Android_NotchBridge" / new_apk.name).is_file())
        self.assertEqual(sorted(p.name for p in self.dist.iterdir()), ["old", "v0.1.3_B4"])
        with mock.patch.object(verify_release, "verify_apk", return_value=(True, "signature valid (v2)")):
            self.assertTrue(all(ok for _, ok, _ in verify_release.verify(t4)[1]))

    def test_apk_name_rules(self):
        before = sorted(str(p.relative_to(self.dist)) for p in self.dist.rglob("*"))
        z3, m3 = self.manifest_for("v0.1.3_B3", b"b3")
        legacy = self.dist / "NotchBridge_v0.1.2_B3.apk"
        with self.assertRaisesRegex(ValueError, "rebuilt APK must be named NotchBridge_Android_v0.1.3_B3.apk"):
            pv.publish(self.dist, "v0.1.3_B3", z3, m3, apk=legacy, apk_status="rebuilt")
        other = self.stage / "NotchBridge_Android_v0.1.3_B2.apk"
        other.write_bytes(b"x")
        with self.assertRaisesRegex(ValueError, "rebuilt APK must be named"):
            pv.publish(self.dist, "v0.1.3_B3", z3, m3, apk=other, apk_status="rebuilt")
        dev = self.stage / "NotchBridge_Android_dev_0.1.3_vc4.apk"
        dev.write_bytes(b"x")
        with self.assertRaisesRegex(ValueError, "unrecognized APK name"):
            pv.publish(self.dist, "v0.1.3_B3", z3, m3, apk=dev, apk_status="unchanged")
        self.assertEqual(sorted(str(p.relative_to(self.dist)) for p in self.dist.rglob("*")), before, "nothing moved on failure")
        # 섞여 있으면 새 이름이 언제나 앞선다(예전 이름의 B는 versionCode라 숫자 비교가 무의미)
        self.assertGreater(pv.apk_name_key("NotchBridge_Android_v0.1.3_B3.apk"), pv.apk_name_key("NotchBridge_v0.9.9_B99.apk"))
        for bad in ("NotchBridge_Android_dev_0.1.3_vc4.apk", "NotchBridge_Android_v0.1.3.apk", "app-release.apk", "NotchBridge_v0.1.2_B0.apk"):
            self.assertIsNone(pv.apk_name_key(bad), bad)
        # 루트에 새 이름이 섞여 있어도 찾고, 확정 뒤 둘 다 old/로
        (self.dist / "NotchBridge_Android_v0.1.2_B5.apk").write_bytes(b"root-new")
        self.assertEqual(pv.find_previous_apk(self.dist), self.dist / "NotchBridge_Android_v0.1.2_B5.apk")
        pv.publish(self.dist, ID, self.zip, self.manifest)
        self.assertEqual(sorted(p.name for p in (self.dist / "old" / "v0.1.2_B4").glob("*.apk")),
                         ["NotchBridge_Android_v0.1.2_B5.apk", "NotchBridge_v0.1.2_B3.apk"])

    def test_add_personal_later_archives_previous_personal(self):
        with self.assertRaises(FileNotFoundError):
            pv.add_personal(self.dist, ID, self.personal)
        pv.publish(self.dist, ID, self.zip, self.manifest, personal=self.personal)
        dest, moved = pv.add_personal(self.dist, ID, self.personal)
        self.assertTrue(moved and moved.name.startswith(f"{ID}_personal_"))
        self.assertTrue((dest / self.exe.name).exists())
        self.assertEqual(pv.verify(self.dist / ID)[1], [], "release checksums unaffected")


class ProvisioningToolTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="wp-"))

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def write(self, name, created, lifetime=72 * 3600, alias='Nixus의 "MacBook" $Pro', **override):
        secret = base64.b64encode(os.urandom(32)).decode()
        data = {"schema": "notchbridge.provisioning/v1", "config_version": 1, "created_at": created, "expires_at": created + lifetime,
                "target": {"device_id": "A" * 64, "alias": alias, "fingerprint": "A" * 64, "port": 53317, "lan_hosts": [], "protocol": 1},
                "remote": None, "enrollment": {"id": os.urandom(16).hex(), "secret": secret}, "policy": "single-target"}
        data.update(override)
        path = self.tmp / name
        path.write_text(json.dumps(data))
        return path, secret

    def test_check_summary_and_latest(self):
        now = int(time.time())
        self.write("old.json", now - 3600)
        new, secret = self.write("new.json", now - 60)
        self.write("expired.json", now - 80 * 3600)
        self.write("bad.json", now, policy="multi")
        self.assertEqual(wp.display_alias(wp.load(new)["target"]["alias"]), "Nixus의 MacBook Pro", "quotes and $ stripped for NSIS")
        self.assertEqual(wp.latest(self.tmp), new)
        installer = self.tmp / "setup.exe"
        installer.write_bytes(b"setup")
        text = json.dumps(wp.summary(new, installer, "self-signed", "B" * 64), ensure_ascii=False)
        self.assertNotIn(secret, text, "secret never appears in the summary")
        self.assertIn('"trusted_by_default": false', text)
        with self.assertRaisesRegex(ValueError, "expired"):
            wp.load(self.tmp / "expired.json")
        with self.assertRaises(ValueError):
            wp.load(self.write("long.json", now, lifetime=15 * 24 * 3600)[0])
        self.assertEqual(wp.main(["check", str(self.tmp / "bad.json")]), 1)
        self.assertEqual(wp.main(["latest", str(self.tmp / "none")]), 3)


if __name__ == "__main__":
    unittest.main()
