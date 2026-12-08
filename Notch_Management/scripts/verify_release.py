#!/usr/bin/env python3
"""게시된 dist/ 산출물 검증 — 해시, APK 서명, 서명 인증서 고정값. 선택적으로 dist/reports/를 쓴다.

Usage: verify_release.py <dist> [--write-reports]
       verify_release.py <dist>/<v버전_B빌드>              버전별 게시 폴더(v0.1.3_B1부터) — checksums·해시·APK·Windows 자체 서명

reports/ (최신 게시 기준으로 덮어쓴다):
  build_manifest.json   release.json 사본(비밀·절대 경로 없음)
  checksums.sha256      shasum -a 256 -c 형식
  build_verification.md 검증 결과 요약
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

SCRIPTS = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPTS))
PINNED = SCRIPTS / "notchbridge-android-cert.sha256"


def digest(path):
    value = hashlib.sha256()
    with open(path, "rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(block)
    return value.hexdigest()


DEFAULT_JAVA_HOME = "/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"


def apksigner():
    home = Path(os.environ.get("ANDROID_HOME", "/opt/homebrew/share/android-commandlinetools"))
    tools = sorted((home / "build-tools").glob("*/apksigner"))
    return tools[-1] if tools else None


def _has_java(home):
    return bool(home) and (Path(home) / "bin" / "java").exists()


def discover_java_home(environ=None, run=subprocess.run):
    """apksigner가 쓸 JDK — 유효한 JAVA_HOME → /usr/libexec/java_home -v 21 → Homebrew openjdk@21 순서.
    시스템 기본 Java가 없는 Mac에서도 build-android.sh·test:android와 같은 JDK를 찾는다
    (v0.1.1_B2 게시 직후 검증이 JAVA_HOME 없이 실행돼 "Unable to locate a Java Runtime"으로 실패했다). 못 찾으면 None."""
    environ = os.environ if environ is None else environ
    if _has_java(environ.get("JAVA_HOME")):
        return environ["JAVA_HOME"]
    try:
        found = run(["/usr/libexec/java_home", "-v", "21"], capture_output=True, text=True, timeout=10)
        candidate = found.stdout.strip() if found.returncode == 0 else ""
        if _has_java(candidate):
            return candidate
    except (OSError, subprocess.SubprocessError):
        pass
    return DEFAULT_JAVA_HOME if _has_java(DEFAULT_JAVA_HOME) else None


def apksigner_environment(environ=None, run=subprocess.run):
    env = dict(os.environ if environ is None else environ)
    java = discover_java_home(env, run)
    if java:
        env["JAVA_HOME"] = java
    return env


def verify_apk(apk, expected_cert):
    """(ok, detail) — apksigner로 서명을 검증하고 인증서 SHA-256을 비교한다."""
    tool = apksigner()
    if tool is None:
        return False, "apksigner not found"
    env = apksigner_environment()
    if "JAVA_HOME" not in env:
        return False, "apksigner verify failed: JDK 21을 찾지 못했습니다(JAVA_HOME, /usr/libexec/java_home, Homebrew openjdk@21)"
    result = subprocess.run([str(tool), "verify", "--verbose", "--print-certs", str(apk)], capture_output=True, text=True, env=env)
    if result.returncode != 0:
        reason = (result.stderr or result.stdout).strip().splitlines()
        return False, "apksigner verify failed" + (f": {reason[0][:160]}" if reason else "")
    match = re.search(r"Signer #1 certificate SHA-256 digest: ([0-9a-fA-F]{64})", result.stdout)
    cert = match.group(1).upper() if match else ""
    if cert != expected_cert:
        return False, f"signer {cert or '?'} != manifest {expected_cert}"
    if PINNED.exists() and PINNED.read_text().strip().upper() != cert:
        return False, "signer does not match pinned certificate"
    schemes = ",".join(re.findall(r"Verified using (v[\d.]+) scheme[^:]*: true", result.stdout))
    return True, f"signature valid ({schemes}), certificate {cert}"


def verify_windows_signature(exe, cer, run=subprocess.run):
    """자체 서명(self-signed) — 함께 게시한 공개 인증서를 신뢰 기준으로 osslsigncode가 검증한다. Windows 기본 신뢰와는 별개."""
    tool = shutil.which("osslsigncode")
    if not tool:
        return False, "osslsigncode not installed — signature not verified"
    with tempfile.TemporaryDirectory() as tmp:
        pem = Path(tmp) / "cert.pem"
        conv = run(["openssl", "x509", "-inform", "der", "-in", str(cer), "-out", str(pem)], capture_output=True, text=True)
        if conv.returncode != 0:
            return False, "certificate unreadable"
        out = run([tool, "verify", "-CAfile", str(pem), "-in", str(exe)], capture_output=True, text=True)
    ok = "Signature verification: ok" in (out.stdout + out.stderr)
    return ok, "self-signed signature valid against the published certificate (not trusted by Windows by default)" if ok else "signature invalid"


def verify_versioned(release_dir):
    """dist/<id>/ — checksums 전부, Mac 해시, APK 서명, Windows 자체 서명. 플랫폼별 하위 폴더(versioned/v2)와
    예전 단일 폴더(releases/v1) 배치를 모두 읽는다. personal/(1회용 등록 비밀)은 검증 대상이 아니다."""
    import publish_versioned
    release_dir = Path(release_dir)
    manifest = json.loads((release_dir / "release_manifest.json").read_text())
    publish = manifest.get("publish") or {}
    nested = publish.get("layout") == "versioned/v2"
    mac_dir = release_dir / (publish_versioned.MAC_DIR if nested else "")
    android_dir = release_dir / (publish_versioned.ANDROID_DIR if nested else "")
    windows_dir = release_dir / (publish_versioned.WINDOWS_DIR if nested else "")
    checked, failed = publish_versioned.verify(release_dir)
    checks = [("checksums.sha256", not failed and bool(checked), f"{len(checked)} files match" if not failed else f"mismatch: {', '.join(failed)}")]
    package = mac_dir / manifest["package_name"]
    checks.append((package.name, package.exists() and digest(package) == manifest["sha256"], "SHA-256 matches manifest"))
    android = publish.get("android")
    if android:
        apk = android_dir / android["package_name"]
        cert = (manifest.get("android") or {}).get("signing_cert_sha256") or (PINNED.read_text().strip() if PINNED.exists() else "")
        # 이름은 manifest에 기록한 게시 파일명 — 새 이름(NotchBridge_Android_v<버전>_B<빌드>.apk)·예전 이름(NotchBridge_v…) 모두 인정.
        if publish_versioned.apk_name_key(apk.name) is None:
            ok, detail = False, "unrecognized APK name"
        else:
            ok, detail = verify_apk(apk, cert) if apk.exists() and cert else (False, "missing")
        checks.append((apk.name, ok, f"{android.get('status', '')}; {detail}"))
    windows = publish.get("windows")
    if windows:
        exe = windows_dir / windows["package_name"]
        if windows.get("signing_status") == "self-signed":
            cer = windows_dir / "NotchBridge_Personal_CodeSigning.cer"
            ok, detail = verify_windows_signature(exe, cer) if cer.exists() else (False, "certificate missing")
        else:
            ok, detail = exe.exists(), f"{windows.get('signing_status')} (no signature to verify)"
        checks.append((exe.name, ok, detail + "; not yet run on Windows"))
    return manifest, checks


def verify(dist):
    dist = Path(dist)
    if (dist / "release_manifest.json").exists():
        return verify_versioned(dist)
    manifest_path = dist / "release.json"
    if not manifest_path.exists():
        return None, [("release.json", False, "missing")]
    manifest = json.loads(manifest_path.read_text())
    checks = []
    package = dist / manifest["package_name"]
    checks.append((package.name, package.exists() and digest(package) == manifest["sha256"],
                   "SHA-256 matches manifest" if package.exists() else "missing"))
    android = manifest.get("android")
    if android:
        apk = dist / android["package_name"]
        if not apk.exists():
            checks.append((apk.name, False, "missing"))
        elif digest(apk) != android["sha256"]:
            checks.append((apk.name, False, "SHA-256 mismatch"))
        else:
            ok, detail = verify_apk(apk, android["signing_cert_sha256"])
            checks.append((apk.name, ok, "SHA-256 matches manifest; " + detail))
    return manifest, checks


def write_reports(dist, manifest, checks):
    reports = Path(dist) / "reports"
    reports.mkdir(exist_ok=True)
    (reports / "build_manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n")
    lines = [f"{manifest['sha256']}  {manifest['package_name']}"]
    if manifest.get("android"):
        lines.append(f"{manifest['android']['sha256']}  {manifest['android']['package_name']}")
    (reports / "checksums.sha256").write_text("\n".join(lines) + "\n")
    android = manifest.get("android") or {}
    bridge = manifest.get("notchbridge") or {}
    status = "PASS" if all(ok for _, ok, _ in checks) else "FAIL"
    rows = "\n".join(f"| {name} | {'PASS' if ok else 'FAIL'} | {detail} |" for name, ok, detail in checks)
    (reports / "build_verification.md").write_text(f"""# Build Verification — {manifest['release_identity']}

