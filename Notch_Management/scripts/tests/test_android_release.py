#!/usr/bin/env python3
"""Android Companion(APK) 게시 테스트 — 임시 dist/에서만 동작한다."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import publish_release  # noqa: E402
import verify_release  # noqa: E402
import write_manifest  # noqa: E402

CERT = "F" * 64


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def snapshot(dist):
    dist = Path(dist)
    return {str(p.relative_to(dist)): (sha(p) if p.is_file() else "<dir>") for p in sorted(dist.rglob("*"))} if dist.exists() else {}


class Box:
    def __init__(self):
        self.root = Path(tempfile.mkdtemp(prefix="android-release-"))
        self.dist = self.root / "dist"

    def stage(self, build, code=None, cert=CERT, payload=b"apk"):
        identity = f"v0.1.1_B{build}"
        folder = self.root / f"stage-{identity}-{code}"
        folder.mkdir()
        package = folder / f"NotchManager_{identity}.zip"
        package.write_bytes(b"zip" + identity.encode())
        metadata = {"schema_version": 1, "application": "NotchManager", "version": "0.1.1", "build": build,
                    "release_identity": identity, "package_name": package.name, "sha256": sha(package)}
        apk = None
        if code is not None:
            apk = folder / f"NotchBridge_v0.1.1_B{code}.apk"
            apk.write_bytes(payload + str(code).encode())
            metadata["android"] = {"package_name": apk.name, "sha256": sha(apk), "version_name": "0.1.1",
                                   "version_code": code, "signing_cert_sha256": cert}
        manifest = folder / "release.json"
        manifest.write_text(json.dumps(metadata))
        return package, manifest, apk

    def publish(self, build, code=None, cert=CERT):
        package, manifest, apk = self.stage(build, code, cert)
        publish_release.publish(package, manifest, self.dist, apk)
        return package, apk


class AndroidPublishTests(unittest.TestCase):
    def setUp(self):
        self.box = Box()

    def tearDown(self):
        shutil.rmtree(self.box.root, ignore_errors=True)

    def test_first_publish_places_zip_and_apk(self):
        package, apk = self.box.publish(1, code=1)
        self.assertEqual(sha(self.box.dist / apk.name), sha(apk))
        manifest = json.loads((self.box.dist / "release.json").read_text())
        self.assertEqual(manifest["android"]["sha256"], sha(apk))
        self.assertFalse((self.box.dist / publish_release.JOURNAL).exists())

    def test_previous_apk_is_archived_with_new_release(self):
        _, first_apk = self.box.publish(1, code=1)
        _, second_apk = self.box.publish(2, code=2)
        self.assertTrue((self.box.dist / "old" / first_apk.name).exists())
        self.assertTrue((self.box.dist / second_apk.name).exists())
        self.assertFalse((self.box.dist / first_apk.name).exists())

    def test_mac_only_publish_leaves_existing_apk(self):
        _, apk = self.box.publish(1, code=1)
        self.box.publish(2)   # macOS만
        self.assertTrue((self.box.dist / apk.name).exists())
        self.assertFalse((self.box.dist / "old" / apk.name).exists())

    def test_apk_hash_mismatch_does_not_touch_dist(self):
        self.box.publish(1, code=1)
        before = snapshot(self.box.dist)
        package, manifest, apk = self.box.stage(2, code=2)
        apk.write_bytes(b"tampered")
        with self.assertRaises(ValueError):
            publish_release.publish(package, manifest, self.box.dist, apk)
        self.assertEqual(snapshot(self.box.dist), before)

    def test_version_code_must_increase(self):
        self.box.publish(1, code=3)
        before = snapshot(self.box.dist)
        package, manifest, apk = self.box.stage(2, code=3)
        with self.assertRaisesRegex(ValueError, "versionCode"):
            publish_release.publish(package, manifest, self.box.dist, apk)
        self.assertEqual(snapshot(self.box.dist), before)

    def test_signing_certificate_change_is_rejected(self):
        self.box.publish(1, code=1)
        package, manifest, apk = self.box.stage(2, code=2, cert="A" * 64)
        with self.assertRaisesRegex(ValueError, "certificate"):
            publish_release.publish(package, manifest, self.box.dist, apk)

    def test_apk_and_android_section_must_come_together(self):
        package, manifest, apk = self.box.stage(1, code=1)
        with self.assertRaises(ValueError):
            publish_release.publish(package, manifest, self.box.dist, None)
        package2, manifest2, _ = self.box.stage(2)
        with self.assertRaises(ValueError):
            publish_release.publish(package2, manifest2, self.box.dist, apk)

    def test_apk_rename_failure_rolls_back_everything(self):
        self.box.publish(1, code=1)
        before = snapshot(self.box.dist)
        package, manifest, apk = self.box.stage(2, code=2)
        real_rename = publish_release.os.rename

        def failing(src, dst):
            if str(src).endswith(".apk.incoming"):
                raise OSError("injected")
            return real_rename(src, dst)

        with mock.patch.object(publish_release.os, "rename", side_effect=failing):
            with self.assertRaises(OSError):
                publish_release.publish(package, manifest, self.box.dist, apk)
        self.assertEqual(snapshot(self.box.dist), before)


class VerifyReleaseTests(unittest.TestCase):
    def setUp(self):
        self.box = Box()

    def tearDown(self):
        shutil.rmtree(self.box.root, ignore_errors=True)

    def test_published_release_verifies_and_writes_reports(self):
        package, apk = self.box.publish(1, code=1)
        with mock.patch.object(verify_release, "verify_apk", return_value=(True, "signature valid (v2), certificate F")):
            manifest, checks = verify_release.verify(self.box.dist)
            verify_release.write_reports(self.box.dist, manifest, checks)
        self.assertTrue(all(ok for _, ok, _ in checks))
        sums = (self.box.dist / "reports" / "checksums.sha256").read_text()
        self.assertIn(f"{sha(package)}  {package.name}", sums)
        self.assertIn(f"{sha(apk)}  {apk.name}", sums)
        self.assertIn("**PASS**", (self.box.dist / "reports" / "build_verification.md").read_text())

    def test_tampered_artifact_fails_verification(self):
        package, apk = self.box.publish(1, code=1)
        (self.box.dist / apk.name).write_bytes(b"tampered")
        _, checks = verify_release.verify(self.box.dist)
        self.assertFalse(all(ok for _, ok, _ in checks))

    def test_java_home_discovery_order(self):
        """유효한 JAVA_HOME → java_home -v 21 → Homebrew 기본 경로 — 시스템 기본 Java가 없어도 검증이 환경 때문에 실패하지 않게."""
        with tempfile.TemporaryDirectory() as tmp:
            jdk = Path(tmp) / "jdk"
            (jdk / "bin").mkdir(parents=True)
            (jdk / "bin" / "java").write_text("")
            never = mock.Mock(side_effect=AssertionError("java_home should not run"))
            self.assertEqual(verify_release.discover_java_home({"JAVA_HOME": str(jdk)}, never), str(jdk))
            found = mock.Mock(return_value=mock.Mock(returncode=0, stdout=str(jdk) + "\n"))
            self.assertEqual(verify_release.discover_java_home({"JAVA_HOME": "/nope"}, found), str(jdk))
            missing = mock.Mock(return_value=mock.Mock(returncode=1, stdout=""))
            with mock.patch.object(verify_release, "DEFAULT_JAVA_HOME", str(jdk)):
                self.assertEqual(verify_release.discover_java_home({}, missing), str(jdk))
            with mock.patch.object(verify_release, "DEFAULT_JAVA_HOME", "/none"):
                self.assertIsNone(verify_release.discover_java_home({}, missing))
                self.assertNotIn("JAVA_HOME", verify_release.apksigner_environment({}, missing))

    def test_apksigner_failure_reports_reason(self):
        failed = mock.Mock(returncode=1, stdout="", stderr="Unable to locate a Java Runtime.\nmore")
        with mock.patch.object(verify_release, "apksigner", return_value=Path("/bin/apksigner")), \
             mock.patch.object(verify_release, "apksigner_environment", return_value={"JAVA_HOME": "/jdk"}), \
             mock.patch.object(verify_release.subprocess, "run", return_value=failed) as run:
            ok, detail = verify_release.verify_apk(Path("x.apk"), "F")
        self.assertFalse(ok)
        self.assertIn("Unable to locate a Java Runtime", detail)
        self.assertIn("JAVA_HOME", run.call_args.kwargs["env"])

    def test_missing_manifest_fails(self):
        self.box.dist.mkdir()
        manifest, checks = verify_release.verify(self.box.dist)
        self.assertIsNone(manifest)
        self.assertFalse(checks[0][1])


class AndroidManifestTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp(prefix="android-manifest-"))

    def tearDown(self):
        shutil.rmtree(self.dir, ignore_errors=True)

    def info(self, **overrides):
        data = {"package_name": "NotchBridge_v0.1.1_B1.apk", "application_id": "com.nixuslab.notchbridge",
                "version_name": "0.1.1", "version_code": 1, "min_sdk": 29, "target_sdk": 36,
                "signing_cert_sha256": CERT, "signature_schemes": "v2,v3", "pin_status": "pinned on first release"}
        data.update(overrides)
        path = self.dir / "apk-info.json"
        path.write_text(json.dumps(data))
        return path

    def test_android_section_records_hash_and_certificate(self):
        apk = self.dir / "NotchBridge_v0.1.1_B1.apk"
        apk.write_bytes(b"apk")
        section = write_manifest.android_section(apk, self.info())
        self.assertEqual(section["sha256"], sha(apk))
        self.assertEqual(section["signing_cert_sha256"], CERT)
        self.assertEqual(section["version_code"], 1)
        self.assertNotIn("password", json.dumps(section).lower())

    def test_name_and_certificate_are_validated(self):
        apk = self.dir / "NotchBridge_v0.1.1_B1.apk"
        apk.write_bytes(b"apk")
        with self.assertRaises(ValueError):
            write_manifest.android_section(apk, self.info(version_code=2))
        with self.assertRaises(ValueError):
            write_manifest.android_section(apk, self.info(signing_cert_sha256="abc"))

    def test_release_identity_name_is_separate_from_version_code(self):
        """v0.1.3_B3부터(2026-11-16 사용자 결정): 이름은 릴리스 식별자, 내부 versionCode(4)는 별개로 기록."""
        apk = self.dir / "NotchBridge_Android_v0.1.3_B3.apk"
        apk.write_bytes(b"apk")
        info = self.info(package_name=apk.name, release_identity="v0.1.3_B3", version_name="0.1.3", version_code=4)
        section = write_manifest.android_section(apk, info, "v0.1.3_B3")
        self.assertEqual((section["package_name"], section["release_identity"], section["version_code"]),
                         (apk.name, "v0.1.3_B3", 4))
        with self.assertRaisesRegex(ValueError, "release identity"):
            write_manifest.android_section(apk, info, "v0.1.3_B4")   # 다른 빌드의 manifest에 섞지 않는다
        legacy = self.dir / "NotchBridge_v0.1.3_B4.apk"
        legacy.write_bytes(b"apk")
        with self.assertRaisesRegex(ValueError, "name mismatch"):   # 식별자가 있으면 예전 이름은 받지 않는다
            write_manifest.android_section(legacy, self.info(package_name=legacy.name, release_identity="v0.1.3_B3",
                                                             version_name="0.1.3", version_code=4), "v0.1.3_B3")
        dev = self.dir / "NotchBridge_Android_dev_0.1.3_vc4.apk"
        dev.write_bytes(b"apk")
        with self.assertRaisesRegex(ValueError, "name mismatch"):   # 식별자 없이 만든 개발용 APK는 게시 manifest에 못 들어간다
            write_manifest.android_section(dev, self.info(package_name=dev.name, version_name="0.1.3", version_code=4), "v0.1.3_B3")


BUILD_ANDROID = Path(__file__).resolve().parents[1] / "build-android.sh"
BADGING = "package: name='com.nixuslab.notchbridge' versionCode='{code}' versionName='{name}'\nminSdkVersion:'29'\ntargetSdkVersion:'36'\n"


class BuildAndroidNamingTests(unittest.TestCase):
    """build-android.sh의 이름·버전 검사 — 임시 복사본 + 가짜 Gradle·apksigner·aapt2·security로만 돈다
    (실제 서명키·키체인·고정 인증서 파일·Android 프로젝트는 건드리지 않는다)."""

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="build-android-"))
        scripts = self.tmp / "repo" / "Notch_Management" / "scripts"
        scripts.mkdir(parents=True)
        shutil.copy2(BUILD_ANDROID, scripts / "build-android.sh")   # 복사(심볼릭 링크면 :A가 실제 scripts/를 가리킨다)
        self.script = scripts / "build-android.sh"
        (scripts / "notchbridge-android-cert.sha256").write_text(CERT + "\n")
        project = self.tmp / "repo" / "NotchBridge_Android"
        project.mkdir()
        self.gradle_marker = self.tmp / "gradle-ran"
        self.stub(project / "gradlew", f'touch "{self.gradle_marker}"\nmkdir -p app/build/outputs/apk/release\n'
                                       'printf "%b" "$FAKE_BADGING" > app/build/outputs/apk/release/app-release.apk')
        sdk = self.tmp / "sdk"
        (sdk / "platforms").mkdir(parents=True)
        tools = sdk / "build-tools" / "36.0.0"
        self.stub(tools / "apksigner", f'print "Verified using v2 scheme (APK Signature Scheme v2): true"\n'
                                       f'print "Signer #1 certificate SHA-256 digest: {CERT.lower()}"')
        # dump badging = 가짜 APK 내용, dump xmltree = 매니페스트의 표기 빌드(v0.1.3 B5 — FAKE_RELEASE_ID).
        self.stub(tools / "aapt2", '[[ "$1 $2" == "dump badging" ]] && { cat "$3"; exit 0 }\n'
                                   'if [[ "$1 $2" == "dump xmltree" ]]; then\n'
                                   '  print \'          A: http://schemas.android.com/apk/res/android:name(0x01010003)="com.nixuslab.notchbridge.RELEASE_ID" (Raw: "com.nixuslab.notchbridge.RELEASE_ID")\'\n'
                                   '  print "          A: http://schemas.android.com/apk/res/android:value(0x01010024)=\\"${FAKE_RELEASE_ID}\\" (Raw: \\"${FAKE_RELEASE_ID}\\")"\n'
                                   'fi')
        self.bin = self.tmp / "bin"
        self.stub(self.bin / "security", "print fake-store-password")
        java = self.tmp / "jdk"
        self.stub(java / "bin" / "java", "exit 0")
        keys = self.tmp / "signing"
        keys.mkdir()
        (keys / "release.jks").write_bytes(b"fake")
        self.env = {**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}", "JAVA_HOME": str(java),
                    "ANDROID_HOME": str(sdk), "NOTCHBRIDGE_SIGNING_DIR": str(keys)}
        for key in ("NOTCH_EXPECTED_VERSION", "NOTCH_EXPECTED_BUILD", "NOTCH_PREVIOUS_APK"):
            self.env.pop(key, None)
        self.assertEqual(shutil.which("security", path=self.env["PATH"]), str(self.bin / "security"))
        self.out = self.tmp / "out"

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    @staticmethod
    def stub(path, body):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("#!/bin/zsh\n" + body + "\n")
        path.chmod(0o755)

    def previous(self, name, code, version="0.1.2"):
        apk = self.tmp / "dist" / name
        apk.parent.mkdir(parents=True, exist_ok=True)
        apk.write_text(BADGING.format(code=code, name=version) if code else "package: name='x'\n")
        return apk

    def build(self, code, name="0.1.3", expected=("0.1.3", "3"), previous=None, release_id=None):
        env = dict(self.env, FAKE_BADGING=BADGING.format(code=code, name=name).replace("\n", "\\n"))
        if expected:
            env["NOTCH_EXPECTED_VERSION"], env["NOTCH_EXPECTED_BUILD"] = expected
        # APK 매니페스트의 표기 빌드: 기본은 게시 식별자와 같다(앱의 pbxproj 빌드 = 릴리스 빌드).
        env["FAKE_RELEASE_ID"] = release_id if release_id is not None else (f"v{expected[0]}_B{expected[1]}" if expected else "")
        if previous:
            env["NOTCH_PREVIOUS_APK"] = str(previous)
        result = subprocess.run(["zsh", str(self.script), str(self.out)], capture_output=True, text=True, env=env, timeout=60)
        apks = sorted(p.name for p in self.out.glob("*.apk")) if self.out.exists() else []
        return result, apks

    def test_release_name_follows_identity_and_version_code_must_increase(self):
        prev = self.previous("NotchBridge_v0.1.2_B3.apk", 3)   # 예전 이름 게시본(versionCode 3)
        result, apks = self.build(4, previous=prev)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(apks, ["NotchBridge_Android_v0.1.3_B3.apk"])
        info = json.loads((self.out / "apk-info.json").read_text())
        self.assertEqual((info["package_name"], info["release_identity"], info["version_name"], info["version_code"],
                          info["previous_version_code"]), ("NotchBridge_Android_v0.1.3_B3.apk", "v0.1.3_B3", "0.1.3", 4, 3))
        section = write_manifest.android_section(self.out / apks[0], self.out / "apk-info.json", "v0.1.3_B3")
        self.assertEqual(section["version_code"], 4)

    def test_version_checks_fail_with_clear_message(self):
        prev = self.previous("NotchBridge_v0.1.2_B3.apk", 3)
        result, apks = self.build(3, previous=prev)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("versionCode(3)", result.stderr)
        self.assertEqual(apks, [])
        result, apks = self.build(4, name="0.1.2", previous=prev)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("versionName(0.1.2)", result.stderr)
        self.assertEqual(apks, [])
        result, apks = self.build(4, previous=self.previous("NotchBridge_v0.1.2_B9.apk", None))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("이전 게시 APK의 versionCode를 읽지 못했습니다", result.stderr)

    def test_same_release_rebuild_may_keep_version_code(self):
        prev = self.previous("NotchBridge_Android_v0.1.3_B3.apk", 4, version="0.1.3")
        result, apks = self.build(4, previous=prev)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(apks, ["NotchBridge_Android_v0.1.3_B3.apk"])
        result, _ = self.build(4, expected=("0.1.3", "4"), previous=prev)   # 다른 릴리스면 같은 versionCode는 안 된다
        self.assertNotEqual(result.returncode, 0)

    def test_displayed_build_must_match_release_identity(self):
        # 화면에 보이는 빌드(APK 매니페스트 RELEASE_ID)가 게시 식별자와 다르면 게시하지 않는다(v0.1.3 B5).
        prev = self.previous("NotchBridge_v0.1.2_B3.apk", 3)
        result, apks = self.build(4, previous=prev, release_id="v0.1.3_B2")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("표기 빌드(v0.1.3_B2)", result.stderr)
        self.assertEqual(apks, [])

    def test_without_identity_makes_unpublishable_dev_name(self):
        import publish_versioned
        result, apks = self.build(4, expected=None)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(apks, ["NotchBridge_Android_dev_0.1.3_vc4.apk"])
        self.assertIsNone(publish_versioned.apk_name_key(apks[0]), "never matches a release (new or legacy) name")
        self.assertIsNone(json.loads((self.out / "apk-info.json").read_text())["release_identity"])

    def test_partial_or_invalid_identity_stops_before_build(self):
        for expected in (("0.1.3", ""), ("", "3"), ("0.1", "3"), ("0.1.3", "0")):
            result, apks = self.build(4, expected=expected)
            self.assertNotEqual(result.returncode, 0, expected)
            self.assertIn("릴리스 식별자", result.stderr)
        self.assertFalse(self.gradle_marker.exists(), "Gradle never started")


if __name__ == "__main__":
    unittest.main()