| 항목 | 값 |
|---|---|
| NotchManager | {manifest['version']} (build {manifest['build']}) |
| NotchBridge | {('v' + android['version_name'] + ' Build ' + str(android['version_code'])) if android else '—'} |
| Android Companion | {android.get('application_id', '—')} {android.get('version_name', '')} / versionCode {android.get('version_code', '—')} (min {android.get('min_sdk', '—')}, target {android.get('target_sdk', '—')}) |
| Protocol | LocalSend {bridge.get('protocol_version', '—')} |
| Built at | {manifest.get('built_at', '—')} |
| Git commit | {manifest.get('git_commit', '—')}{' (+ uncommitted changes)' if manifest.get('working_tree_dirty') else ''} |
| macOS signing | {manifest.get('signing_status', '—')} |
| Android signing certificate SHA-256 | {android.get('signing_cert_sha256', '—')} ({android.get('pin_status', '—')}) |
| Status | **{status}** |

| Artifact | Result | Detail |
|---|---|---|
{rows}

checksums: `shasum -a 256 -c checksums.sha256` (run inside dist/ with the artifacts)
""")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        sys.exit(64)
    manifest, checks = verify(sys.argv[1])
    for name, ok, detail in checks:
        print(f"[verify] {'PASS' if ok else 'FAIL'} {name}: {detail}")
    if manifest and "--write-reports" in sys.argv[2:]:
        write_reports(sys.argv[1], manifest, checks)
        print(f"[verify] reports written to {Path(sys.argv[1]) / 'reports'}")
    sys.exit(0 if checks and all(ok for _, ok, _ in checks) else 1)
